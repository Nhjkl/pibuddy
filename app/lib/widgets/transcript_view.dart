// 消息列表 TranscriptView 与其 State(生命周期、分块、指纹缓存、贴底);气泡构建方法见 bubbles_*.dart
part of 'bubbles.dart';

/// 消息列表:按"用户消息开一轮,收敛后的过程折叠成条,答案气泡展开"分组渲染
class TranscriptView extends StatefulWidget {
  final ChatController c;
  final ScrollController? scroll;

  /// 贴底开关与用户拖动标记(ChatScreen 传入):拖动中或已放弃贴底时,
  /// 打字机增长不程序化拉底,否则慢速拖动会被逐帧吞掉。
  final bool stick;
  final bool userDragging;
  const TranscriptView(
    this.c, {
    super.key,
    this.scroll,
    this.stick = true,
    this.userDragging = false,
  });

  @override
  State<TranscriptView> createState() => _TranscriptViewState();
}

/// 自订阅 controller:流式增量只重建本列表,不连带整页
/// (ChatScreen 有结构签名门控,子树不变就不重建)。
class _TranscriptViewState extends State<TranscriptView> {
  @override
  void initState() {
    super.initState();
    widget.c.addListener(_onData);
  }

  @override
  void didUpdateWidget(covariant TranscriptView old) {
    super.didUpdateWidget(old);
    if (!identical(old.c, widget.c)) {
      old.c.removeListener(_onData);
      widget.c.addListener(_onData);
    }
  }

  @override
  void dispose() {
    widget.c.removeListener(_onData);
    super.dispose();
  }

  void _onData() => setState(() {});

  /// 原 StatelessWidget 的字段访问兼容:类内大量方法直接用 `c`/`stick` 等裸名
  ChatController get c => widget.c;
  bool get stick => widget.stick;
  bool get userDragging => widget.userDragging;
  ScrollController? get scroll => widget.scroll;

  @override
  Widget build(BuildContext context) {
    // 订阅主题:切换深浅外观(含 AnimatedTheme 渐变的每一帧)时本 build 重跑,
    // 配合指纹里的主题分量让所有块重烘 palette(见 _buildBlockCached)
    final theme = Theme.of(context);
    // ThemeData 是结构相等的深对象:hash 一次算好,每块只混入这个 int(2000 条历史
    // 流式期间每帧都要过一遍全部块,逐块深算 hash 会把增量预算吃光)
    final themeHash = theme.hashCode;
    final blocks = _blocks();
    // 结构收缩(切会话/删轮次)→ 缓存全部作废,防止旧 key 撞新对象
    if (blocks.length < _lastBlocks) _wCache.clear();
    _lastBlocks = blocks.length;
    // 选区工具条「引用」入口:整棵列表子树可见,回答/代码块工具条就近取用
    return QuoteScope(
      onQuote: (t, s) => c.addQuote(Quote(t, s)),
      child: ListView.builder(
        controller: widget.scroll,
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        addAutomaticKeepAlives: false, // 静态块离屏即卸载:滚动/流式期间只物化视口内的块
        itemCount: blocks.length,
        // 块级 key:块顺序增删/合并态切换时只重排 diff,不整列表重建;
        // child 指纹未变时返回同一实例,Flutter 短路整棵子树(增量物化,
        // 流式期间只有尾块真正重建)。指纹含亮度分量:切深浅外观时全部
        // 失效重物化,块内烘入的 palette/字号才能跟上主题(bright 引用
        // 同时让本 build 订阅主题变化,缺了它指纹再准也不会触发重建)
        itemBuilder: (context, i) => KeyedSubtree(
          key: blocks[i].key,
          child: _buildBlockCached(context, blocks[i], themeHash),
        ),
      ),
    );
  }

  final Map<Key, MapEntry<int, Widget>> _wCache = {};
  int _lastBlocks = 0;

  /// 指纹命中 → 返回上次物化的同一 widget 实例(子树短路);
  /// 未命中才真构建并入库。缓存规模兜底:超界(久远陈旧条目)整体清空重建。
  ///
  /// 指纹混入整个 ThemeData(结构相等):切外观时所有块失效,重物化时烘入新 palette。
  /// 不能只按亮度判:AnimatedTheme 渐变中途(亮度刚过半翻转那一帧)就会触发重物化,
  /// 把当时的插值色烘进去,之后亮度不再变 → 指纹稳定 → 后续帧全被短路,
  /// 气泡永久停在半深半浅的中间色(真机 60/120fps 必现;主题动画归零则无中间帧)。
  Widget _buildBlockCached(BuildContext context, _Block b, int themeHash) {
    // 时间轴块混入高度锁实时值:锁挂/摘(首次筛选、收起)要重建块,
    // ConstrainedBox 才能跟上;其余块无此量,hash 同值短路不受影响
    var lockFp = 0;
    if (b is _TimelineBlock && b.user != null) {
      lockFp = (c.strips[b.user!]?.lockH).hashCode;
    }
    final fp = Object.hash(b.fingerprint, themeHash, lockFp);
    final hit = _wCache[b.key];
    if (hit != null && hit.key == fp) return hit.value;
    final w = _buildBlock(context, b);
    if (_wCache.length > _lastBlocks * 2 + 64) _wCache.clear();
    _wCache[b.key] = MapEntry(fp, w);
    return w;
  }

  /// 打字机逐字增长时列表也会长高,但 controller 没有通知,ChatScreen 不会自动贴底;
  /// 这里在每帧增长后补一次:仍然贴底状态(距底 <60,与 ChatScreen 的 stick 阈值一致)才追平。
  void _stickToBottom() {
    if (!widget.stick || widget.userDragging) return;
    final s = widget.scroll;
    if (s == null || !s.hasClients) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!s.hasClients) return;
      final max = s.position.maxScrollExtent;
      final gap = max - s.offset;
      if (gap > 0 && gap < 60) s.jumpTo(max);
    });
  }

  /// 分块描述:轻量对象(只存消息引用与合并标志),每条通知重建它很便宜;
  /// widget 在 itemBuilder 里按需物化,屏外的几百条历史不再跟着每条 SSE 重建
  List<_Block>? _cachedBlocks;
  int _blocksSig = -1;

  List<_Block> _blocks() {
    final out = <_Block>[];
    final c = widget.c;
    final items = c.items;
    // 块结构只由消息序列/开合态/busy 等决定,与文本内容无关。
    // 先算廉价结构签名(O(N) 纯整数混合,~0.1ms@2000条),未变则直接复用
    // 上次的块列表——流式出字时块对象不变,仅尾块指纹变,增量物化接管
    var sig = Object.hash(
      items.length,
      identityHashCode(items.isEmpty ? null : items.first),
      c.busy,
      c.connected,
      c.temp,
      c.settings.compact,
    );
    for (final it in items) {
      sig = (sig ^ identityHashCode(it)) * 0x9E3779B1 & 0x7FFFFFFF;
      if (it is UserMsg) {
        sig =
            (sig ^
                    ((it.runOpen ? 2 : 0) |
                        (it.failed ? 4 : 0) |
                        (it.steered ? 8 : 0))) *
                0x9E3779B1 &
            0x7FFFFFFF;
        // runFilter 变化要重分块;必须单独一步混合:字符串 hashCode 与 flag 位
        // OR 会相互掩盖
        sig = (sig ^ (it.runFilter?.hashCode ?? 0)) * 0x9E3779B1 & 0x7FFFFFFF;
      } else if (it is AssistantMsg) {
        // text 是否为空必须入签:答案气泡留用时,末轮首个 delta 到达
        // (无字→有字)就得重分块换展示轮,否则缓存块继续显示旧轮
        sig =
            (sig ^
                    ((it.streaming ? 1 : 0) |
                        (it.text.isEmpty ? 2 : 0) |
                        (it.stopNote.length << 2) |
                        (it.tools.length << 16))) *
                0x9E3779B1 &
            0x7FFFFFFF;
      }
    }
    if (sig == _blocksSig && _cachedBlocks != null) return _cachedBlocks!;
    final compact = c.settings.compact; // 简洁模式:不渲染折叠条与中间过程时间轴
    var run = <AssistantMsg>[];
    UserMsg? curUser;
    var steers = <(int, UserMsg)>[]; // 当前轮的轮内插话 (插入位置, 消息),flush 后清空
    UserMsg? lastUser; // 末尾的用户消息:它这一轮就是"当前任务"
    // 预扫须与主循环严格镜像:seenTurns 对应主循环的 run 非空,非插话的
    // 用户消息(flush 点)即归零——否则 run 已空的空闲降级插话会被误判成
    // 轮内插话,等接口条/live 归属错位。插话不算 lastUser,否则会把「当前
    // 任务」的归属抢走
    var seenTurns = 0;
    for (final it in items) {
      if (it is AssistantMsg) {
        seenTurns++;
      } else if (it is UserMsg && !(it.steered && seenTurns > 0 && !compact)) {
        lastUser = it;
        seenTurns = 0;
      }
    }
    String? lastDay; // 上一条用户消息所在日的标签,用于跨天插入分隔
    void flush() {
      final curSteers = steers;
      steers = []; // 插话只属于当前轮:随时间轴下发后即清空
      // 等接口 = 当前任务在跑,但没有进行中的轮次(没有轮/末轮已结束)且没工具在跑:
      // message_end 之后到下一段思考之前,模型在等 API
      final toolRunning = run.any((a) => a.tools.any((t) => t.running));
      final waiting =
          c.busy &&
          identical(curUser, lastUser) &&
          (run.isEmpty || !run.last.streaming) &&
          !toolRunning;
      if (run.isEmpty) {
        // 初始等接口:详细模式出折叠条(☁ 呼吸),简洁模式出呼吸点卡,
        // 两种模式都从头就有"在工作中"的归属
        if (waiting) {
          if (compact) {
            out.add(const _DotsBlock());
          } else {
            out.add(
              _StripBlock(
                curUser,
                const [],
                null,
                waiting: true,
                live: c.busy && identical(curUser, lastUser),
              ),
            );
          }
        }
        return;
      }
      // 规则只有一条:全部轮次(含正在跑的末轮)都归折叠条,谁在工作谁的图标呼吸——
      // 末轮不单独出 meta 胶囊(生灭会带着整页跳);气泡只负责答案。
      // 想看过程点折叠条开时间轴,收起即消失。答案气泡展示轮 = _answerTurn(run):
      // 末轮无字时留用上一条有字的轮,末轮出字才换
      final live = run.last.streaming;
      final shown = _answerTurn(run);
      final held = !identical(shown, run.last);
      final turn = _TurnBlock(
        shown,
        held: held && live,
        note: held ? run.last.stopNote : '',
      );
      final hasMeta = run.any(
        (a) => a.thinking.isNotEmpty || a.tools.isNotEmpty || a.thinkOpen,
      );
      if ((hasMeta || waiting) && !compact) {
        out.add(
          _StripBlock(
            curUser,
            run,
            run.last.ts,
            waiting: waiting,
            live: c.busy && identical(curUser, lastUser),
            steers: curSteers,
          ),
        );
        if (curUser?.runOpen == true) {
          // 答案气泡展示的那轮文本不在时间轴里铺一遍;live 中(bubble=null)不跳
          out.add(
            _TimelineBlock(
              curUser,
              run,
              bubble: live ? null : shown,
              filter: curUser?.runFilter,
              steers: curSteers,
            ),
          );
        }
        out.add(turn);
      } else {
        out.add(turn);
        // 简洁模式轮间空档(等接口/等下一轮):末轮答案下继续呼吸点,
        // "在工作中"的信号不中断
        if (compact && waiting) out.add(const _DotsBlock());
      }
      run = [];
    }

    for (final it in c.items) {
      if (it is UserMsg) {
        // 详细模式下前面已有轮的插话是轮内插话:不单独成轮,挂进当前轮随时间轴展示;
        // run 为空(空闲时降级为普通发送)或简洁模式维持右侧气泡
        if (!compact && it.steered && run.isNotEmpty) {
          steers.add((run.length, it));
          continue;
        }
        flush();
        curUser = it;
        // 时间分隔:与上一条用户消息不在同一天 → 插一条日期胶囊(今天/昨天/x月x日)
        final label = _dayLabel(it.ts);
        if (label != null && label != lastDay) {
          out.add(_DateBlock(label, it.ts!));
          lastDay = label;
        }
        out.add(_UserBlock(it));
      } else if (it is AssistantMsg) {
        run.add(it);
      } else if (it is ErrorMsg) {
        out.add(_ErrorBlock(it));
      }
    }
    flush();
    _blocksSig = sig;
    _cachedBlocks = out;
    return out;
  }

  Widget _buildBlock(BuildContext context, _Block b) {
    if (b is _UserBlock) return _userBubble(context, b.m);
    if (b is _ErrorBlock) return _errorBubble(context, b.m);
    if (b is _StripBlock) {
      return _runStrip(
        context,
        b.user,
        b.turns,
        b.lastTs,
        waiting: b.waiting,
        live: b.live,
        steers: b.steers,
      );
    }
    if (b is _TimelineBlock) {
      Widget tl = _timeline(
        context,
        b.turns,
        bubble: b.bubble,
        user: b.user,
        filter: b.filter,
        steers: b.steers,
      );
      final a = b.user == null ? null : c.strips[b.user!];
      if (a != null) {
        // 筛选期间锁高:行数骤减面板不塌陷(下方留白不裁切、不内滚),
        // 行数更多时自然长高;panelKey 量出的高度驱动收起原位换算与锁高
        final lock = a.lockH;
        if (lock != null) {
          tl = ConstrainedBox(
            constraints: BoxConstraints(minHeight: lock),
            child: Align(alignment: Alignment.topCenter, child: tl),
          );
        }
        tl = KeyedSubtree(key: a.panelKey, child: tl);
      }
      return tl;
    }
    if (b is _TurnBlock) {
      return _assistantTurn(context, b.m, held: b.held, note: b.note);
    }
    if (b is _DotsBlock) return _compactDotsBubble(context);
    if (b is _DateBlock) return _dateDivider(context, b.label);
    throw StateError('unknown block: $b');
  }
}
