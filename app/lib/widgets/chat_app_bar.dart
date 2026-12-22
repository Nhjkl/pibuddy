part of 'chat_screen.dart';

// ---------------- 顶栏 ----------------

/// 聊天页顶栏:左标题(点开工作区/历史树),右警示铃铛(仅后台会话有待答决策卡时出现,
/// 点按直达该会话的卡)+ 服务器快捷切换(≥2 台才出现)+ 设置(带更新角标)。
class _ChatAppBar extends StatelessWidget implements PreferredSizeWidget {
  final ChatController c;
  final VoidCallback onOpenTree;
  final VoidCallback onOpenAsk;
  final VoidCallback onOpenSettings;
  const _ChatAppBar({
    required this.c,
    required this.onOpenTree,
    required this.onOpenAsk,
    required this.onOpenSettings,
  });

  /// Scaffold 的 appBar 只收 PreferredSizeWidget;高度与默认 AppBar 工具栏一致
  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final n = c.bgAsks.length;
    return AppBar(
      title: _ChatTitle(c: c, onTap: onOpenTree),
      actions: [
        if (n > 0)
          IconButton(
            icon: _AskBell(count: n),
            tooltip: '$n 条待选择',
            onPressed: onOpenAsk,
          ),
        _ServerSwitchButton(c: c),
        IconButton(
          icon: Stack(
            clipBehavior: Clip.none,
            children: [
              const Icon(Icons.settings_outlined),
              if (c.updateAvail)
                Positioned(
                  top: -2,
                  right: -2,
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: cs.error,
                      shape: BoxShape.circle,
                      border: Border.all(color: cs.surface, width: 2),
                    ),
                  ),
                ),
            ],
          ),
          tooltip: '设置',
          onPressed: onOpenSettings,
        ),
        const SizedBox(width: 4),
      ],
    );
  }
}

/// 顶栏服务器快捷切换:弹层菜单点选即切(命令侧复用 applySettings 一条链)。
/// ≥2 台才出现(单台/未配置没有切换可言,不占位);自订阅注册表单例,
/// 增删服务器、切换启用项即时显隐与移动对勾。
class _ServerSwitchButton extends StatelessWidget {
  final ChatController c;
  const _ServerSwitchButton({required this.c});

  /// 弹层项文案:name 优先,没起名的服务器落回地址
  static String _label(ServerProfile s) =>
      s.name.isNotEmpty ? s.name : s.serverUrl;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: ServerRegistry.instance,
      builder: (context, _) {
        final reg = ServerRegistry.instance;
        final profiles = reg.profiles;
        if (profiles.length < 2) return const SizedBox.shrink();
        return PopupMenuButton<String>(
          icon: const Icon(Icons.dns_outlined),
          tooltip: '切换服务器',
          onSelected: (id) => _pick(context, id),
          itemBuilder: (_) => [
            for (final s in profiles)
              PopupMenuItem<String>(
                value: s.id,
                child: _ServerProbeTile(s: s, checked: s.id == reg.activeId),
              ),
          ],
        );
      },
    );
  }

  /// 点选即切:失败 controller 已 commandError 报错(气泡+日志),这里只在
  /// 真的换了启用项时轻提示成功(启用项前后比对,switchServer 返回 void)
  Future<void> _pick(BuildContext context, String id) async {
    final reg = ServerRegistry.instance;
    final was = reg.activeId;
    Haptics.send();
    await c.switchServer(id);
    if (!context.mounted || reg.activeId == was) return;
    final s = reg[id];
    if (s != null) toast(context, '已切换到「${_label(s)}」');
  }
}

/// 弹层单个菜单项:对勾列 + 名称 + 行尾连接状态点。展开弹层时对该服务器
/// 实时探测可达性(GET /api/version):收到任何 HTTP 响应(含 401/5xx 的
/// ApiException)都算可达——连接本身通,认证/路径层问题归设置页「测试连接」;
/// 只有连接层失败/超时才算不可达。
///
/// 探测 per-item 独立:结果到了本项自己 setState,不牵动弹层整体刷新;
/// 每次打开弹层都重新探测(itemBuilder 重建即新 State)——用户主动打开才
/// 发请求,频次低,不做缓存/TTL。
class _ServerProbeTile extends StatefulWidget {
  final ServerProfile s;
  final bool checked;
  const _ServerProbeTile({required this.s, required this.checked});

  @override
  State<_ServerProbeTile> createState() => _ServerProbeTileState();
}

class _ServerProbeTileState extends State<_ServerProbeTile> {
  /// null = 探测中,true = 可达,false = 不可达
  bool? _probe;

  @override
  void initState() {
    super.initState();
    _probeServer();
  }

  Future<void> _probeServer() async {
    bool ok;
    try {
      // 外层 3s 兜底:Api.get 自带的重试会让最坏情况翻倍,超时后内部请求
      // 自行收尾,不阻塞弹层
      await Api(
        widget.s.serverUrl,
        widget.s.token,
      ).get('/api/version').timeout(const Duration(seconds: 3));
      ok = true;
    } on ApiException {
      ok = true; // 非 2xx 也有响应:服务在,只是认证/路径层问题
    } catch (_) {
      ok = false; // 连接层异常/超时:不可达
    }
    if (!mounted) return;
    setState(() => _probe = ok);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    Widget dot8(Color color) => Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(shape: BoxShape.circle, color: color),
    );
    final (String sem, Widget dot) = switch (_probe) {
      null => (
        '检测中…',
        const SizedBox(
          width: 10,
          height: 10,
          child: CircularProgressIndicator(strokeWidth: 1.5),
        ),
      ),
      true => ('已连接', dot8(p.success)),
      false => ('无法连接', dot8(p.danger)),
    };
    return Row(
      children: [
        // 对勾列定宽占位:未选中项也留同宽空位,文字左缘对齐
        SizedBox(
          width: 24,
          child: widget.checked
              ? Icon(Icons.check, size: 18, color: p.accent)
              : null,
        ),
        Expanded(
          child: Text(
            _ServerSwitchButton._label(widget.s),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: T.fsBody,
              fontWeight: widget.checked ? FontWeight.w600 : FontWeight.w400,
              color: widget.checked ? p.accent : null,
            ),
          ),
        ),
        const SizedBox(width: 8),
        // 状态点固定框占位:检测中/可达/不可达框同尺寸,结果到达时行不跳动
        Semantics(
          label: sem,
          child: SizedBox(
            key: ValueKey('srv-status-${widget.s.id}'),
            width: 10,
            height: 10,
            child: Center(child: dot),
          ),
        ),
      ],
    );
  }
}

/// 警示铃铛:琥珀色 + 角标数(后台待答的决策卡数,超 99 截断),计数变化弹跳一次
class _AskBell extends StatelessWidget {
  final int count;
  const _AskBell({required this.count});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final reduce = reduceMotion(context);
    final label = count > 99 ? '99+' : '$count';
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Icon(Icons.notifications_active_outlined, color: p.warn),
        Positioned(
          top: -5,
          right: -7,
          child: TweenAnimationBuilder<double>(
            key: ValueKey(count), // 计数变化即重放一次弹跳
            tween: Tween(begin: reduce ? 1 : 0.4, end: 1),
            duration: reduce ? Duration.zero : T.durBase,
            curve: T.curveSpring,
            builder: (_, s, child) => Transform.scale(
              scale: s,
              alignment: Alignment.center,
              child: child,
            ),
            child: Container(
              constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
              padding: const EdgeInsets.symmetric(horizontal: 3),
              decoration: BoxDecoration(
                color: p.warn,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: cs.surface, width: 1.5),
              ),
              alignment: Alignment.center,
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: T.fsMicroDecor,
                  height: 1.1,
                  fontWeight: FontWeight.w600,
                  color: cs.brightness == Brightness.dark
                      ? cs.surface
                      : p.onAction, // warn 徽标亮底上的前景,同色系亮色主题用白
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 顶栏标题:状态点 + 渐变会话名,下面按需跟断线行与“正在…”行。
/// 整块可点 = 工作区/历史树(与输入卡路径条同一入口,这里热区更高)。
/// 自订阅 controller(ListenableBuilder):页面结构签名刻意不含流式增量
/// (工具开跑/思考开合/文本增长),“正在…”行读的恰是这些值,不自订阅就
/// 卡在上次整页重建时的内容;重建范围只有本块,点击结构与回调不变。
class _ChatTitle extends StatelessWidget {
  final ChatController c;
  final VoidCallback onTap;
  const _ChatTitle({required this.c, required this.onTap});

  Color _dotColor(BuildContext ctx) {
    final p = ctx.palette;
    return c.busy
        ? p.accent
        : c.sessionId != null
        ? (!c.connected ? p.danger : p.success)
        : p.offline;
  }

  /// 状态点对读屏的一句话说明(颜色不可达,得给文字)
  String get _dotLabel => c.busy
      ? '任务进行中'
      : c.sessionId != null
      ? (!c.connected ? '连接断开·重连中' : '已连接')
      : '未连接';

  /// AppBar 第二行“正在…”:流式时把当前动作写出来(思考中/工具名·目标/回答中),
  /// 不用展开时间轴也知道它在干嘛。空闲/非流式返回 null 不占行。
  String? _busyLine() {
    if (!c.busy) return null;
    AssistantMsg? turn;
    for (final i in c.items.reversed) {
      if (i is AssistantMsg) {
        turn = i;
        break;
      }
      if (i is UserMsg) break; // 倒着最近一条流式轮
    }
    if (turn == null || !turn.streaming) return '准备中…';
    final running = turn.tools.lastWhere(
      (t) => t.running,
      orElse: () => ToolItem(id: '', name: ''),
    );
    if (running.id.isNotEmpty) {
      // 子代理工具(含盲窗占位)children 非空:显示「子代理 · agent」,不出英文工具名
      if (running.children.isNotEmpty) {
        final agent = running.children.first.agent;
        return agent.isEmpty ? '子代理' : '子代理 · $agent';
      }
      final label = prettyTool(
        running.name.isNotEmpty ? running.name : running.id,
      );
      final target = running.title.isNotEmpty ? ' · ${running.title}' : '';
      return '$label$target';
    }
    if (turn.thinkOpen) return '思考中…';
    if (turn.text.isNotEmpty) return '回答中…';
    return '等待响应…';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final cs = Theme.of(context).colorScheme;
        final p = context.palette;
        final busy = _busyLine();
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _StatusDot(
                    color: _dotColor(context),
                    pulse: c.busy,
                    semLabel: _dotLabel,
                  ),
                  const SizedBox(width: 10),
                  // 标题直接取 p.brand 实色;状态点独立取色在旁,红/绿语义色不被标题色覆盖
                  Expanded(
                    child: Text(
                      c.sessionName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.3,
                        height: 1.2,
                        color: p.brand,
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
                  style: TextStyle(
                    fontSize: T.fsMicro,
                    fontWeight: FontWeight.w500,
                    color: cs.error,
                    height: 1.3,
                  ),
                ),
              if (busy != null)
                Text(
                  busy,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: T.fsMicro,
                    fontWeight: FontWeight.w500,
                    color: cs.onSurfaceVariant,
                    height: 1.3,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// 连接状态点:8px;忙碌时呼吸(1.0→1.35,1.2s 往复),其余静态带柔光。
class _StatusDot extends StatefulWidget {
  final Color color;
  final bool pulse;

  /// 读屏可读的状态文字(颜色不可达)
  final String semLabel;
  const _StatusDot({
    required this.color,
    required this.pulse,
    required this.semLabel,
  });

  @override
  State<_StatusDot> createState() => _StatusDotState();
}

class _StatusDotState extends State<_StatusDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(covariant _StatusDot old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    // 无障碍:系统开启“减少动画”时不呼吸,只静态显示
    if (widget.pulse && !reduceMotion(context) && !_ctl.isAnimating) {
      _ctl.repeat(reverse: true);
    } else if ((!widget.pulse || reduceMotion(context)) && _ctl.isAnimating) {
      _ctl
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dot = SizedBox(
      width: 12,
      height: 16,
      child: Center(
        child: ScaleTransition(
          scale: Tween<double>(
            begin: 1,
            end: 1.35,
          ).animate(CurvedAnimation(parent: _ctl, curve: Curves.easeInOut)),
          child: Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: widget.color,
              boxShadow: [
                BoxShadow(
                  color: widget.color.withValues(alpha: 0.45),
                  blurRadius: 8,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return Semantics(label: widget.semLabel, child: dot);
  }
}
