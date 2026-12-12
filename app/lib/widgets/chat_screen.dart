import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../chat_controller.dart';
import '../models.dart';
import '../error_log.dart';
import '../notify.dart';
import '../scripts.dart';
import '../tokens.dart';
import '../util.dart';
import '../widget_sync.dart';
import 'bubbles.dart';
import 'history_skeleton.dart';
import 'input_bar.dart';
import 'notice_sheet.dart';
import 'script_button.dart';
import 'workspace_tree_sheet.dart';
import 'settings_screen.dart';

part 'chat_app_bar.dart';
part 'chat_body.dart';
part 'chat_empty_state.dart';

/// 主聊天页:拥有 ChatController(业务)与 ScrollController(视图),
/// 生命周期事件转发给 controller。
class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  late final ChatController c;
  final scroll = ScrollController();
  bool stick = true; // auto-scroll pinned to bottom
  int _lastItemCount = 0; // 上次通知时的消息数:区分“新增消息”与“流式增量”
  String? _lastSid; // 上次会话 id:切会话时重置贴底(stick 被历史浏览置 false 后,旧偏移会落在半空)
  String _lastSig = ''; // 结构签名:离散状态变化才整页重建,流式增量只驱动各自的监听者
  bool _dragging = false;
  bool _chaseJumping =
      false; // 追逐自己的 jumpTo 期间抑制 stick 重算(旧估算 max 会误判) // 用户手指拖动中:期间暂停一切程序化贴底
  Ticker? _chase; // 置底逐帧追逐:目标每帧重读并夹住,永不越过真实内容

  @override
  void initState() {
    super.initState();
    scroll.addListener(() {
      if (!scroll.hasClients || _chaseJumping) return; // 程序化跳跃期间不重算贴底
      final pinned = _pinned();
      if (pinned != stick) setState(() => stick = pinned);
    });
    if (!ChatController.demo) ErrorLog.init();
    c = ChatController();
    c.addListener(_onData);
    WidgetsBinding.instance.addObserver(this);
    _boot();
  }

  Future<void> _boot() async {
    await c.load();
    if (mounted && c.needsSetup) _openSettings();
  }

  void _onData() {
    if (!mounted) return;
    // 切会话(含恢复/新建):无论之前滚到哪,都从底部开始看
    if (c.sessionId != _lastSid) {
      _lastSid = c.sessionId;
      if (!stick) setState(() {});
      stick = true;
      _lastItemCount = c.items.length;
    }
    // 新用户消息入列(数量增长)→ 强制回到底部;流式增量不改数量,不反复拉扯
    if (c.items.length != _lastItemCount) {
      _lastItemCount = c.items.length;
      if (c.items.isNotEmpty && c.items.last is UserMsg) {
        if (!stick) {
          setState(() {}); // FAB/TranscriptView 参数跟随,平时 stick 已是 true 不用重建
        }
        stick = true;
      }
    }
    // 结构签名门控:每条 SSE 通知不全页 setState(否则 AppBar/输入栏/整个 body 逐帧重建);
    // 流式增量由 TranscriptView(自订阅)与 InputBar(ListenableBuilder)各自重建,
    // 这里只在离散状态(忙闲/连接/会话/空态/更新角标/简洁模式)变化时整页重建
    final sig =
        '${c.busy}|${c.connected}|${c.sessionId}|${c.sessionName}'
        '|${c.items.isEmpty}|${c.loadingHistory}|${c.historyFailed}'
        '|${c.updateAvail}|${c.temp}|${c.settings.compact}'
        // 决策卡与后台待答进签名:卡 id/数量变化才整页重建(reqId 变化驱动警示点/输入区层叠)
        '|${c.pendingReq?.id}|${c.bgAsks.length}|${c.bgAsks.keys.join(',')}'
        // 未读任务完成通知:总数变化驱动铃铛显隐与角标数字
        '|${c.noticeTotal}';
    if (sig != _lastSig) {
      _lastSig = sig;
      setState(() {});
    }
    final n = c.notice; // 后台会话完成等站内通知
    if (n != null) {
      c.notice = null;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar() // 新通知顶掉旧的,不排队堆积
        ..showSnackBar(
          SnackBar(
            content: Text(n.text),
            // 带回跳动作时给足点击时间;全局 snackBarTheme 已定位在输入卡上方
            duration: Duration(seconds: n.canJump ? 6 : 3),
            action: n.canJump
                ? SnackBarAction(
                    label: '查看',
                    onPressed: () =>
                        c.openSession(sid: n.sid!, cwd: n.cwd!, path: n.path),
                  )
                : null,
          ),
        );
    }
    _scrollDown();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    // 切回前台时若已断线,立即重连不等退避;退到后台时顺手让桌面小组件对齐最新多会话列表
    if (s == AppLifecycleState.resumed) c.reconnectNow();
    if (s == AppLifecycleState.paused) WidgetSync.refreshNow();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    c.removeListener(_onData);
    _cancelChase();
    c.dispose();
    scroll.dispose();
    super.dispose();
  }

  /// 通知面板:只读展示,不取走托盘;进哪个会话消哪条,其余保留(左滑/全部已读兑底)
  Future<void> _openNotices() async {
    if (!LayerGuard.begin('notices')) return; // 连点防重:面板已在栈顶时忽略
    try {
      if (!mounted || c.noticeTotal == 0) return;
      await showNoticeSheet(
        context,
        controller: c,
        onOpen: (e) => c.openSession(sid: e.sid, cwd: e.cwd, path: e.path),
      );
    } finally {
      LayerGuard.end('notices');
    }
  }

  Future<void> _openSettings() async {
    if (!LayerGuard.begin('settings')) return; // 连点防重:设置页已在栈顶时忽略
    try {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => SettingsScreen(
            settings: c.settings,
            packageProgress: c.packageProgress,
            // Skill 管理里的「交给 AI」:预填到输入框并回到会话页
            onPrefill: (p) {
              c.input.text = p;
              c.input.selection = TextSelection.collapsed(offset: p.length);
            },
          ),
        ),
      );
      // 服务器列表与启用项由设置页写入 prefs;这里只需让 controller 生效新配置
      await c.applySettings();
    } finally {
      LayerGuard.end('settings');
    }
  }

  Future<void> _doSend() async {
    if (await c.send() == false) _openSettings(); // 缺服务器配置
  }

  void _scrollDown() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !scroll.hasClients ||
          !stick ||
          _dragging ||
          _chase != null) {
        return;
      }
      final max = scroll.position.maxScrollExtent;
      final delta = max - scroll.offset;
      if (delta <= 0) return;
      // 贴底时的流式增长:小步直接跳(animateTo 每批事件重启动画会抖);
      // 大步(切会话/整屏新增)用逐帧追逐,见 _startChase
      if (delta < 120) {
        scroll.jumpTo(max);
        _settleBottom();
      } else {
        _startChase();
      }
    });
  }

  /// 懒加载列表的 maxScrollExtent 是估算值,滚到底后可能又长出一截(新 build 的条目),
  /// 所以落底后再检查一次,仍有余量就直接贴平;最多追 6 帧,避免与用户手动滚动打架。
  void _settleBottom([int tries = 0]) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !scroll.hasClients || !stick || _dragging || tries >= 6) {
        return;
      }
      final max = scroll.position.maxScrollExtent;
      if (max - scroll.offset <= 0.5) return;
      scroll.jumpTo(max);
      _settleBottom(tries + 1);
    });
  }

  /// 贴底判据:距底 <60px(与 TranscriptView._stickToBottom 的阈值一致)。
  bool _pinned() =>
      scroll.position.maxScrollExtent - scroll.position.pixels < 60;

  /// 用户手指按下拖动:停掉追逐并置 _dragging,期间一切程序化贴底让位。
  /// 否则处理中(流式)的逐帧 jumpTo 会在距底 <60px 内把慢速拖动吞掉——
  /// 用户必须一划超过 60px 才能挣脱,表现为“必须快速上划才划得动”。
  /// stick 按起手位置重算而不能一律置 false:已贴底时继续上滑是底边越界,
  /// pixels 不变、滚动监听器不触发,置了 false 就没有任何路径算回来。
  void _onUserDragStart() {
    _cancelChase();
    if (_dragging) return;
    _dragging = true;
    setState(() {
      stick = scroll.hasClients && _pinned();
    });
  }

  /// 收手按落点重算 stick:手指按住期间内容长高不改变 pixels,监听器同样不触发,
  /// 不重算的话 stick 仍是 true,松手后下一批流式增量会把列表一把拽回底部。
  void _onUserDragEnd() {
    if (!_dragging) return;
    _dragging = false;
    // setState 同时刷新 TranscriptView 的 userDragging 门
    setState(() {
      stick = scroll.hasClients && _pinned();
    });
  }

  /// 置底按钮:标记贴底并启动逐帧追逐(不用 animateTo,原因见 _startChase)。
  void _toBottom() {
    if (!scroll.hasClients) return;
    _cancelChase();
    setState(() => stick = true);
    _startChase();
  }

  /// 逐帧朝“最新 maxScrollExtent”逼近的置底动画。
  /// 不用 animateTo(估算 max):懒加载列表的 maxScrollExtent 是“已构建项均高×总数”
  /// 的估算,旧消息长/新消息短时远大于真实值;动画中 velocity≠0 时框架不修正越界
  /// (RangeMaintainingScrollPhysics),整段飞行视口停在内容末尾之外,只剩深色背景——
  /// 即点置底偶发“黑屏+没刹住车”。追逐每帧重读目标并 min() 夹住,永不越界。
  void _startChase() {
    _cancelChase();
    if (!mounted) return;
    _chase = createTicker((_) {
      if (!mounted || !scroll.hasClients || _dragging || !stick) {
        _cancelChase();
        return;
      }
      final pos = scroll.position;
      final gap = pos.maxScrollExtent - pos.pixels;
      if (gap <= 0.5) {
        _cancelChase();
        _settleBottom();
        return;
      }
      // 指数逼近 + 最小步长,但单帧步长不超过 6 个视口:估算误差极大时
      // 一步跳出真实内容末尾会让 sliver 在一帧内构建剩余全部块(手机上
      // 冻结数秒 = 黑屏)。限步长 = 限每帧构建量;估算虚高部分在目标
      // 越过真实末尾的同一帧内被夹回,不会多花帧。
      final step = math.max(
        math.min(gap * 0.28, pos.viewportDimension * 6),
        24.0,
      );
      _chaseJumping = true;
      try {
        pos.jumpTo(math.min(pos.pixels + step, pos.maxScrollExtent));
      } finally {
        _chaseJumping = false;
      }
    })..start();
  }

  void _cancelChase() {
    _chase?.stop();
    _chase?.dispose();
    _chase = null;
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(gradient: context.palette.bgGradient),
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: _ChatAppBar(
          c: c,
          onOpenTree: () => showWorkspaceTreeSheet(context, c),
          onOpenNotices: _openNotices,
          onOpenSettings: _openSettings,
        ),
        body: Column(
          children: [
            Expanded(
              child: Stack(
                children: [
                  if (c.items.isEmpty && c.loadingHistory)
                    // 切到历史会话、快照还没回来:骨架屏占位,不停在"新会话"空态
                    const HistorySkeleton()
                  else if (c.items.isEmpty)
                    Column(
                      children: [
                        if (c.historyFailed)
                          _HistoryFailedBanner(onRetry: c.retryHistory),
                        Expanded(
                          child: _EmptyState(
                            c: c,
                            onPrompt: (p) {
                              c.input.text = p;
                              _doSend();
                            },
                          ),
                        ),
                      ],
                    )
                  else
                    _TranscriptArea(
                      c: c,
                      scroll: scroll,
                      stick: stick,
                      userDragging: _dragging,
                      onDragStart: _onUserDragStart,
                      onDragEnd: _onUserDragEnd,
                    ),
                  if (!stick && c.items.isNotEmpty)
                    _ToBottomFab(onTap: _toBottom),
                  CollapseRunsPill(c, scroll),
                  ScriptRunsPill(c),
                ],
              ),
            ),
            ListenableBuilder(listenable: c, builder: (_, _) => InputBar(c)),
          ],
        ),
      ),
    );
  }
}

/// 历史快照重试耗尽:空态顶部给一条可重试的提示(之前只是永远空白)
class _HistoryFailedBanner extends StatelessWidget {
  const _HistoryFailedBanner({required this.onRetry});
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.error.withValues(alpha: 0.12),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
          child: Row(
            children: [
              Icon(Icons.cloud_off_outlined, size: 18, color: cs.error),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '历史消息载入失败',
                  style: TextStyle(fontSize: T.fsLabel, color: cs.error),
                ),
              ),
              TextButton(onPressed: onRetry, child: const Text('重试')),
            ],
          ),
        ),
      ),
    );
  }
}

/// 空状态:徽标 → 名称 → 副标 → 提示词,首次进入依次浮出(总长 600ms)。
class _EmptyState extends StatefulWidget {
  final ChatController c; // 拉最近会话 + 点击恢复
  final void Function(String prompt) onPrompt;
  const _EmptyState({required this.c, required this.onPrompt});

  @override
  State<_EmptyState> createState() => _EmptyStateState();
}

class _EmptyStateState extends State<_EmptyState>
    with SingleTickerProviderStateMixin {
  // 无障碍:系统开启“减少动画”时直接落位,不做逐个浮出
  late final AnimationController _ctl = AnimationController(
    vsync: this,
    duration: reduceMotion(context)
        ? Duration.zero
        : const Duration(milliseconds: 600),
  )..forward();

  /// 最近 3 条正式会话;null=加载中,[]=无历史或加载失败(不显示该区域)
  List<SessionInfo>? _recent;

  @override
  void initState() {
    super.initState();
    _loadRecent();
  }

  Future<void> _loadRecent() async {
    final api = widget.c.api;
    if (api == null) return;
    try {
      final r = await api.get('/api/sessions', {'cwd': widget.c.settings.cwd});
      final list = ((r['sessions'] as List?) ?? const [])
          .take(3)
          .map(
            (s) => SessionInfo.fromMap(s, cwdFallback: widget.c.settings.cwd),
          )
          .toList();
      if (mounted) setState(() => _recent = list);
    } catch (_) {
      if (mounted) setState(() => _recent = const []); // 静默失败:不打扰空状态
    }
  }

  Future<void> _resume(SessionInfo s) async {
    final c = widget.c;
    try {
      final r = await c.api!.post('/api/sessions', {
        'cwd': s.cwd.isEmpty ? c.settings.cwd : s.cwd,
        'path': s.path,
      });
      await c.useSession(
        r['id'] as String,
        s.name,
        temp: s.isTemp,
        running: r['running'] == true,
        cwd: s.cwd,
      );
    } catch (e) {
      c.error('$e');
    }
  }

  Widget _reveal(int index, Widget child) {
    final t = CurvedAnimation(
      parent: _ctl,
      curve: Interval(
        0.08 * index,
        (0.08 * index + 0.55).clamp(0, 1),
        curve: T.curve,
      ),
    );
    return FadeTransition(
      opacity: t,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.12),
          end: Offset.zero,
        ).animate(t),
        child: child,
      ),
    );
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _reveal(0, const _EmptyLogo()),
            const SizedBox(height: 10),
            // 名称与副标各占一步浮出(索引 1/2),不能合并成一个部件
            _reveal(
              1,
              Text(
                'PiBuddy',
                style: TextStyle(
                  fontSize: T.fsTitle,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.2,
                  height: 1.2,
                  color: cs.onSurface,
                ),
              ),
            ),
            const SizedBox(height: 8),
            _reveal(
              2,
              Text(
                '你的 AI 编程助手 · 连接 Pi 后端',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: T.fsBody,
                  height: 1.4,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(height: T.sp6),
            _reveal(3, _PromptChips(onTap: widget.onPrompt)),
            // 最近会话:空状态最有价值的快捷入口,一键恢复上次的工作
            if (_recent != null && _recent!.isNotEmpty)
              _reveal(4, _RecentSessions(recent: _recent!, onResume: _resume)),
          ],
        ),
      ),
    );
  }
}

/// 展开的中间过程滑出屏顶后,底部浮出"收起"胶囊:任意位置一键折叠并回到折叠条。
class CollapseRunsPill extends StatefulWidget {
  final ChatController c;
  final ScrollController scroll;
  const CollapseRunsPill(this.c, this.scroll, {super.key});

  @override
  State<CollapseRunsPill> createState() => _CollapseRunsPillState();
}

class _CollapseRunsPillState extends State<CollapseRunsPill> {
  bool show = false;

  @override
  void initState() {
    super.initState();
    widget.c.addListener(_update);
    widget.scroll.addListener(_update);
  }

  @override
  void dispose() {
    widget.c.removeListener(_update);
    widget.scroll.removeListener(_update);
    super.dispose();
  }

  // 显示与滚动位置解耦:只要还有展开中的折叠条就常驻,点它或条全部折叠才消失。
  // (滚动不隐藏;简洁模式本就看不到过程,不出胶囊)
  bool get _shouldShow =>
      !widget.c.settings.compact && widget.c.strips.keys.any((u) => u.runOpen);

  // 滚动/数据回调发生在本帧布局之前,localToGlobal 还是旧几何 → 帧后再算;
  // 顺带把仍在视口附近的折叠条位置刷进 anchor(列表懒加载,滑远卸载后只能靠缓存值)。
  // 注意不能因 scroll 无 clients 提前 return:新会话切空态后 TranscriptView 卸载,
  // 但胶囊还挂在 Stack 里,必须照常重算 show 才能消失。
  void _update() {
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.scroll.hasClients) {
        final vpTop =
            (widget.scroll.position.context.storageContext.findRenderObject()
                    as RenderBox?)
                ?.localToGlobal(Offset.zero)
                .dy ??
            0.0;
        for (final a in widget.c.strips.values) {
          final b = a.key.currentContext?.findRenderObject() as RenderBox?;
          if (b == null || !b.attached || !b.hasSize) continue;
          a.top =
              widget.scroll.position.pixels -
              (b.localToGlobal(Offset.zero).dy - vpTop);
          a.height = b.size.height;
        }
      }
      final v = _shouldShow;
      if (v != show) setState(() => show = v);
    });
  }

  void _collapse() {
    // 离视口最近的那条(列表坐标 bottom 最大),收起后滚回它;top 缺省按 0 兜底
    MapEntry<UserMsg, RunStripAnchor>? target;
    var best = -double.infinity;
    for (final e in widget.c.strips.entries) {
      if (!e.key.runOpen) continue;
      final bottom = (e.value.top ?? 0.0) + e.value.height;
      if (bottom > best) {
        best = bottom;
        target = e;
      }
    }
    if (target == null) return;
    for (final u in widget.c.strips.keys.where((u) => u.runOpen).toList()) {
      widget.c.toggleRun(u);
    }
    final t = target.value.top ?? 0.0; // 折叠不改变其列表坐标
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.scroll.hasClients) return;
      final off = t.clamp(0.0, widget.scroll.position.maxScrollExtent);
      // 无障碍:减少动画时直接定位
      if (reduceMotion(context)) {
        widget.scroll.jumpTo(off);
        return;
      }
      widget.scroll.animateTo(off, duration: T.durBase, curve: T.curve);
    });
  }

  @override
  Widget build(BuildContext context) {
    _update();
    final cs = Theme.of(context).colorScheme;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 12,
      child: IgnorePointer(
        ignoring: !show,
        child: AnimatedOpacity(
          opacity: show ? 1 : 0,
          duration: reduceMotion(context) ? Duration.zero : T.durFast,
          child: AnimatedSlide(
            offset: show ? Offset.zero : const Offset(0, 0.4),
            duration: reduceMotion(context) ? Duration.zero : T.durBase,
            curve: T.curve,
            child: Center(
              child: Material(
                color: cs.surfaceContainerHighest,
                elevation: 4,
                shadowColor: Colors.black.withValues(alpha: 0.5),
                shape: const StadiumBorder(),
                child: InkWell(
                  customBorder: const StadiumBorder(),
                  onTap: _collapse,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.unfold_less_rounded,
                          size: 16,
                          color: cs.onSurfaceVariant,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '收起中间过程',
                          style: TextStyle(
                            fontSize: T.fsLabel,
                            fontWeight: FontWeight.w600,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 运行中的项目快捷按钮:会话顶部浮条(非模态运行的锚点)——启动后不弹运行卡,
/// 进度在这里实时走;点任意一条回运行卡看详情。结束回执(toast/后台通知)也在这接线。
class ScriptRunsPill extends StatefulWidget {
  final ChatController c;
  const ScriptRunsPill(this.c, {super.key});

  @override
  State<ScriptRunsPill> createState() => _ScriptRunsPillState();
}

class _ScriptRunsPillState extends State<ScriptRunsPill> {
  @override
  void initState() {
    super.initState();
    widget.c.scripts.onRunFinished = _onFinished;
  }

  @override
  void didUpdateWidget(covariant ScriptRunsPill old) {
    super.didUpdateWidget(old);
    if (old.c != widget.c) widget.c.scripts.onRunFinished = _onFinished;
  }

  @override
  void dispose() {
    final sc = widget.c.scripts;
    if (sc.onRunFinished == _onFinished) sc.onRunFinished = null;
    super.dispose();
  }

  // 结束后浮条转入「已完成」段(pushRecent),常驻顶部作回看入口,不发 SnackBar
  // (4 秒即逝,而它是唯一回看桥);失败直达「交给 AI」在浮条上。
  // 已停止不打扰(刚点完停止,结果就在眼前)。app 在后台时 Notifier 同步弹本地通知。
  void _onFinished(ScriptRun r) {
    if (r.state == 'aborted') return;
    Notifier.showRunDone(
      title: r.ok ? '「${r.title}」完成' : '「${r.title}」${stateLabel(r)}',
      body: [
        fmtMs(r.ms),
        if (r.error.isNotEmpty) r.error,
        if (!r.ok && r.lines.isNotEmpty) r.lines.last.line,
      ].where((x) => x.isNotEmpty).join(' · '),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: widget.c.scripts,
      builder: (context, _) {
        final runs = widget.c.scripts.activeRuns;
        final fin = widget.c.scripts.recentFinished;
        return Positioned(
          left: 12,
          right: 12,
          top: 8,
          child: IgnorePointer(
            ignoring: runs.isEmpty && fin.isEmpty,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final r in runs)
                  _runChip(
                    // 显式 button + 描述,不靠 InkWell 默认(generic 会被读屏略过,review a11y)
                    '「${r.title}」运行中${r.detached ? ',连接断开重连中' : ''},点按查看',
                    r.id,
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(
                              strokeWidth: 1.5,
                              color: p.accent,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              [
                                '「${r.title}」',
                                fmtMs(
                                  DateTime.now().millisecondsSinceEpoch -
                                      r.startedAt +
                                      widget.c.serverSkewMs,
                                ),
                                if (r.detached) '重连中',
                              ].join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: T.fsLabel,
                                fontWeight: FontWeight.w600,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 16,
                            color: cs.onSurfaceVariant,
                          ),
                        ],
                      ),
                    ),
                  ),
                for (final r in fin) _recentRow(r),
              ],
            ),
          ),
        );
      },
    );
  }

  // 运行中/已完成条公共外壳:胶囊底 + 语义按钮 + 点击回运行卡
  Widget _runChip(String label, String runId, Widget child) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: DecoratedBox(
        // 阴影走 palette.shadowLift:tokens 规定阴影不写死
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(T.rChip),
          boxShadow: p.shadowLift,
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(T.rChip),
          child: Semantics(
            button: true,
            excludeSemantics: true,
            label: label,
            child: InkWell(
              borderRadius: BorderRadius.circular(T.rChip),
              onTap: () => showScriptRunSheet(context, widget.c, runId),
              child: child,
            ),
          ),
        ),
      ),
    );
  }

  // 已完成条:状态图标 + 标题·耗时,点回运行卡;失败直达「交给 AI」,✕ 收走。
  // 结束后不自动消失——跑完要能回看,4 秒即逝的 SnackBar 抓不住。
  Widget _recentRow(ScriptRun r) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final ok = r.ok;
    final stopped = r.state == 'aborted';
    return _runChip(
      '「${r.title}」${stopped
          ? '已停止'
          : ok
          ? '完成'
          : '失败'},耗时 ${fmtMs(r.ms)},点按查看',
      r.id,
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 2, 2, 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              stopped
                  ? Icons.stop_circle_rounded
                  : ok
                  ? Icons.check_circle_rounded
                  : Icons.error_rounded,
              size: 16,
              color: stopped
                  ? cs.onSurfaceVariant
                  : ok
                  ? p.success
                  : cs.error,
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                '「${r.title}」 · ${fmtMs(r.ms)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: T.fsLabel,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ),
            if (!ok && !stopped)
              IconButton(
                padding: const EdgeInsets.all(6),
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                icon: const Icon(Icons.auto_awesome_outlined, size: 16),
                color: cs.onSurfaceVariant,
                tooltip: '交给 AI',
                onPressed: () => scriptHandToAi(widget.c, r),
              ),
            IconButton(
              padding: const EdgeInsets.all(6),
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              icon: const Icon(Icons.close_rounded, size: 16),
              color: cs.onSurfaceVariant,
              tooltip: '关闭',
              onPressed: () => widget.c.scripts.dismissRecent(r.id),
            ),
          ],
        ),
      ),
    );
  }
}
