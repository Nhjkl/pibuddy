import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../chat_controller.dart';
import '../models.dart';
import '../error_log.dart';
import '../tokens.dart';
import '../util.dart';
import 'bubbles.dart';
import 'input_bar.dart';
import 'settings_screen.dart';

/// 主聊天页:拥有 ChatController(业务)与 ScrollController(视图),
/// 生命周期事件转发给 controller。
class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver {
  late final ChatController c;
  final scroll = ScrollController();
  bool stick = true; // auto-scroll pinned to bottom
  int _lastItemCount = 0; // 上次通知时的消息数:区分“新增消息”与“流式增量”

  @override
  void initState() {
    super.initState();
    scroll.addListener(() {
      if (!scroll.hasClients) return;
      final pinned =
          scroll.position.maxScrollExtent - scroll.position.pixels < 60;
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
    // 新用户消息入列(数量增长)→ 强制回到底部;流式增量不改数量,不反复拉扯
    if (c.items.length != _lastItemCount) {
      _lastItemCount = c.items.length;
      if (c.items.isNotEmpty && c.items.last is UserMsg) stick = true;
    }
    setState(() {});
    final n = c.notice; // 后台会话完成等轻提示
    if (n != null) {
      c.notice = null;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(n), duration: const Duration(seconds: 3)),
      );
    }
    _scrollDown();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    // 切回前台时若已断线,立即重连不等退避
    if (s == AppLifecycleState.resumed) c.reconnectNow();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    c.removeListener(_onData);
    c.dispose();
    scroll.dispose();
    super.dispose();
  }

  /// 简洁模式开关:隐藏中间过程,只看最终回答;持久化到 prefs
  Future<void> _toggleCompact() async {
    final v = !c.settings.compact;
    c.settings.compact = v;
    c.refresh();
    final p = await SharedPreferences.getInstance();
    await p.setBool('compact', v);
  }

  Future<void> _openSettings() async {
    if (!LayerGuard.begin('settings')) return; // 连点防重:设置页已在栈顶时忽略
    try {
      await Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => SettingsScreen(settings: c.settings)),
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
      if (!mounted || !scroll.hasClients || !stick) return;
      final max = scroll.position.maxScrollExtent;
      final delta = max - scroll.offset;
      if (delta <= 0) return;
      // 贴底时的流式增长:小步直接跳(animateTo 每批事件重启动画会抖);
      // 大步(切会话/整屏新增)仍平滑滚
      if (delta < 120) {
        scroll.jumpTo(max);
      } else {
        scroll.animateTo(
          max,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      decoration: const BoxDecoration(gradient: T.bgGradient),
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          scrolledUnderElevation: 0,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: c.busy
                          ? cs.primary
                          : (c.sessionId != null
                                ? (!c.connected ? cs.error : T.success)
                                : T.offline),
                      boxShadow: [
                        BoxShadow(
                          color:
                              (c.busy
                                      ? cs.primary
                                      : c.sessionId != null
                                      ? (!c.connected ? cs.error : T.success)
                                      : T.offline)
                                  .withValues(alpha: c.busy ? 0.6 : 0.5),
                          blurRadius: 6,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  // 状态点在 ShaderMask 外,否则被渐变遮罩染色、红/绿失效
                  Expanded(
                    child: ShaderMask(
                      blendMode: BlendMode.srcIn,
                      shaderCallback: (r) => T.brandGradient.createShader(r),
                      child: Text(
                        c.sessionName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (!c.connected && c.sessionId != null)
                Text(
                  '连接断开·重连中…',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: cs.error),
                )
              else if (c.status.isNotEmpty || c.queueN > 0)
                Text(
                  [
                    if (c.status.isNotEmpty) c.status,
                    if (c.queueN > 0) '排队 ${c.queueN}',
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                ),
            ],
          ),
          actions: [
            IconButton(
              icon: Icon(
                Icons.visibility_off_outlined,
                color: c.settings.compact ? cs.primary : null,
              ),
              tooltip: c.settings.compact
                  ? '简洁模式:只看结果(点击关闭)'
                  : '简洁模式:隐藏中间过程',
              onPressed: _toggleCompact,
            ),
            IconButton(
              icon: Icon(Icons.bolt, color: c.temp ? cs.primary : null),
              tooltip: '临时会话(/tmp)',
              onPressed: () => c.newSession(temp: true),
            ),
            IconButton(
              icon: const Icon(Icons.add_comment_outlined),
              tooltip: '新会话',
              onPressed: c.newSession,
            ),
            IconButton(
              icon: Stack(
                clipBehavior: Clip.none,
                children: [
                  const Icon(Icons.settings_outlined),
                  if (c.updateAvail)
                    Positioned(
                      top: -3,
                      right: -3,
                      child: Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: cs.error,
                          shape: BoxShape.circle,
                          border: Border.all(color: cs.surface, width: 1.5),
                        ),
                      ),
                    ),
                ],
              ),
              tooltip: '设置',
              onPressed: _openSettings,
            ),
          ],
        ),
        body: Column(
          children: [
            Expanded(
              child: Stack(
                children: [
                  if (c.items.isEmpty)
                    _emptyState()
                  else
                    TranscriptView(c, scroll: scroll),
                  if (!stick)
                    Positioned(
                      right: 14,
                      bottom: 12,
                      child: FloatingActionButton.small(
                        backgroundColor: cs.surfaceContainerHigh,
                        foregroundColor: cs.onSurface,
                        onPressed: () => scroll.animateTo(
                          scroll.position.maxScrollExtent,
                          duration: const Duration(milliseconds: 250),
                          curve: Curves.easeOut,
                        ),
                        child: const Icon(Icons.arrow_downward, size: 18),
                      ),
                    ),
                  CollapseRunsPill(c, scroll),
                ],
              ),
            ),
            InputBar(c),
          ],
        ),
      ),
    );
  }

  Widget _emptyState() {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 76,
              height: 76,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: T.logoGradient,
                boxShadow: [
                  BoxShadow(
                    color: cs.primary.withValues(alpha: 0.3),
                    blurRadius: 28,
                    spreadRadius: 2,
                  ),
                ],
              ),
              child: const Center(
                child: Text(
                  'π',
                  style: TextStyle(
                    fontSize: 40,
                    color: T.textOnGradient,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 18),
            Text(
              'PiBuddy',
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                letterSpacing: 2,
                color: cs.onSurface,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '你的 AI 编程助手 · 连接 Pi 后端',
              style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 26),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              alignment: WrapAlignment.center,
              children: [
                for (final p in const [
                  '列出当前目录的文件',
                  '用一句话介绍你自己',
                  '帮我看看这个项目是做什么的',
                ])
                  InkWell(
                    borderRadius: BorderRadius.circular(T.rPanel),
                    onTap: () {
                      c.input.text = p;
                      _doSend();
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: cs.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(T.rPanel),
                        border: Border.all(
                          color: cs.outlineVariant,
                          width: 0.5,
                        ),
                      ),
                      child: Text(
                        p,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: cs.onSurface,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
              ],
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

  // 滚动/数据回调发生在本帧布局之前,localToGlobal 还是旧几何 → 帧后再算;
  // 顺带把仍在视口附近的折叠条位置刷进 anchor(列表懒加载,滑远卸载后只能靠缓存值)
  void _update() {
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.scroll.hasClients) return;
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
      final v = _past() != null;
      if (v != show) setState(() => show = v);
    });
  }

  // 展开且折叠条已整体滚过视口顶部(列表坐标:scroll.pixels ≥ top + height)
  MapEntry<UserMsg, RunStripAnchor>? _past({bool nearest = false}) {
    MapEntry<UserMsg, RunStripAnchor>? hit;
    var best = -double.infinity;
    final px = widget.scroll.hasClients ? widget.scroll.position.pixels : 0.0;
    for (final e in widget.c.strips.entries) {
      if (!e.key.runOpen) continue;
      final top = e.value.top;
      if (top == null) continue;
      final bottom = top + e.value.height;
      if (px < bottom) continue;
      if (nearest) {
        if (bottom > best) {
          best = bottom;
          hit = e;
        }
      } else {
        return e;
      }
    }
    return hit;
  }

  void _collapse() {
    final target = _past(nearest: true); // 离视口最近的那条,收起后滚回它
    if (target == null) return;
    for (final u in widget.c.strips.keys.where((u) => u.runOpen).toList()) {
      widget.c.toggleRun(u);
    }
    final t = target.value.top ?? 0.0; // 折叠不改变其列表坐标
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.scroll.hasClients) return;
      widget.scroll.animateTo(
        t.clamp(0.0, widget.scroll.position.maxScrollExtent),
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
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
          duration: const Duration(milliseconds: 150),
          child: Center(
            child: Material(
              color: cs.surfaceContainerHigh,
              elevation: 3,
              shape: StadiumBorder(side: BorderSide(color: cs.outlineVariant)),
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
                        Icons.unfold_less,
                        size: 16,
                        color: cs.onSurfaceVariant,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '收起中间过程',
                        style: TextStyle(
                          fontSize: 12.5,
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
    );
  }
}
