// part of package_manage_page.dart — 包详情底单 + 卸载
// 从管理页 State 拆出来:主文件已近千行;这里只用 extension,刷 UI 一律走类内的 setState 转发(_runUpdate/_runRemove)
part of 'package_manage_page.dart';

extension _PackageDetailSheet on _PackageManagePageState {
  void _showDetail(BuildContext context, PiPackage pkg, bool offline) {
    final cs = Theme.of(context).colorScheme;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(18, 4, 18, 20),
        // 小屏 + 长安装路径会超高:整张底单可滚,不靠固定高度
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      pkg.name,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurface,
                      ),
                    ),
                  ),
                  if (pkg.version != null)
                    _pill(ctx, 'v${pkg.version}', cs.primary),
                ],
              ),
              const SizedBox(height: 12),
              _metaRow(ctx, '来源', pkg.source, copyable: true),
              _metaRow(
                ctx,
                '作用域',
                pkg.scope == 'project'
                    ? '当前项目 (.pi/settings.json)'
                    : '全局 (~/.pi/agent/settings.json)',
              ),
              _metaRow(ctx, '状态', pkg.installed ? '已安装' : '未安装'),
              if (pkg.installedPath != null)
                _metaRow(ctx, '安装路径', pkg.installedPath!, copyable: true),
              _metaRow(
                ctx,
                '提供能力',
                '${pkg.skills} 个 Skill · ${pkg.extensions} 个插件',
              ),
              if (pkg.filtered) _metaRow(ctx, '过滤规则', 'settings 中启用了部分过滤'),
              const SizedBox(height: 14),
              if (pkg.updatable && !offline)
                FilledButton.icon(
                  key: const ValueKey('pkg-detail-update'),
                  onPressed: _updating == null && !_checkingUpdates
                      ? () {
                          Navigator.pop(ctx);
                          _runUpdate(source: pkg.source);
                        }
                      : null,
                  icon: const Icon(Icons.upgrade_rounded, size: 18),
                  label: Text(
                    pkg.updateDisplayName != null ? '更新到最新版' : '重新拉取更新',
                  ),
                )
              else
                Text(
                  offline ? '离线模式下不可更新' : '本地路径包不走远程更新,直接编辑对应目录即可',
                  style: TextStyle(
                    fontSize: T.fsMicro,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                key: const ValueKey('pkg-detail-remove'),
                style: OutlinedButton.styleFrom(foregroundColor: cs.error),
                onPressed: _updating == null && !_checkingUpdates
                    ? () => _confirmRemove(ctx, pkg)
                    : null,
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                label: Text(pkg.kind == 'local' ? '从配置移除(不删目录)' : '卸载'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // 卸载是不可逆的(目录型包会被 npm uninstall / 删缓存):确认框走系统对话框,危险按钮放右边
  void _confirmRemove(BuildContext ctx, PiPackage pkg) {
    final cs = Theme.of(context).colorScheme;
    Navigator.pop(ctx);
    showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(
          pkg.kind == 'local' ? '移除 ${pkg.name}?' : '卸载 ${pkg.name}?',
        ),
        content: Text(
          '${pkg.source}\n\n'
          '会从${pkg.scope == 'project' ? '项目' : '全局'} settings 里摘掉这个包'
          '${pkg.kind == 'local' ? '(不动目录本身)' : ',并删除已安装的文件'};'
          '它提供的 ${pkg.skills} 个 Skill、${pkg.extensions} 个插件会随之消失。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('pkg-remove-confirm'),
            style: FilledButton.styleFrom(
              backgroundColor: cs.error,
              foregroundColor: cs.onError,
            ),
            onPressed: () => Navigator.pop(d, true),
            child: Text(pkg.kind == 'local' ? '移除' : '卸载'),
          ),
        ],
      ),
    ).then((ok) {
      if (ok == true && mounted) _runRemove(pkg);
    });
  }

  Widget _metaRow(
    BuildContext context,
    String label,
    String value, {
    bool copyable = false,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 72,
            child: Text(
              label,
              style: TextStyle(fontSize: T.fsMicro, color: cs.onSurfaceVariant),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: TextStyle(
                fontSize: T.fsMicro,
                height: 1.4,
                fontFamily: copyable ? 'monospace' : null,
                color: cs.onSurface,
              ),
            ),
          ),
          if (copyable)
            InkWell(
              borderRadius: BorderRadius.circular(T.rInner),
              onTap: () {
                Clipboard.setData(ClipboardData(text: value));
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('已复制'),
                    duration: Duration(seconds: 1),
                  ),
                );
              },
              child: Padding(
                padding: const EdgeInsets.all(2),
                child: Icon(
                  Icons.copy_rounded,
                  size: 14,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
