import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../api.dart';
import '../chat_controller.dart';
import '../models.dart';
import '../error_log.dart';
import '../server_registry.dart';
import '../settings.dart';
import '../tokens.dart';
import '../util.dart';
import '../widget_sync.dart';
import 'bubbles.dart';
import 'history_skeleton.dart';
import 'input_bar.dart';
import 'occupied_card.dart';
import 'run_anchor.dart';
import 'workspace_tree_sheet.dart';
import 'settings_screen.dart';

part 'chat_app_bar.dart';
part 'chat_body.dart';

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
  bool _occupiedShown = false; // 占用卡置位期间只弹一次:遮罩关掉不重弹,清卡后重置
  bool _chaseJumping =
      false; // 追逐自己的 jumpTo 期间抑制 stick 重算(旧估算 max 会误判) // 用户手指拖动中:期间暂停一切程序化贴底
  Ticker? _chase; // 置底逐帧追逐:目标每帧重读并夹住,永不越过真实内容

  @override
  void initState() {
    super.initState();
    scroll.addListener(() {
      if (!scroll.hasClients || _chaseJumping) return; // 程序化跳跃期间不重算贴底
      final pinned = _pinned();
      // 手动回底(或任何落到底部的滚动)都恢复贴底:开面板/筛选的 hold 解除
      if (pinned) c.scroll.stickHold = false;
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

  /// 占用卡:switchWorkspace 哨兵置位 wsOccupied 时由控制器直弹(不挂工作区树,
  /// cwd_picker 等所有切换入口都覆盖);置位期间只弹一次,清卡后重置
  void _maybeOccupiedSheet() {
    if (c.wsOccupied != null) {
      if (_occupiedShown) return;
      _occupiedShown = true;
      unawaited(showOccupiedSheet(context, c));
    } else {
      _occupiedShown = false;
    }
  }

  void _onData() {
    if (!mounted) return;
    _maybeOccupiedSheet();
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
        c.scroll.stickHold = false;
        if (!stick) {
          setState(() {}); // FAB/TranscriptView 参数跟随,平时 stick 已是 true 不用重建
        }
        stick = true;
      }
    }
    // 流式中打开过程面板/筛选 = 暂停贴底:关掉 stick 门(置底按钮出现、
    // 打字机增长不拉底)并跳过帧后追逐;上面两个强制落底分支或手动回底才恢复
    if (c.scroll.stickHold) {
      if (stick) setState(() => stick = false);
      return;
    }
    // 结构签名门控:每条 SSE 通知不全页 setState(否则 AppBar/输入栏/整个 body 逐帧重建);
    // 流式增量由 TranscriptView(自订阅)与 InputBar(ListenableBuilder)各自重建,
    // 这里只在离散状态(忙闲/连接/会话/空态/更新角标/简洁模式)变化时整页重建
    final sig =
        '${c.busy}|${c.connected}|${c.sessionId}|${c.sessionName}'
        '|${c.items.isEmpty}|${c.loadingHistory}|${c.historyFailed}'
        '|${c.updateAvail}|${c.temp}|${c.settings.compact}'
        // 决策卡与后台待答进签名:卡 id/数量变化才整页重建(reqId 变化驱动警示点/输入区层叠)
        '|${c.ask.req?.id}|${c.bgAsks.length}|${c.bgAsks.keys.join(',')}';
    if (sig != _lastSig) {
      _lastSig = sig;
      setState(() {});
    }
    final n = c.notice; // 操作反馈轻提示(如引用上限/提交失败)
    if (n != null) {
      c.notice = null;
      toast(
        context,
        n.text,
        error: n.error,
      ); // toast 内置 hideCurrentSnackBar,新提示顶掉旧的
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

  /// 顶栏警示铃铛:直达第一条后台待答的决策卡(多条时先到先答,其余仍挂角标)
  void _openAsk() {
    final e = c.bgAsks.entries.firstOrNull;
    if (e == null) return;
    final meta = c.bgAskMeta[e.key];
    c.openSession(sid: e.key, cwd: meta?['cwd'] ?? '', path: meta?['path']);
  }

  Future<void> _openSettings() async {
    if (!LayerGuard.begin('settings')) return; // 连点防重:设置页已在栈顶时忽略
    try {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => SettingsScreen(
            settings: c.settings,
            // Skill 管理里的「交给 AI」:预填到输入框并回到会话页
            onPrefill: (p) {
              c.input.text = p;
              c.input.selection = TextSelection.collapsed(offset: p.length);
            },
            // 子代理「AI 创建」:直接新开临时会话提交提示词,生成过程全程可见
            onAskTemp: (p) {
              unawaited(() async {
                await c.newSession(temp: true); // 先开会话(内部会恢复草稿),再覆盖为提示词
                c.input.text = p;
                c.input.selection = TextSelection.collapsed(offset: p.length);
                await c.send();
              }());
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

  void _scrollDown() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !scroll.hasClients || _dragging || _chase != null) {
        return;
      }
      if (!stick) {
        // hold 期间(流式中开面板/筛选)不得经帧后重估恢复贴底:矮面板把距底
        // 抖进 60px 内时 _pinned() 为真,这里若清 hold,下一条流式增量就把刚
        // 展开的面板拽出视口;hold 只能由滚动监听里的真实回底事件解除。程序化
        // 收起不置 hold,不受此拦
        if (c.scroll.stickHold) return;
        // 布局后重估:程序化开合(如收起折叠条)把位置抖回贴底时恢复贴底门;
        // 监听器里的 pinned 是跳跃时用旧 max 算的,不作数
        if (!_pinned()) return;
        c.scroll.stickHold = false;
        setState(() => stick = true);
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
    c.scroll.stickHold = false;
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
      decoration: BoxDecoration(color: context.palette.bg),
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: _ChatAppBar(
          c: c,
          onOpenTree: () => showWorkspaceTreeSheet(context, c),
          onOpenAsk: _openAsk,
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
                        Expanded(child: const _EmptyState()),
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

/// 空状态:徽标 → 名称 → 副标,首次进入依次浮出(总长 600ms)。
class _EmptyState extends StatefulWidget {
  const _EmptyState();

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
                '你的 AI 编程助手',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: T.fsBody,
                  height: 1.4,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ),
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
      !widget.c.settings.compact &&
      widget.c.scroll.strips.keys.any((u) => u.runOpen);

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
        for (final u in widget.c.scroll.strips.keys) {
          final a = widget.c.scroll.strips[u]!;
          final b = a.key.currentContext?.findRenderObject() as RenderBox?;
          if (b == null || !b.attached || !b.hasSize) continue;
          a.top =
              widget.scroll.position.pixels +
              (b.localToGlobal(Offset.zero).dy - vpTop);
          a.height = b.size.height;
          // 时间轴面板盒高度:收起原位换算与筛选高度锁定都吃这个值
          RunAnchor.measurePanel(widget.c, u);
        }
      }
      final v = _shouldShow;
      if (v != show) setState(() => show = v);
    });
  }

  void _collapse() {
    // 收起全部展开条,离视口最近的那条钉在原视口位置(同步换算,一次 jumpTo)
    RunAnchor.close(
      context,
      widget.c,
      pos: widget.scroll.hasClients ? widget.scroll.position : null,
    );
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
                shadowColor: cs.shadow.withValues(alpha: 0.5),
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

// ---------------- 空状态的分段部件(由 _EmptyState 依次浮出) ----------------

/// 空状态徽标:柔光晕 + π 圆牌
class _EmptyLogo extends StatelessWidget {
  const _EmptyLogo();

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    return SizedBox(
      width: 200,
      height: 200,
      child: Stack(
        alignment: Alignment.center,
        children: [
          // 徽标背后的柔光晕:替代重阴影,给深色底一点纵深
          Container(
            width: 200,
            height: 200,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                colors: [
                  cs.primary.withValues(alpha: 0.23),
                  cs.primary.withValues(alpha: 0),
                ],
                stops: const [0.25, 1],
              ),
            ),
          ),
          Container(
            width: 76,
            height: 76,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: p.logo,
              border: Border.all(
                color: p.onLogo.withValues(alpha: 0.22),
                width: 1,
              ),
              boxShadow: const [
                BoxShadow(
                  color: T.shadow,
                  blurRadius: 20,
                  offset: Offset(0, 8),
                ),
              ],
            ),
            child: Center(
              child: Text(
                'π',
                style: TextStyle(
                  fontSize: 38,
                  height: 1,
                  color: p.onLogo,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
