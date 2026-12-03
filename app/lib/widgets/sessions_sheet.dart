import 'package:flutter/material.dart';

import '../chat_controller.dart';
import '../error_log.dart';
import '../models.dart';
import '../tokens.dart';
import '../util.dart';

// ---------------- 历史会话抽屉 ----------------

Future<void> showSessionsSheet(BuildContext context, ChatController c) async {
  if (c.api == null) return;
  try {
    final r = await c.api!.get('/api/sessions', {'cwd': c.settings.cwd});
    final list = (r['sessions'] as List)
        .map((s) => SessionInfo(
              s['id'] as String,
              s['name'] as String,
              s['path'] as String,
              s['modified'] as String,
              (s['messageCount'] ?? 0) as int,
            ))
        .toList();
    var sessions = list; // 可变副本：删除后就地移除
    if (!context.mounted) return;
    await showModalBottomSheet(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerLow,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(T.rSheet))),
      builder: (_) => StatefulBuilder(
        builder: (context, setSheet) => SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 16),
            children: [
              const Padding(
                padding: EdgeInsets.all(10),
                child: Text('历史会话', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
              ),
              ...sessions.map((s) {
                final cur = s.id == c.sessionId;
                final cs = Theme.of(context).colorScheme;
                return Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(T.rBubble),
                    border: Border.all(color: cur ? cs.primary : cs.outlineVariant, width: cur ? 1.2 : 0.5),
                  ),
                  child: ListTile(
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(T.rBubble)),
                    leading: CircleAvatar(
                      radius: 17,
                      backgroundColor: cs.surfaceContainerHigh,
                      child: Icon(cur ? Icons.chat_bubble : Icons.chat_bubble_outline, size: 17, color: cs.tertiary),
                    ),
                    title: Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, fontWeight: cur ? FontWeight.w600 : FontWeight.w500)),
                    subtitle: Text('${relTime(s.modified)} · ${s.messageCount}条', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (cur) Text('当前', style: TextStyle(fontSize: 11, color: cs.primary)),
                        IconButton(
                          icon: Icon(Icons.delete_outline, size: 18, color: cs.onSurfaceVariant),
                          tooltip: '删除',
                          onPressed: () async {
                            final ok = await showDialog<bool>(
                              context: context,
                              builder: (dctx) => AlertDialog(
                                title: const Text('删除会话', style: TextStyle(fontSize: 16)),
                                content: Text('删除「${s.name}」？聊天记录文件将被删除，不可恢复。', style: const TextStyle(fontSize: 13)),
                                actions: [
                                  TextButton(onPressed: () => Navigator.pop(dctx, false), child: const Text('取消')),
                                  FilledButton(
                                    style: FilledButton.styleFrom(backgroundColor: cs.errorContainer, foregroundColor: cs.onErrorContainer),
                                    onPressed: () => Navigator.pop(dctx, true),
                                    child: const Text('删除'),
                                  ),
                                ],
                              ),
                            );
                            if (ok != true) return;
                            try {
                              await c.api!.delete('/api/sessions/${s.id}?file=1&cwd=${Uri.encodeComponent(c.settings.cwd)}');
                              ErrorLog.add('已删除会话: ${s.name}');
                              setSheet(() => sessions.remove(s));
                              if (cur) {
                                c.clearAfterDelete();
                                if (context.mounted) Navigator.pop(context);
                              }
                            } catch (e) {
                              c.error('删除会话失败: $e');
                            }
                          },
                        ),
                      ],
                    ),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                    onTap: () async {
                      Navigator.pop(context);
                      try {
                        final r = await c.api!.post('/api/sessions', {'cwd': c.settings.cwd, 'path': s.path});
                        await c.useSession(r['id'] as String, s.name, temp: false); // 历史会话都是正式目录的
                      } catch (e) {
                        c.error('$e');
                      }
                    },
                  ),
                );
              }),
            ],
          ),
        ),
      ),
    );
  } catch (e) {
    c.error('获取会话列表失败: $e');
  }
}
