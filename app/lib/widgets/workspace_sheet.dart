import 'dart:convert';

import 'package:flutter/material.dart';

import '../chat_controller.dart';
import '../models.dart';
import '../tokens.dart';
import '../util.dart';
import 'settings_screen.dart' show CwdPicker;

// ---------------- 工作区切换弹层 ----------------

/// 底部弹层:置顶 / 最近两段工作区,点行即切换并恢复该目录上次会话。
/// 左滑单行移除(仅隐藏记录 / 删全部会话并隐藏);「管理」进多选批量;
/// 已隐藏条目收在底部,可展开逐条恢复。
/// 数据:GET /api/workspaces(服务端从会话文件派生 + 置顶/隐藏偏好)。
Future<void> showWorkspaceSheet(BuildContext context, ChatController c) async {
  if (c.api == null) return;
  if (!LayerGuard.begin('workspaces')) return; // 连点防重
  try {
    await showModalBottomSheet(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _WorkspaceSheet(c: c),
    );
  } finally {
    LayerGuard.end('workspaces');
  }
}

class _WorkspaceSheet extends StatefulWidget {
  final ChatController c;
  const _WorkspaceSheet({required this.c});

  @override
  State<_WorkspaceSheet> createState() => _WorkspaceSheetState();
}

class _WorkspaceSheetState extends State<_WorkspaceSheet> {
  ChatController get c => widget.c;

  List<WorkspaceInfo> items = []; // 服务端返回的可见工作区(已滤隐藏)
  List<String> pins = [];
  List<String> hidden = [];
  List<WorkspaceInfo> ordered = []; // 排序结果(置顶→recent→时间)
  String home = '';
  bool loading = true;
  bool managing = false; // 多选管理态
  bool hiddenOpen = false;
  final Set<String> selected = {};

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    try {
      final r = await c.api!.get(
        '/api/workspaces',
        {'recent': jsonEncode(c.recentCwds)},
      );
      if (!mounted) return;
      setState(() {
        pins = ((r['pins'] ?? const []) as List).whereType<String>().toList();
        hidden = ((r['hidden'] ?? const []) as List)
            .whereType<String>()
            .toList();
        home = (r['home'] ?? '') as String;
        items = [
          for (final j in (r['workspaces'] ?? const []) as List)
            if (j is Map) WorkspaceInfo.fromJson(j.cast<String, dynamic>()),
        ];
        _rerank();
        loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      c.error('获取工作区列表失败: $e');
      Navigator.pop(context);
    }
  }

  void _rerank() => ordered = orderWorkspaces(items, pins, c.recentCwds);

  Future<void> _pickDir() async {
    Navigator.pop(context);
    final dir = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            CwdPicker(settings: c.settings, initial: c.settings.cwd),
      ),
    );
    if (dir != null && dir.trim().isNotEmpty) await c.switchWorkspace(dir);
  }

  Future<void> _togglePin(WorkspaceInfo w) async {
    final target = !pins.contains(w.cwd);
    setState(() {
      target ? pins.insert(0, w.cwd) : pins.remove(w.cwd);
      _rerank();
    });
    try {
      final r = await c.api!
          .post('/api/workspaces/pin', {'cwd': w.cwd, 'pinned': target});
      if (!mounted) return;
      setState(() {
        pins = ((r['pins'] ?? const []) as List).whereType<String>().toList();
        _rerank();
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        target ? pins.remove(w.cwd) : pins.insert(0, w.cwd);
        _rerank();
      });
      c.error('置顶失败: $e');
    }
  }

  /// 隐藏/恢复:服务端记账后整表重拉(服务端按 hidden 过滤列表)
  Future<void> _setHidden(List<String> cwds, {required bool value}) async {
    try {
      final r = await c.api!
          .post('/api/workspaces/hide', {'cwds': cwds, 'hidden': value});
      if (!mounted) return;
      setState(() {
        pins = ((r['pins'] ?? const []) as List).whereType<String>().toList();
        hidden = ((r['hidden'] ?? const []) as List)
            .whereType<String>()
            .toList();
      });
    } catch (e) {
      if (!mounted) return;
      c.error('操作失败: $e');
      return;
    }
    await _reload();
  }

  /// 删工作区的全部本地会话文件(运行中的由服务端跳过保留),不弹提示。
  /// 返回 {deleted, skipped} 由调用方决定提示文案;失败为 null
  Future<Map<String, int>?> _clearSessions(List<String> cwds) async {
    int deleted = 0;
    int skipped = 0;
    try {
      final r = await c.api!.post('/api/workspaces/clear-sessions', {
        'cwds': cwds,
      });
      deleted = ((r['deleted'] ?? 0) as num).toInt();
      skipped = ((r['skipped'] ?? 0) as num).toInt();
    } catch (e) {
      if (!mounted) return null;
      c.error('删除会话失败: $e');
      return null;
    }
    if (!mounted) return null;
    await _reload();
    return {'deleted': deleted, 'skipped': skipped};
  }

  /// 通用删除反馈:有删有留才提示(数量皆为 0 时无话可说)
  void _snackCleared(Map<String, int>? res) {
    if (res == null || !mounted) return;
    final d = res['deleted'] ?? 0;
    final s = res['skipped'] ?? 0;
    if (d > 0 || s > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已删 $d 个会话${s > 0 ? ',保留运行中 $s 个' : ''}'),
        ),
      );
    }
  }

  /// 左滑移除的语义选择:null=取消 / 'hide'=仅隐藏记录 / 'purge'=删全部会话并隐藏
  Future<String?> _askRemove(String name) {
    final cs = Theme.of(context).colorScheme;
    return showDialog<String>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: Text(
          '移除「$name」',
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        content: Text(
          '仅隐藏记录:会话文件保留,列表不再显示\n删会话并隐藏:该目录全部本地会话一并删除,不可恢复(正在运行任务的会话保留)',
          style: TextStyle(
            fontSize: T.fsLabel,
            height: 1.5,
            color: Theme.of(dctx).colorScheme.onSurfaceVariant,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx, 'cancel'),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dctx, 'hide'),
            child: const Text('仅隐藏记录'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: cs.error),
            onPressed: () => Navigator.pop(dctx, 'purge'),
            child: const Text('删会话并隐藏'),
          ),
        ],
      ),
    );
  }

  Future<bool> _confirmDismiss(WorkspaceInfo w) async {
    final act = await _askRemove(w.name);
    if (act == null || act == 'cancel' || !mounted) return false;
    if (act == 'hide') {
      await _setHidden([w.cwd], value: true);
    } else if (act == 'purge') {
      _snackCleared(await _clearSessions([w.cwd]));
      await _setHidden([w.cwd], value: true);
    }
    return true;
  }

  void _toggleSelect(String cwd) => setState(() {
        selected.contains(cwd) ? selected.remove(cwd) : selected.add(cwd);
      });

  Future<void> _batchHide() async {
    final list = selected.toList();
    setState(() {
      managing = false;
      selected.clear();
    });
    await _setHidden(list, value: true);
  }

  Future<void> _batchPurge() async {
    final n = selected.length;
    final cs = Theme.of(context).colorScheme;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: Text(
          '删除 $n 个工作区的全部会话?',
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        content: Text(
          '这些目录的全部本地会话文件将一并删除,不可恢复;运行中/打开中的会话会保留。',
          style: TextStyle(
            fontSize: T.fsLabel,
            height: 1.5,
            color: Theme.of(dctx).colorScheme.onSurfaceVariant,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: cs.error),
            onPressed: () => Navigator.pop(dctx, true),
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final list = selected.toList();
    setState(() {
      managing = false;
      selected.clear();
    });
    _snackCleared(await _clearSessions(list));
    await _setHidden(list, value: true);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final cur = c.openCwd ?? (c.temp ? ChatController.tempCwd : c.settings.cwd);
    final pinnedRows = ordered.where((w) => pins.contains(w.cwd)).toList();
    final restRows = ordered.where((w) => !pins.contains(w.cwd)).toList();

    final children = <Widget>[];
    if (loading) {
      children.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 48),
          child: Center(
            child: CircularProgressIndicator(strokeWidth: 2, color: cs.primary),
          ),
        ),
      );
    } else if (ordered.isEmpty && hidden.isEmpty) {
      children.add(_empty(context));
    } else {
      if (pinnedRows.isNotEmpty) children.add(_sectionLabel(context, '置顶'));
      children.addAll(pinnedRows.map((w) => _row(context, w, cur)));
      if (restRows.isNotEmpty) {
        children.add(_sectionLabel(context, '最近'));
      }
      children.addAll(restRows.map((w) => _row(context, w, cur)));
    }
    // 已隐藏段:管理态不显示,避免混选
    if (!managing && !loading && hidden.isNotEmpty) {
      children.add(_hiddenSection(context));
    }

    return SafeArea(
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.72,
        child: Column(
          children: [
            _header(context),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                children: children,
              ),
            ),
            if (managing) _batchBar(context, cs),
          ],
        ),
      ),
    );
  }

  Widget _header(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 6, 8, 2),
      child: Row(
        children: [
          Text(
            managing ? '已选 ${selected.length}' : '工作区 (${ordered.length})',
            style: const TextStyle(
              fontSize: 15,
              height: 1.3,
              fontWeight: FontWeight.w700,
            ),
          ),
          const Spacer(),
          if (!managing)
            TextButton(onPressed: _pickDir, child: const Text('选择目录')),
          TextButton(
            onPressed: () => setState(() {
              managing = !managing;
              selected.clear();
            }),
            child: Text(managing ? '完成' : '管理'),
          ),
        ],
      ),
    );
  }

  Widget _empty(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40),
      child: Column(
        children: [
          Text(
            '还没有工作区',
            style: TextStyle(
              fontSize: T.fsBody,
              height: 1.4,
              color: cs.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _pickDir,
            icon: const Icon(Icons.folder_open_outlined, size: 17),
            label: const Text('选择目录'),
          ),
        ],
      ),
    );
  }

  Widget _sectionLabel(BuildContext context, String label) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
      child: Text(
        label,
        style: TextStyle(
          fontSize: T.fsLabel,
          height: 1.3,
          fontWeight: FontWeight.w600,
          color: cs.onSurfaceVariant,
        ),
      ),
    );
  }

  String _shortPath(String p) {
    if (home.isEmpty) return p;
    if (p == home) return '~';
    if (p.startsWith('$home/')) return '~${p.substring(home.length)}';
    return p;
  }

  String _sub(WorkspaceInfo w) {
    final pp = '${_shortPath(w.parent)}/';
    if (w.sessionCount == 0) return '$pp · 还没有会话';
    final t = w.modified == 0
        ? ''
        : '${relTime(DateTime.fromMillisecondsSinceEpoch(w.modified).toIso8601String())} · ';
    return '$pp · $t${w.sessionCount} 个会话';
  }

  Widget _row(BuildContext context, WorkspaceInfo w, String cur) {
    final cs = Theme.of(context).colorScheme;
    final palette = context.palette;
    final isCur = w.cwd == cur;
    final isPinned = pins.contains(w.cwd);
    final isSel = selected.contains(w.cwd);
    final dim = managing && !isSel;

    final tile = Material(
      color: isCur ? cs.primary.withValues(alpha: 0.10) : palette.fillSubtle,
      borderRadius: BorderRadius.circular(T.rBubble),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        leading: managing
            ? Checkbox(value: isSel, onChanged: (_) => _toggleSelect(w.cwd))
            : CircleAvatar(
                radius: 17,
                backgroundColor: cs.primary.withValues(alpha: 0.10),
                child: Icon(
                  isPinned ? Icons.push_pin_rounded : Icons.folder_outlined,
                  size: 17,
                  color: dim ? cs.onSurfaceVariant : cs.primary,
                ),
              ),
        title: Text(
          w.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 14,
            height: 1.3,
            fontWeight: isCur ? FontWeight.w600 : FontWeight.w500,
            color: dim ? cs.onSurfaceVariant : cs.onSurface,
          ),
        ),
        subtitle: Text.rich(
          TextSpan(
            style: TextStyle(
              fontSize: T.fsMicro,
              height: 1.3,
              color: cs.onSurfaceVariant,
            ),
            children: [
              if (w.running > 0) ...[
                WidgetSpan(
                  alignment: PlaceholderAlignment.middle,
                  child: Padding(
                    padding: const EdgeInsets.only(right: 3),
                    child: Icon(
                      Icons.play_circle_rounded,
                      size: 12,
                      color: cs.primary,
                    ),
                  ),
                ),
                const TextSpan(text: '运行中 · '),
              ],
              TextSpan(text: _sub(w)),
            ],
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: managing
            ? null
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isCur) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: cs.primary.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(T.rInner),
                      ),
                      child: Text(
                        '当前',
                        style: TextStyle(
                          fontSize: T.fsMicro,
                          height: 1.2,
                          fontWeight: FontWeight.w600,
                          color: cs.primary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 2),
                  ],
                  IconButton(
                    tooltip: isPinned ? '取消置顶' : '置顶',
                    icon: Icon(
                      isPinned
                          ? Icons.push_pin_rounded
                          : Icons.push_pin_outlined,
                      size: 18,
                      color: isPinned ? cs.primary : cs.onSurfaceVariant,
                    ),
                    onPressed: () => _togglePin(w),
                  ),
                ],
              ),
        onTap: managing
            ? () => _toggleSelect(w.cwd)
            : () {
                Navigator.pop(context);
                c.switchWorkspace(w.cwd);
              },
      ),
    );

    // 置顶行/管理态不做侧滑(置顶行要先取消置顶)
    if (managing || isPinned) {
      return Padding(padding: const EdgeInsets.only(bottom: 6), child: tile);
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Dismissible(
        key: ValueKey('ws-v-${w.cwd}'),
        direction: DismissDirection.endToStart,
        confirmDismiss: (_) => _confirmDismiss(w),
        background: Container(
          alignment: Alignment.centerRight,
          padding: const EdgeInsets.only(right: 18),
          decoration: BoxDecoration(
            color: cs.errorContainer,
            borderRadius: BorderRadius.circular(T.rBubble),
          ),
          child: Icon(
            Icons.delete_outline_rounded,
            size: 20,
            color: cs.onErrorContainer,
          ),
        ),
        child: tile,
      ),
    );
  }

  Widget _hiddenSection(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 12),
        InkWell(
          borderRadius: BorderRadius.circular(T.rInner),
          onTap: () => setState(() => hiddenOpen = !hiddenOpen),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '已隐藏 (${hidden.length})',
                  style: TextStyle(
                    fontSize: T.fsLabel,
                    height: 1.3,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  hiddenOpen
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  size: 16,
                  color: cs.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
        if (hiddenOpen)
          for (final cwd in hidden) _hiddenRow(context, cwd),
      ],
    );
  }

  /// 已隐藏条目的彻底删除:删全部会话 + 移除隐藏记录(条目完全消失;二次确认)
  Future<void> _purgeHidden(String cwd) async {
    final cs = Theme.of(context).colorScheme;
    final parts = cwd.split('/').where((s) => s.isNotEmpty).toList();
    final name = parts.isEmpty ? cwd : parts.last;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: Text(
          '彻底删除「$name」?',
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        content: Text(
          '该目录全部本地会话文件将删除,不可恢复;正在运行任务的会话保留,此时条目仍留在已隐藏。',
          style: TextStyle(
            fontSize: T.fsLabel,
            height: 1.5,
            color: Theme.of(dctx).colorScheme.onSurfaceVariant,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: cs.error),
            onPressed: () => Navigator.pop(dctx, true),
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final res = await _clearSessions([cwd]);
    if (!mounted || res == null) return;
    final skipped = res['skipped'] ?? 0;
    if (skipped > 0) {
      // 有会话还在跑被服务端保留:此时摘隐藏记录会让目录带着残余会话跳回「最近」,留在已隐藏
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '已删 ${res['deleted']} 个会话,仍有运行中的 $skipped 个,条目保留在已隐藏',
          ),
        ),
      );
      return;
    }
    _snackCleared(res);
    c.forgetWorkspace(cwd); // 从客户端「最近」记忆抹掉,否则 recent 兜底让它复活
    await _setHidden([cwd], value: false);
  }

  Widget _hiddenRow(BuildContext context, String cwd) {
    final cs = Theme.of(context).colorScheme;
    final palette = context.palette;
    final parts = cwd.split('/').where((s) => s.isNotEmpty).toList();
    final name = parts.isEmpty ? cwd : parts.last;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: palette.fillSubtle,
        borderRadius: BorderRadius.circular(T.rBubble),
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
          leading: Icon(
            Icons.visibility_off_outlined,
            size: 17,
            color: cs.onSurfaceVariant,
          ),
          title: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13,
              height: 1.3,
              fontWeight: FontWeight.w500,
              color: cs.onSurfaceVariant,
            ),
          ),
          subtitle: Text(
            _shortPath(cwd),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: T.fsMicro,
              height: 1.3,
              color: cs.onSurfaceVariant,
            ),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton(
                onPressed: () => _setHidden([cwd], value: false),
                child: const Text('恢复'),
              ),
              IconButton(
                tooltip: '彻底删除',
                icon: Icon(Icons.delete_forever_rounded,
                    size: 19, color: cs.error),
                onPressed: () => _purgeHidden(cwd),
              ),
            ],
          ),
          onTap: () => _setHidden([cwd], value: false),
        ),
      ),
    );
  }

  Widget _batchBar(BuildContext context, ColorScheme cs) {
    final n = selected.length;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      decoration: BoxDecoration(
        color: context.palette.fillSubtle,
        borderRadius: BorderRadius.circular(T.rBubble),
      ),
      child: Row(
        children: [
          Checkbox(
            value: ordered.isNotEmpty && n == ordered.length,
            onChanged: (v) => setState(() {
              if (v == true) {
                selected.addAll(ordered.map((w) => w.cwd));
              } else {
                selected.clear();
              }
            }),
          ),
          Text(
            '全选',
            style: TextStyle(fontSize: T.fsLabel, fontWeight: FontWeight.w500),
          ),
          const Spacer(),
          TextButton(
            onPressed: n == 0 ? null : _batchHide,
            child: Text('隐藏${n > 0 ? ' ($n)' : ''}'),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: cs.error),
            onPressed: n == 0 ? null : _batchPurge,
            child: Text('删会话${n > 0 ? ' ($n)' : ''}'),
          ),
        ],
      ),
    );
  }
}
