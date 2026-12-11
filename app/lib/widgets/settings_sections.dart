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
