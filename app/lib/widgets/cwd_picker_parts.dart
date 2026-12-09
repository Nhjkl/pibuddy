// 服务器目录选择器的纯渲染段:面包屑 / 子目录列表 / 底部最近使用 + 确认。
// 目录加载、最近记录回写与 pop 结果留在 cwd_picker.dart 的 _CwdPickerState;这里只收值与回调。
part of 'settings_screen.dart';

/// 面包屑:当前路径(整条进 Tooltip,只展示短标签)+ 返回上级;
/// [parent] 为 null(根目录)时整条不可点
class _CwdCrumb extends StatelessWidget {
  final String cur;
  final String? parent;
  final String label;
  final VoidCallback? onUp;
  const _CwdCrumb({
    required this.cur,
    required this.parent,
    required this.label,
    required this.onUp,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
      child: Material(
        color: context.palette.fillSubtle,
        borderRadius: BorderRadius.circular(T.rBubble),
        child: InkWell(
          borderRadius: BorderRadius.circular(T.rBubble),
          onTap: onUp,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: Row(
              children: [
                Icon(
                  parent != null
                      ? Icons.arrow_upward_rounded
                      : Icons.folder_rounded,
                  size: 16,
                  color: parent != null ? cs.primary : cs.onSurfaceVariant,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Tooltip(
                    message: cur,
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: T.fsLabel,
                        height: 1.3,
                        color: cs.onSurface,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
                if (parent != null)
                  Text(
                    '上一级',
                    style: TextStyle(
                      fontSize: T.fsMicro,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 子目录列表:隐藏目录按开关过滤;点整行进入,路径拼接交给 [onOpen]
class _CwdDirList extends StatelessWidget {
  final List<String> dirs;
  final bool showHidden;
  final String cur;
  final ValueChanged<String> onOpen;
  const _CwdDirList({
    required this.dirs,
    required this.showHidden,
    required this.cur,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
      itemCount: dirs.where((d) => showHidden || !d.startsWith('.')).length,
      itemBuilder: (_, i) {
        final visible = dirs.where((d) => showHidden || !d.startsWith('.'));
        final d = visible.elementAt(i);
        final hidden = d.startsWith('.');
        return Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Material(
            color: context.palette.fillSubtle,
            borderRadius: BorderRadius.circular(T.rBubble),
            child: ListTile(
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 2,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(T.rBubble),
              ),
              leading: Icon(
                hidden ? Icons.folder_special_outlined : Icons.folder_outlined,
                size: 20,
                color: hidden ? cs.onSurfaceVariant : cs.tertiary,
              ),
              title: Text(
                d,
                style: TextStyle(
                  fontSize: T.fsBody,
                  height: 1.3,
                  color: cs.onSurface,
                ),
              ),
              trailing: Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: cs.onSurfaceVariant,
              ),
              onTap: () => onOpen('$cur/$d'.replaceAll('/+', '/')),
            ),
          ),
        );
      },
    );
  }
}

/// 底栏:最近使用(仅在初始目录未导航时出,点Chip 直接选用)+「使用此目录」
class _CwdPickerBottom extends StatelessWidget {
  final List<String> recents;
  final bool showRecents;
  final ValueChanged<String> onPickRecent;
  final VoidCallback onUseCurrent;
  const _CwdPickerBottom({
    required this.recents,
    required this.showRecents,
    required this.onPickRecent,
    required this.onUseCurrent,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showRecents)
              Container(
                height: 44,
                margin: const EdgeInsets.only(bottom: 8),
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: recents.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 8),
                  itemBuilder: (_, i) {
                    final r = recents[i];
                    final segs = r.split('/').where((s) => s.isNotEmpty);
                    final label = segs.isEmpty ? r : segs.last;
                    return ActionChip(
                      label: Text(
                        label,
                        style: TextStyle(
                          fontSize: T.fsMicro,
                          color: cs.onSurface,
                        ),
                      ),
                      tooltip: r,
                      onPressed: () => onPickRecent(r),
                    );
                  },
                ),
              ),
            FilledButton.icon(
              icon: const Icon(Icons.check_rounded, size: 19),
              label: const Text('使用此目录'),
              onPressed: onUseCurrent,
            ),
          ],
        ),
      ),
    );
  }
}
