part of 'settings_screen.dart';

// ---------------- 多服务器管理页 ----------------

/// 已保存的多台服务器管理:切换启用项、编辑、删除与新增。
/// 所有变更经回调立即落盘并同步父页状态,不额外保留"保存"按钮。
class _ServerManagePage extends StatefulWidget {
  final List<ServerProfile> servers;
  final String initialActiveId;
  final Future<void> Function(String id) onSelect;
  final Future<bool> Function(ServerProfile s, {bool isNew}) onEdit;
  final Future<String?> Function(ServerProfile s) onDelete;
  final Future<ServerProfile?> Function() onAdd;
  const _ServerManagePage({
    required this.servers,
    required this.initialActiveId,
    required this.onSelect,
    required this.onEdit,
    required this.onDelete,
    required this.onAdd,
  });

  @override
  State<_ServerManagePage> createState() => _ServerManagePageState();
}

class _ServerManagePageState extends State<_ServerManagePage> {
  late String _activeId = widget.initialActiveId;

  Future<void> _pick(String id) async {
    if (id == _activeId) return;
    setState(() => _activeId = id);
    await widget.onSelect(id);
  }

  Future<void> _edit(ServerProfile s) async {
    final ok = await widget.onEdit(s, isNew: false);
    if (ok && mounted) setState(() {});
  }

  Future<void> _delete(ServerProfile s) async {
    final nextActive = await widget.onDelete(s);
    if (nextActive == null || !mounted) return;
    setState(() => _activeId = nextActive);
  }

  Future<void> _add() async {
    final added = await widget.onAdd();
    if (added == null || !mounted) return;
    setState(() {});
    _showAddedSnack(added);
  }

  void _showAddedSnack(ServerProfile added) {
    final label = added.name.isEmpty ? added.serverUrl : added.name;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('已添加「$label」'),
          behavior: SnackBarBehavior.floating,
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          action: SnackBarAction(
            label: '立即切换',
            onPressed: () => _pick(added.id),
          ),
        ),
      );
  }

  Widget _tile(BuildContext context, ServerProfile s) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final on = s.id == _activeId;
    final title = s.name.isNotEmpty
        ? s.name
        : (s.serverUrl.isNotEmpty ? s.serverUrl : '未命名服务器');
    final cwdText = s.cwd.isEmpty ? '' : compactPath(shortHome(s.cwd, ''));
    return InkWell(
      borderRadius: BorderRadius.circular(T.rInner),
      onTap: () => _pick(s.id),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
        child: Row(
          children: [
            Radio<String>(value: s.id, visualDensity: VisualDensity.compact),
            const SizedBox(width: 2),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: T.fsBody,
                            height: 1.3,
                            fontWeight: FontWeight.w600,
                            color: cs.onSurface,
                          ),
                        ),
                      ),
                      if (on) ...[
                        const SizedBox(width: 8),
                        _statusPill(
                          context,
                          '使用中',
                          color: p.success,
                          bg: p.success.withValues(alpha: 0.14),
                        ),
                      ],
                    ],
                  ),
                  if (s.name.isNotEmpty && s.serverUrl.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      s.serverUrl,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: T.fsMicro,
                        height: 1.3,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                  if (cwdText.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Icon(
                          Icons.folder_outlined,
                          size: 13,
                          color: cs.onSurfaceVariant,
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            cwdText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: T.fsMicro,
                              height: 1.3,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            IconButton(
              tooltip: '编辑',
              visualDensity: VisualDensity.compact,
              icon: Icon(
                Icons.edit_outlined,
                size: 18,
                color: cs.onSurfaceVariant,
              ),
              onPressed: () => _edit(s),
            ),
            if (widget.servers.length > 1)
              IconButton(
                tooltip: '删除',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  Icons.delete_outline,
                  size: 18,
                  color: cs.onSurfaceVariant,
                ),
                onPressed: () => _delete(s),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('服务器管理'),
        actions: [
          IconButton(
            tooltip: '添加服务器',
            icon: const Icon(Icons.add_rounded),
            onPressed: _add,
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Container(
        decoration: BoxDecoration(gradient: context.palette.bgGradient),
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
            children: [
              _section(
                context,
                '已保存的服务器 · ${widget.servers.length} 台',
                first: true,
              ),
              _card(
                context,
                RadioGroup<String>(
                  groupValue: _activeId,
                  onChanged: (v) {
                    if (v != null) _pick(v);
                  },
                  child: Column(
                    children: [
                      for (final s in widget.servers) ...[
                        _tile(context, s),
                        _hairline(context),
                      ],
                      _entryRow(
                        context,
                        icon: Icons.add_rounded,
                        color: cs.primary,
                        title: '添加服务器',
                        subtitle: '配置一台新的 Pi 服务器',
                        onTap: _add,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 18),
              _footer(context, '切换或修改后立即保存，返回聊天页自动生效'),
            ],
          ),
        ),
      ),
    );
  }
}
