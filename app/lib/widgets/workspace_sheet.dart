import 'dart:convert';

import 'package:flutter/material.dart';

import '../chat_controller.dart';
import '../models.dart';
import '../tokens.dart';
import '../util.dart';
import 'settings_screen.dart' show CwdPicker;

// ---------------- 工作区切换弹层 ----------------

/// 底部弹层:置顶 / 最近 两段工作区,点行即切换并恢复该目录上次会话。
/// 数据:GET /api/workspaces(服务端从会话文件派生 + 客户端 recent 兑底);
/// 排序在客户端(orderWorkspaces):置顶 → 最近切换 → 最近会话时间。
Future<void> showWorkspaceSheet(BuildContext context, ChatController c) async {
  if (c.api == null) return;
  if (!LayerGuard.begin('workspaces')) return; // 连点防重
  try {
    final r = await c.api!.get('/api/workspaces', {
      'recent': jsonEncode(c.recentCwds),
    });
    final pins = ((r['pins'] ?? const []) as List).whereType<String>().toList();
    final items = [
      for (final j in (r['workspaces'] ?? const []) as List)
        if (j is Map) WorkspaceInfo.fromJson(j.cast<String, dynamic>()),
    ];
    var ordered = orderWorkspaces(items, pins, c.recentCwds);
    if (!context.mounted) return;
    await showModalBottomSheet(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheet) => _WorkspaceSheet(
          c: c,
          items: items,
          pins: pins,
          ordered: ordered,
          home: (r['home'] ?? '') as String,
          onChanged: (next) => setSheet(() => ordered = next),
        ),
      ),
    );
  } catch (e) {
    c.error('获取工作区列表失败: $e');
  } finally {
    LayerGuard.end('workspaces');
  }
}

class _WorkspaceSheet extends StatelessWidget {
  final ChatController c;
  final List<WorkspaceInfo> items; // 服务端原始列表(置顶乐观更新后按它重排)
  final List<String> pins; // 置顶 cwd(弹层内乐观增删,再与服务端对账)
  final List<WorkspaceInfo> ordered; // 已排序的全部行
  final String home; // 服务器 home,路径缩 ~ 用
  final void Function(List<WorkspaceInfo> next) onChanged;

  const _WorkspaceSheet({
    required this.c,
    required this.items,
    required this.pins,
    required this.ordered,
    required this.home,
    required this.onChanged,
  });

  void _rerank() => onChanged(orderWorkspaces(items, pins, c.recentCwds));

  /// 「选择目录」:关本弹层,进目录选择页,选定后直接切换
  Future<void> _pickDir(BuildContext context) async {
    Navigator.pop(context);
    final dir = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            CwdPicker(settings: c.settings, initial: c.settings.cwd),
      ),
    );
    if (dir != null && dir.trim().isNotEmpty) {
      await c.switchWorkspace(dir.trim());
    }
  }

  /// 置顶/取消:乐观更新(行立即换段),失败回滚
  Future<void> _togglePin(WorkspaceInfo w) async {
    final target = !pins.contains(w.cwd);
    if (target) {
      pins.insert(0, w.cwd); // 与服务端一致:最近置顶在前
    } else {
      pins.remove(w.cwd);
    }
    _rerank();
    try {
      final r = await c.api!.post('/api/workspaces/pin', {
        'cwd': w.cwd,
        'pinned': target,
      });
      pins
        ..clear()
        ..addAll(((r['pins'] ?? const []) as List).whereType<String>());
      _rerank();
    } catch (e) {
      if (target) {
        pins.remove(w.cwd);
      } else {
        pins.insert(0, w.cwd);
      }
      _rerank();
      c.error('置顶失败: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final cur = c.openCwd ?? (c.temp ? ChatController.tempCwd : c.settings.cwd);
    final pinnedRows = ordered.where((w) => pins.contains(w.cwd)).toList();
    final restRows = ordered.where((w) => !pins.contains(w.cwd)).toList();
    final children = <Widget>[
      if (pinnedRows.isNotEmpty) _sectionLabel(context, '置顶'),
      for (final w in pinnedRows) _wsTile(context, cs, w, cur),
      if (restRows.isNotEmpty) _sectionLabel(context, '最近'),
      for (final w in restRows) _wsTile(context, cs, w, cur),
    ];
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.72,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 8, 2),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      ordered.isEmpty ? '工作区' : '工作区 (${ordered.length})',
                      style: TextStyle(
                        fontSize: 15,
                        height: 1.3,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => _pickDir(context),
                    child: const Text('选择目录'),
                  ),
                ],
              ),
            ),
            if (ordered.isEmpty)
              Expanded(child: _empty(context, cs))
            else
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  children: children,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _empty(BuildContext context, ColorScheme cs) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '还没有工作区',
            style: TextStyle(
              fontSize: T.fsBody,
              height: 1.4,
              fontWeight: FontWeight.w600,
              color: cs.onSurface,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '选一个目录开始',
            style: TextStyle(
              fontSize: T.fsLabel,
              height: 1.3,
              color: cs.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: () => _pickDir(context),
            icon: const Icon(Icons.folder_open_outlined, size: 18),
            label: const Text('选择目录'),
          ),
        ],
      ),
    );
  }

  Widget _sectionLabel(BuildContext context, String text) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
      child: Text(
        text,
        style: TextStyle(
          fontSize: T.fsLabel,
          height: 1.3,
          fontWeight: FontWeight.w600,
          color: cs.onSurfaceVariant,
        ),
      ),
    );
  }

  /// 副文本:父路径(home 缩 ~)+ 会话数/最近时间
  String _sub(WorkspaceInfo w) {
    var p = w.parent;
    if (home.isNotEmpty) {
      if (p == home) {
        p = '~';
      } else if (p.startsWith('$home/')) {
        p = '~${p.substring(home.length)}';
      }
    }
    if (w.sessionCount == 0) return '$p/ · 还没有会话';
    final rel = w.modified > 0
        ? '${relTime(DateTime.fromMillisecondsSinceEpoch(w.modified).toIso8601String())} · '
        : '';
    return '$p/ · $rel${w.sessionCount} 个会话';
  }

  Widget _wsTile(
    BuildContext context,
    ColorScheme cs,
    WorkspaceInfo w,
    String cur,
  ) {
    final isCur = w.cwd == cur;
    final isPinned = pins.contains(w.cwd);
    final r = BorderRadius.circular(T.rBubble);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        // 当前行用主色淡底标记,不靠描边
        color: isCur
            ? cs.primary.withValues(alpha: 0.10)
            : context.palette.fillSubtle,
        borderRadius: r,
        child: ListTile(
          shape: RoundedRectangleBorder(borderRadius: r),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 4,
          ),
          leading: CircleAvatar(
            radius: 17,
            backgroundColor: context.palette.stroke,
            child: Icon(
              isPinned ? Icons.push_pin_rounded : Icons.folder_outlined,
              size: 17,
              color: isCur || isPinned ? cs.primary : cs.onSurfaceVariant,
            ),
          ),
          title: Text(
            w.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 14,
              height: 1.3,
              color: cs.onSurface,
              fontWeight: isCur ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
          subtitle: Text.rich(
            TextSpan(
              children: [
                if (w.running > 0) ...[
                  WidgetSpan(
                    alignment: PlaceholderAlignment.middle,
                    child: Icon(Icons.play_circle, size: 12, color: cs.primary),
                  ),
                  TextSpan(text: ' 运行中 · ', style: TextStyle(color: cs.primary)),
                ],
                TextSpan(text: _sub(w)),
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: T.fsMicro,
              height: 1.25,
              color: cs.onSurfaceVariant,
            ),
          ),
          // 图钉所有行都可点(否则已置顶的当前工作区无法取消置顶);当前行额外加胶囊
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isCur) ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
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
                      height: 1.3,
                      fontWeight: FontWeight.w600,
                      color: cs.primary,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
              ],
              IconButton(
                icon: Icon(
                  isPinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
                  size: 18,
                  color: isPinned ? cs.primary : cs.onSurfaceVariant,
                ),
                tooltip: isPinned ? '取消置顶' : '置顶',
                onPressed: () => _togglePin(w),
              ),
            ],
          ),
          onTap: () {
            Navigator.pop(context);
            c.switchWorkspace(w.cwd);
          },
        ),
      ),
    );
  }
}
