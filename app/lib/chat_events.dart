part of 'chat_controller.dart';

// 服务端倒计时到点自动应答后,推荐项在卡上闪现的时长:让用户看清选了哪个再收卡 ——
// 高于变化可感知阈值(约 200ms)又不至于像拖沓的新卡
const _recommendFlash = Duration(milliseconds: 450);

/// 事件面:SessionLink 的回调(事件分发/快照对齐/会话失效)、决策卡应答、轮次收尾与
/// 队列对齐、用户消息回显与钟差估计、重连与历史重试
extension ChatEvents on ChatController {
  void _estimateSkew(int serverTs) {
    final skew = serverTs - DateTime.now().millisecondsSinceEpoch;
    if (skew.abs() <= ChatController._skewLimitMs) serverSkewMs = skew;
  }

  /// 切回前台时若已断线,立即重连不等退避(会话流与全局流各看各的在线标志)
  void reconnectNow() {
    link.reconnectNow();
    ledger.reconnectNow();
  }

  /// 历史载入失败后手动重试:清零退避计数,重新拉快照(期间事件照旧暂存)
  void retryHistory() => link.retryHistory();

  void onEvent(Map<String, dynamic> ev) {
    // 暂存窗口('_open' 除外,它要立即触发重连对齐):事件在快照后按 seq 门统一应用;
    // parse 前查事件名只能走 raw map,借用 nameOf(不提前 parse:坏形状在暂存窗口应原样入列,
    // 留到回放时才解析,与原行为一致)
    if (link.buffering && SseEvent.nameOf(ev) != '_open') {
      link.buffer(ev);
      return;
    }
    try {
      _handleEvent(SseEvent.parse(ev));
    } catch (e, st) {
      // 单条事件解析失败只记日志,不拖垮整条 SSE 订阅
      ErrorLog.add('事件处理失败 (${SseEvent.nameOf(ev)}): $e\n$st');
    }
  }

  /// 快照对齐的内容部分(连接部分在 SessionLink.sync):历史入列、决策卡恢复、半截消息标回 streaming。
  /// 排队中的消息未落盘,快照里看不到:先留着,等首个 queue 事件对齐裁剪
  void _applySnapshot(Map<String, dynamic> r) {
    transcript.applySnapshot(
      r['messages'] as List,
      running: r['running'] == true,
    );
    // 坏形状消息已在 loadHistory 内逐条跳过:这里按计数补一条日志
    // (快照 HTTP 是成功的,跳过比整段报「拉不到」重拉更接近事实)
    if (transcript.skippedHistory > 0) {
      ErrorLog.add('历史有 ${transcript.skippedHistory} 条消息解析失败,已跳过');
    }
    scroll.clear(); // 历史气泡全是新实例,旧锚点作废(hold 随清:无 strips 即无 hold)
    // 决策卡快照:断线重连/重进会话恢复挂起的提问;读序在 lastSeq 之后,窗口内
    // 重复投递的 ui_request 由 SSE 重放路径按同 id 覆盖,内容一致不闪
    ask.clear(); // 快照里的卡不是现场来的:live 归 false,剩余时间按 deadline 折算
    final pu = (r['pendingUi'] ?? const []) as List;
    if (pu.isNotEmpty && pu.first is Map) {
      ask.req = UiRequest.fromJson((pu.first as Map).cast<String, dynamic>());
    }
    _notify();
  }

  /// 服务端确认会话已不存在(删除/重启后文件没了):回到空态
  void _onSessionGone() {
    error('会话已不在服务端（已删除或服务端已重启），请新建会话');
    sessionId = null;
    curPath = null;
    sessionName = '新会话';
    busy = false;
    _clearTranscript();
    _notify();
  }

  void _handleEvent(SseEvent e) {
    // seq 门:快照已含的旧事件(seq≤lastSeq)直接丢弃,重放/重复投递免疫;
    // _open 由客户端合成(无 seq,门永远放行):保持现状顺序,立即触发重连对齐
    if (e is! OpenEv && !link.acceptSeq(e.seq)) return;
    switch (e) {
      case OpenEv():
        link.onOpen();
      case HelloEv():
        // 重连时以服务端为准双向对齐:任务已结束(如断线期间完成)则解锁,仍在跑则切终止态
        final b = e.busy;
        _syncQueue(e.queued);
        // 本订阅起点即序号基线:keepLocal(无快照)路径靠它挡旧事件
        link.bumpSeq(e.lastSeq);
        if (b != busy) {
          busy = b;
          _notify();
        }
      case BusyEv():
        // 轮次真开始(服务端 runPrompt):修新会话首条消息 busy 被 useSession/hello 冲掉的窗口
        if (!busy) {
          busy = true;
          _notify();
        }
      case ModelEv():
        curModel = e.id;
        _notify();
      case ThinkLevelEv():
        curThink = e.level;
        if (e.levels.isNotEmpty) thinkLevels = e.levels;
        _notify();
      case ThinkDeltaEv():
        transcript.onThinking(e.text, now: ChatController._nowMs());
        _notify();
      case DeltaEv():
        transcript.onDelta(e.text, now: ChatController._nowMs());
        _notify();
      case ToolBeginEv():
        transcript.onToolBegin(
          e.id,
          e.name,
          e.title,
          e.preview,
          now: ChatController._nowMs(),
        );
        _notify();
      case ToolEndEv():
        transcript.onToolEnd(e.id);
        _notify();
      case ChildEv():
        transcript.onChildEvent(e.raw, now: ChatController._nowMs());
        _notify();
      case AssistantEv():
        final m = e.message;
        final now = ChatController._nowMs();
        // 轮终点走服务端时间轴(起点 ts + 模型耗时),老服务端没带 durationMs 就用客户端钟
        // 加已估的钟差兜底
        final mTs = m['ts'];
        final mDur = m['durationMs'];
        int endTs;
        if (mTs is num && mDur is num) {
          endTs = mTs.toInt() + mDur.toInt();
          _estimateSkew(endTs);
        } else {
          endTs = now + serverSkewMs;
        }
        transcript.closeTurn(
          m,
          endTs: endTs,
          now: now,
          usage: e.usage ?? m['usage'] as Map<String, dynamic>?,
        );
        _notify();
      case ToolResultEv():
        transcript.onToolResult(e.message);
        _notify();
      case QueueEv():
        // followUp 队列变化:轮到的挂起消息开跑,此刻才落进气泡
        _syncQueue(e.n);
      case UserEv():
        _onUserEcho(e.message);
      case UiRequestEv():
        // 决策卡:快照+重放可能同 id 重复投递,同 id 直接覆盖,内容一致无闪烁
        final req = e.req;
        if (req is Map) {
          final parsed = UiRequest.fromJson(req.cast<String, dynamic>());
          final same = ask.isCurrent(req['id']);
          ask.arrive(parsed, same: same);
          if (!same) {
            final sid = sessionId;
            if (sid != null && sid.isNotEmpty) {
              // App 在后台时也为当前会话弹交互通知(前台内部自动静默)
              Notifier.showAsk(
                sessionKey: sid,
                title: parsed.title,
                reqId: parsed.id,
                cwd: _cwd,
                path: _safeCurPath ?? '',
                hint: (parsed.message ?? '').trim(),
                options: parsed.options,
                recommended: parsed.recommended,
              );
            }
          }
          _notify();
        }
      case UiHoldEv():
        // 服务端撤了这张卡的倒计时(本机/另一端碰卡):一起转手动,不自己到期应答
        if (ask.isCurrent(e.id) && !ask.held) {
          ask.held = true;
          _notify();
        }
      case UiResolveEv():
        // 唯一终态摘卡:选项/自定义 value、取消、24h 兕底、生命周期 settle 都走这里;
        // 非本卡的 resolve(跨会话/迟到旧卡)直接忽略,reqId 免疫旧回调
        if (ask.isCurrent(e.id)) {
          final sid = sessionId;
          if (sid != null && sid.isNotEmpty) unawaited(Notifier.cancelAsk(sid));
          if (e.auto && ask.live) {
            // 服务端倒计时到点:卡上推荐项闪一下再收(让用户看见选了哪个);非现场/其他端直接摘
            final gone = ask.req!.id;
            Future<void>.delayed(_recommendFlash, () {
              if (_disposed || ask.req?.id != gone) return;
              ask.req = null;
              _notify();
            });
          } else {
            ask.req = null;
          }
          _notify();
        }
      case DoneEv():
        _finishTurn();
      case ErrorEv():
        // 轮次级失败:按收尾收敛(队列还有活时保持运行态),不粗暴置 busy=false
        transcript.addError('${e.message}');
        _finishTurn();
      case UnknownEv():
        return;
    }
  }

  /// 应答决策卡(选项/自定义文本):乐观摘卡,失败按语义恢复。
  /// 410 静默:已被应答/已过期/会话已重开 —— 摘卡本身就是正确终态;
  /// 其他错误恢复卡片可重试。reqId 快照在闭包里,恢复时不会误写新卡
  /// [auto] = 卡上倒计时到点的兜底应答(服务端通常已先到期 → 410 静默)
  /// 返回 false = 提交失败且卡已恢复,卡上要重新可点;true = 成功/410/无卡,卡保持摘除
  Future<bool> answerUi(String value, {bool auto = false}) =>
      _answerUi(value: value, auto: auto);

  /// 取消决策卡(✕):同链路,cancelled:true;返回值语义同 [answerUi]
  Future<bool> cancelUi() => _answerUi(cancelled: true);

  /// 转手动:撤掉服务端倒计时,卡继续挂着等用户。不摘卡;
  /// 410 静默(服务端已到期应答,ui_resolve 马上到);其他失败只提示,卡不动
  Future<void> manualUi() async {
    final req = ask.req;
    final sid = sessionId;
    if (req == null || sid == null || api == null || ask.held) return;
    ask.held = true; // 乐观:先停表,失败再提示
    _notify();
    try {
      await _chain(
        () => api!.post('/api/sessions/$sid/ui_response', {
          'id': req.id,
          'manual': true,
        }),
      );
    } on ApiException catch (e) {
      if (_disposed || sessionId != sid || e.status == 410) return;
      notice = AppNotice('改为手动失败（HTTP ${e.status}），倒计时可能仍会继续', error: true);
      _notify();
    } catch (e) {
      // 非 HTTP 异常:同样提示;卡已乐观停表,状态保持
      if (_disposed || sessionId != sid) return;
      notice = AppNotice('改为手动失败，倒计时可能仍会继续', error: true);
      _notify();
    }
  }

  Future<bool> _answerUi({
    String? value,
    bool cancelled = false,
    bool auto = false,
  }) async {
    final req = ask.req;
    final sid = sessionId;
    if (req == null || sid == null || api == null) return true;
    final body = <String, dynamic>{
      'id': req.id,
      // AC-08:首尾空格自动 trim 后提交
      if (cancelled) 'cancelled': true else 'value': value!.trim(),
      if (auto) 'auto': true,
    };
    ask.req = null; // 乐观摘卡:发请求前先摘,失败再恢复
    unawaited(Notifier.cancelAsk(sid));
    _notify();
    try {
      await _chain(() => api!.post('/api/sessions/$sid/ui_response', body));
      return true;
    } on ApiException catch (e) {
      if (_disposed || sessionId != sid) return true;
      if (e.status == 410) return true; // 已被应答/已过期:另一端已处理,静默
      ask.req = req;
      notice = AppNotice('决策卡提交失败（HTTP ${e.status}），请重试', error: true);
      _notify();
      return false;
    } catch (e) {
      // 通用失败:恢复决策卡,可重试
      if (_disposed || sessionId != sid) return true;
      ask.req = req;
      notice = AppNotice('决策卡提交失败，请重试', error: true);
      _notify();
      return false;
    }
  }

  /// 以服务端队列长度为准对齐本地挂起队列:轮到的消息开跑,此刻才进消息体
  void _syncQueue(int n) {
    queueN = n;
    transcript.syncQueue(n, now: ChatController._nowMs());
    _notify();
  }

  /// 收敛一轮对话的收尾状态:解锁、停流、去掉空轮次
  void _finishTurn() {
    if (queueN > 0) {
      // 队列还有活:下一轮马上开始,保持运行态
      _notify();
      return;
    }
    _syncQueue(0); // 防御:漏掉最后一次 queue 事件也不留挂起尾巴
    transcript.settleTurn();
    busy = false;
    _notify();
  }

  // ---- 用户消息回显对齐 ----

  /// 气泡改写在 Transcript.onUserEcho(匹配规则与归一键也在那边);
  /// 这里只顺手估钟差并通知
  void _onUserEcho(dynamic m) {
    if (m is! Map) return;
    final r = transcript.onUserEcho(m.cast<String, dynamic>());
    if (!r.matched) return; // 对不上:不动,维持现状等快照对齐
    // 回显与服务端打时间戳几乎同时到达:顺手估钟差(活表起点在服务端时间轴上)
    final ts = r.ts;
    if (ts != null) _estimateSkew(ts);
    _notify();
  }
}
