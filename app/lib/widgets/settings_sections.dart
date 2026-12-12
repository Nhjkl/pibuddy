part of 'settings_screen.dart';

// ---------------- 设置页的分组卡片与底部保存栏 ----------------

/// 底部保存栏:挂在 Scaffold.bottomNavigationBar,拇指热区稳定
class _SaveBar extends StatelessWidget {
  final VoidCallback onSave;
  const _SaveBar({required this.onSave});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: SizedBox(
          height: 48,
          child: FilledButton.icon(
            onPressed: onSave,
            icon: const Icon(Icons.check_rounded, size: 19),
            label: const Text('保存配置'),
          ),
        ),
      ),
    );
  }
}

/// 服务器组:单选已有服务器 + 「添加服务器」入口;列表没回来前只给一个小菊花。
/// 条目本身由页面绘制(要改页面状态),这里只负责排布与选中。
class _ServersCard extends StatelessWidget {
  final bool loaded;
  final List<ServerProfile> servers;
  final String activeId;
  final Widget Function(ServerProfile s) tileBuilder;
  final ValueChanged<String> onPick;
  final VoidCallback onAdd;
  const _ServersCard({
    required this.loaded,
    required this.servers,
    required this.activeId,
    required this.tileBuilder,
    required this.onPick,
    required this.onAdd,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return _card(
      context,
      loaded
          ? RadioGroup<String>(
              groupValue: activeId,
              onChanged: (v) {
                if (v != null) onPick(v);
              },
              child: Column(
                children: [
                  for (final s in servers) ...[
                    tileBuilder(s),
                    _hairline(context),
                  ],
                  _entryRow(
                    context,
                    Icons.add_circle_outline,
                    cs.primary,
                    '添加服务器',
                    '配置一台新的 Pi 服务器',
                    onAdd,
                  ),
                ],
              ),
            )
          : const Padding(
              padding: EdgeInsets.symmetric(vertical: 18),
              child: Center(
                child: SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            ),
    );
  }
}

/// 能力与诊断组:错误日志 / MCP 列表 / Skill 管理 / Pi 包管理 / 插件列表
class _ToolsCard extends StatelessWidget {
  final VoidCallback onOpenLog;
  final VoidCallback onOpenMcp;
  final VoidCallback onOpenSkills;
  final VoidCallback onOpenPackages;
  final VoidCallback onOpenExtensions;
  const _ToolsCard({
    required this.onOpenLog,
    required this.onOpenMcp,
    required this.onOpenSkills,
    required this.onOpenPackages,
    required this.onOpenExtensions,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return _card(
      context,
      Column(
        children: [
          _entryRow(
            context,
            Icons.report_outlined,
            cs.error,
            '错误日志',
            '最近的连接与运行报错',
            onOpenLog,
          ),
          _hairline(context),
          _entryRow(
            context,
            Icons.extension_outlined,
            cs.primary,
            'MCP 列表',
            '模型可调用的外部工具服务器',
            onOpenMcp,
          ),
          _hairline(context),
          _entryRow(
            context,
            Icons.auto_awesome_outlined,
            cs.secondary,
            'Skill 管理',
            '启停、来源与详情',
            onOpenSkills,
          ),
          _hairline(context),
          _entryRow(
            context,
            Icons.inventory_2_outlined,
            cs.primary,
            'Pi 包管理',
            '已装 npm / git / 本地包与更新',
            onOpenPackages,
          ),
          _hairline(context),
          _entryRow(
            context,
            Icons.widgets_outlined,
            cs.tertiary,
            '插件列表',
            '已加载的扩展插件与加载报错',
            onOpenExtensions,
          ),
        ],
      ),
    );
  }
}

/// 触感反馈开关
class _HapticsCard extends StatelessWidget {
  final bool value;
  final ValueChanged<bool> onChanged;
  const _HapticsCard({required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return _card(
      context,
      SwitchListTile(
        value: value,
        onChanged: onChanged,
        secondary: Icon(Icons.vibration_outlined, size: 20, color: cs.primary),
        title: Text(
          '触感反馈',
          style: TextStyle(
            fontSize: T.fsBody,
            fontWeight: FontWeight.w600,
            color: cs.onSurface,
          ),
        ),
        subtitle: Text(
          '发送/删除等关键操作时轻微震动',
          style: TextStyle(fontSize: T.fsLabel, color: cs.onSurfaceVariant),
        ),
      ),
    );
  }
}

/// 桌面小组件入口(Android):尝试一键加桌,并提供 OriginOS / 国产桌面手动查找指引
class _DesktopWidgetCard extends StatefulWidget {
  const _DesktopWidgetCard();

  @override
  State<_DesktopWidgetCard> createState() => _DesktopWidgetCardState();
}

class _DesktopWidgetCardState extends State<_DesktopWidgetCard> {
  int _count = 0;

  @override
  void initState() {
    super.initState();
    _reloadCount();
  }

  Future<void> _reloadCount() async {
    final c = await WidgetSync.widgetCount();
    if (mounted && c != _count) setState(() => _count = c);
  }

  /// 原生小组件没有 adb 可看:后台异常、拉取失败原因都记在原生诊断环形缓冲里,这里取出来展示
  Future<void> _showDiag() async {
    final text = await WidgetSync.diagText();
    if (!mounted) return;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('小组件诊断'),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: SelectableText(text.isEmpty ? '暂无诊断记录' : text),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> _onTap() async {
    final before = await WidgetSync.widgetCount();
    final res = await WidgetSync.requestPin();
    // 稍等系统响应,检查是否已实际落桌(OriginOS 对未上架应用常静默吞掉 requestPin)
    await Future<void>.delayed(const Duration(milliseconds: 500));
    final after = await WidgetSync.widgetCount();
    if (!mounted) return;
    if (after != _count) setState(() => _count = after);
    if (after > before) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('已添加 PiBuddy 桌面小组件')));
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('添加桌面小组件'),
        content: Text(
          res.requested
              ? '已向桌面发送添加请求。如果桌面没有自动出现（iQOO / OriginOS 会拦截未上架应用的一键加桌），请手动添加：\n\n'
                    '1. 在桌面空白处长按（或双指捏合）→ 点「组件 / 原子组件」\n'
                    '2. 滑到页面最底部 → 点「应用挂件 / 更多组件 / 经典插件」\n'
                    '3. 向下找到「PiBuddy」→ 拖动 4×2 卡片到桌面\n\n'
                    '提示：长按桌面上的 PiBuddy 图标，部分系统也会直接出现「微件」入口。'
              : '请从桌面手动添加 PiBuddy 小组件：\n\n'
                    '1. 在桌面空白处长按（或双指捏合）→ 点「组件 / 原子组件」\n'
                    '2. 滑到页面最底部 → 点「应用挂件 / 更多组件 / 经典插件」\n'
                    '3. 找到「PiBuddy」并拖动 4×2 卡片到桌面',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  /// 息屏/开机后的自动同步依赖系统后台权限:国产 ROM 默认全关,这里给一份逐项核对清单
  Future<void> _showBgGuide() async {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('通知与后台同步'),
        content: const Text(
          '让小组件在息屏、开机后也能自动同步：\n\n'
          '1. 通知权限：系统设置 → 应用 → PiBuddy → 通知，允许通知（任务完成与决策卡提醒都走这里）\n'
          '2. 自启动：iQOO / vivo 需在 设置 → 应用 → PiBuddy → 允许自启动，否则开机后小组件要等下次打开 App 才刷新\n'
          '3. 后台耗电管理：设为「允许后台高耗电」或不限制，息屏后自动刷新才会继续\n'
          '4. 多任务界面把 PiBuddy 下拉锁定，避免被一键清理\n\n'
          '全部放开后，息屏时卡片约 1～2 分钟刷新一次；亮屏解锁会立即刷新。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return _card(
      context,
      Column(
        children: [
          _entryRow(
            context,
            Icons.dashboard_customize_outlined,
            cs.primary,
            '桌面小组件',
            _count > 0
                ? '已添加 $_count 个 · 支持 4×2 / 4×4 拖拽调节'
                : '4×2 / 4×4 任务流、决策卡与快捷派活',
            _onTap,
          ),
          _hairline(context),
          _entryRow(
            context,
            Icons.bug_report_outlined,
            cs.secondary,
            '小组件诊断',
            '刷新失败、后台异常与自动重连记录',
            _showDiag,
          ),
          _hairline(context),
          _entryRow(
            context,
            Icons.notifications_active_outlined,
            cs.tertiary,
            '通知与后台同步',
            '息屏、开机后自动刷新的系统设置清单',
            _showBgGuide,
          ),
        ],
      ),
    );
  }
}

/// 版本与更新(Android):server /api/version 扫 dl 目录自动推导;有新版时给下载按钮
class _VersionCard extends StatelessWidget {
  final Future<List<dynamic>> future;
  final String serverUrl;
  const _VersionCard({required this.future, required this.serverUrl});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return _card(
      context,
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: FutureBuilder(
          future: future,
          builder: (_, snap) {
            if (!snap.hasData) {
              return const SizedBox(
                height: 20,
                child: Center(
                  child: SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              );
            }
            final cur = (snap.data![0] as PackageInfo).version;
            final r = snap.data![1] as Map<String, dynamic>;
            final lat = r['latest'] as String?;
            final apk = r['apk'] as String?;
            final newer = lat != null && isNewer(lat, cur);
            return Row(
              children: [
                Icon(
                  Icons.system_update_alt_outlined,
                  size: 18,
                  color: cs.onSurfaceVariant,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    lat == null
                        ? '当前 v$cur · 无法获取最新版本'
                        : newer
                        ? '当前 v$cur · 最新 v$lat'
                        : 'v$cur · 已是最新',
                    style: TextStyle(
                      fontSize: T.fsBody,
                      height: 1.3,
                      color: cs.onSurface,
                    ),
                  ),
                ),
                if (newer && apk != null)
                  FilledButton.tonal(
                    onPressed: () => launchUrl(
                      Uri.parse('$serverUrl/dl/$apk'),
                      mode: LaunchMode.externalApplication,
                    ),
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    child: const Text('下载'),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
