part of 'chat_controller.dart';

/// 事件面:SessionLink 的回调(事件分发/快照对齐/会话失效)、决策卡应答、轮次收尾与
/// 队列对齐、用户消息回显与钟差估计、通知已读、重连与历史重试
extension ChatEvents on ChatController {
  void _estimateSkew(int serverTs) {
    final skew = serverTs - DateTime.now().millisecondsSinceEpoch;
    if (skew.abs() <= ChatController._skewLimitMs) serverSkewMs = skew;
  }

  /// 当前会话收尾(done 事件):前后台都推进 seen——前台亲眼看着跑完的会话若不推 seen,
  /// 切走后的下一次扫描会把它再报成未读;只有不在前台时才记托盘。
  /// 时钟优先用事件带的 at/aborted(服务端与 jsonl 标记行同源);老服务端不带就用
  /// 客户端钟 + 估计钟差(必须不早于服务端 at,否则扫描会把同一次收尾倒灌回托盘)
  void _recordSelfDone(Map<String, dynamic> ev) {
    final sid = sessionId;
    if (sid == null) return;
    final lc = WidgetsBinding.instance.lifecycleState;
    final bg = lc != null && lc != AppLifecycleState.resumed;
    final at = ev['at'];
    ledger.recordSettled(
      sid: sid,
      cwd: _cwd,
      path: _safeCurPath,
      name: sessionName,
      ts: at is num && at > 0
          ? at.toInt()
          : DateTime.now().millisecondsSinceEpoch + serverSkewMs,
      aborted: ev['aborted'] == true,
      tray: bg,
    );
  }

  /// 单条已读(面板左滑);全部已读(面板按钮)
  void markNoticeRead(String sid, int ts) => ledger.markNoticeRead(sid, ts);
  void markAllNoticesRead() => ledger.markAllNoticesRead();

  /// 切回前台时若已断线,立即重连不等退避(会话流与全局流各看各的在线标志)
  void reconnectNow() {
    link.reconnectNow();
    ledger.reconnectNow();
  }

  /// 历史载入失败后手动重试:清零退避计数,重新拉快照(期间事件照旧暂存)
  void retryHistory() => link.retryHistory();

  void onEvent(Map<String, dynamic> ev) {
    // 暂存窗口('_open' 除外,它要立即触发重连对齐):事件在快照后按 seq 门统一应用
    if (link.buffering && ev['t'] != '_open') {
      link.buffer(ev);
      return;
    }
    try {
      _handleEvent(ev);
    } catch (e, st) {
      // 单条事件解析失败只记日志,不拖垮整条 SSE 订阅
      ErrorLog.add('事件处理失败 (${ev['t']}): $e\n$st');
    }
  }

  /// 快照对齐的内容部分(连接部分在 SessionLink.sync):历史入列、决策卡恢复、半截消息标回 streaming。
  /// 排队中的消息未落盘,快照里看不到:先留着,等首个 queue 事件对齐裁剪
  void _applySnapshot(Map<String, dynamic> r) {
    transcript.applySnapshot(
      r['messages'] as List,
      running: r['running'] == true,
    );
    strips.clear(); // 历史气泡全是新实例,旧锚点作废
    // 决策卡快照:断线重连/重进会话恢复挂起的提问;读序在 lastSeq 之后,窗口内
    // 重复投递的 ui_request 由 SSE 重放路径按同 id 覆盖,内容一致不闪
    final pu = (r['pendingUi'] ?? const []) as List;
    pendingReq = pu.isNotEmpty && pu.first is Map
        ? UiRequest.fromJson((pu.first as Map).cast<String, dynamic>())
        : null;
    pendingReqLive = false; // 快照里的卡不是现场来的:剩余时间按 deadline 折算
    pendingReqHeld = false;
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

  void _handleEvent(Map<String, dynamic> ev) {
    final t = ev['t'] as String;
    // seq 门:快照已含的旧事件(seq≤lastSeq)直接丢弃,重放/重复投递免疫
    if (!link.acceptSeq(ev['seq'])) return;
    if (t == '_open') {
      link.onOpen();
      return;
    }
    if (t == 'hello') {
      // 重连时以服务端为准双向对齐:任务已结束(如断线期间完成)则解锁,仍在跑则切终止态
      final b = ev['busy'] == true;
      _syncQueue(((ev['queued'] ?? 0) as num).toInt());
      // 本订阅起点即序号基线:keepLocal(无快照)路径靠它挡旧事件
      final ls = (ev['lastSeq'] ?? 0) as num;
      link.bumpSeq(ls.toInt());
      if (b != busy) {
        busy = b;
        _notify();
      }
    } else if (t == 'busy') {
      // 轮次真开始(服务端 runPrompt):修新会话首条消息 busy 被 useSession/hello 冲掉的窗口
      if (!busy) {
        busy = true;
        _notify();
      }
    } else if (t == 'model') {
      curModel = ev['id'] as String;
      _notify();
    } else if (t == 'thinking') {
      // 服务端用同一事件名发 {level,levels} 与 {text} 两种载荷,按字段区分
      if (ev.containsKey('level')) {
        curThink = (ev['level'] ?? '') as String;
        final lv = (ev['levels'] ?? []) as List;
        if (lv.isNotEmpty) thinkLevels = lv.cast<String>();
        _notify();
      } else {
        transcript.onThinking(
          ev['text'] as String,
          now: ChatController._nowMs(),
        );
        _notify();
      }
    } else if (t == 'delta') {
      transcript.onDelta(ev['text'] as String, now: ChatController._nowMs());
      _notify();
    } else if (t == 'tool_begin') {
      transcript.onToolBegin(
        ev['id'] as String,
        (ev['name'] ?? '') as String,
        (ev['title'] ?? '') as String,
        (ev['preview'] ?? '') as String,
        now: ChatController._nowMs(),
      );
      _notify();
    } else if (t == 'tool_end') {
      transcript.onToolEnd(ev['id'] as String);
      _notify();
    } else if (t == 'assistant') {
      final m = ev['message'] as Map<String, dynamic>;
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
        usage: (ev['usage'] ?? m['usage']) as Map<String, dynamic>?,
      );
      _notify();
    } else if (t == 'toolResult') {
      transcript.onToolResult(ev['message'] as Map<String, dynamic>);
      _notify();
    } else if (t == 'queue') {
      // followUp 队列变化:轮到的挂起消息开跑,此刻才落进气泡
      _syncQueue(((ev['n'] ?? 0) as num).toInt());
    } else if (t == 'user') {
      _onUserEcho(ev['message']);
    } else if (t == 'ui_request') {
      // 决策卡:快照+重放可能同 id 重复投递,同 id 直接覆盖,内容一致无闪烁
      final req = ev['req'];
      if (req is Map) {
        final same = pendingReq?.id == req['id'];
        final parsed = UiRequest.fromJson(req.cast<String, dynamic>());
        pendingReq = parsed;
        if (!same) {
          pendingReqLive = true; // 现场到达:倒计时从满格起
          pendingReqHeld = false;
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
              payload: [sid, parsed.id, _cwd, _safeCurPath ?? ''].join('|'),
            );
          }
        }
        _notify();
      }
    } else if (t == 'ui_hold') {
      // 服务端撤了这张卡的倒计时(本机/另一端碰卡):一起转手动,不自己到期应答
      if (pendingReq != null && ev['id'] == pendingReq!.id && !pendingReqHeld) {
        pendingReqHeld = true;
        _notify();
      }
    } else if (t == 'ui_resolve') {
      // 唯一终态摘卡:选项/自定义 value、取消、24h 兕底、生命周期 settle 都走这里;
      // 非本卡的 resolve(跨会话/迟到旧卡)直接忽略,reqId 免疫旧回调
      if (pendingReq != null && ev['id'] == pendingReq!.id) {
        final sid = sessionId;
        if (sid != null && sid.isNotEmpty) unawaited(Notifier.cancelAsk(sid));
        if (ev['auto'] == true && pendingReqLive) {
          // 服务端倒计时到点:卡上推荐项闪一下再收(让用户看见选了哪个);非现场/其他端直接摘
          final gone = pendingReq!.id;
          Future<void>.delayed(const Duration(milliseconds: 450), () {
            if (_disposed || pendingReq?.id != gone) return;
            pendingReq = null;
            _notify();
          });
        } else {
          pendingReq = null;
        }
        _notify();
      }
    } else if (t == 'done') {
      _recordSelfDone(ev); // 前后台都推 seen;不在前台才记托盘
      _finishTurn();
    } else if (t == 'error') {
      // 轮次级失败:按收尾收敛(队列还有活时保持运行态),不粗暴置 busy=false
      transcript.addError('${ev['message']}');
      _finishTurn();
    }
  }

  /// 应答决策卡(选项/自定义文本):乐观摘卡,失败按语义恢复。
  /// 410 静默:已被应答/已过期/会话已重开 —— 摘卡本身就是正确终态;
  /// 其他错误恢复卡片可重试。reqId 快照在闭包里,恢复时不会误写新卡
  /// [auto] = 卡上倒计时到点的兜底应答(服务端通常已先到期 → 410 静默)
  Future<void> answerUi(String value, {bool auto = false}) =>
      _answerUi(value: value, auto: auto);

  /// 取消决策卡(✕):同链路,cancelled:true
  Future<void> cancelUi() => _answerUi(cancelled: true);

  /// 转手动:撤掉服务端倒计时,卡继续挂着等用户。不摘卡;
  /// 410 静默(服务端已到期应答,ui_resolve 马上到);其他失败只提示,卡不动
  Future<void> manualUi() async {
    final req = pendingReq;
    final sid = sessionId;
    if (req == null || sid == null || api == null || pendingReqHeld) return;
    pendingReqHeld = true; // 乐观:先停表,失败再提示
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
      notice = AppNotice('改为手动失败（HTTP ${e.status}），倒计时可能仍会继续');
      _notify();
    } catch (e) {
      if (_disposed || sessionId != sid) return;
      notice = AppNotice('改为手动失败，倒计时可能仍会继续');
      _notify();
    }
  }

  Future<void> _answerUi({
    String? value,
    bool cancelled = false,
    bool auto = false,
  }) async {
    final req = pendingReq;
    final sid = sessionId;
    if (req == null || sid == null || api == null) return;
    final body = <String, dynamic>{
      'id': req.id,
      // AC-08:首尾空格自动 trim 后提交
      if (cancelled) 'cancelled': true else 'value': value!.trim(),
      if (auto) 'auto': true,
    };
    pendingReq = null; // 乐观摘卡:发请求前先摘,失败再恢复
    unawaited(Notifier.cancelAsk(sid));
    _notify();
    try {
      await _chain(() => api!.post('/api/sessions/$sid/ui_response', body));
    } on ApiException catch (e) {
      if (_disposed || sessionId != sid) return;
      if (e.status == 410) return; // 已被应答/已过期:另一端已处理,静默
      pendingReq = req;
      notice = AppNotice('决策卡提交失败（HTTP ${e.status}），请重试');
      _notify();
    } catch (e) {
      if (_disposed || sessionId != sid) return;
      pendingReq = req;
      notice = AppNotice('决策卡提交失败，请重试');
      _notify();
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
