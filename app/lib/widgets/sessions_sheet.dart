import 'package:flutter/material.dart';

import '../chat_controller.dart';
import '../error_log.dart';
import '../models.dart';
import '../tokens.dart';
import '../util.dart';

// ---------------- 历史会话抽屉 ----------------

Future<void> showSessionsSheet(BuildContext context, ChatController c) async {
  if (c.api == null) return;
  if (!LayerGuard.begin('sessions')) return; // 连点防重:已有历史悬浮层(或加载中)时忽略
  try {
    SessionInfo mk(Map r, {bool temp = false}) => SessionInfo(
      (r['id'] ?? '') as String,
      (r['name'] ?? '') as String,
      (r['path'] ?? '') as String,
      (r['modified'] ?? '') as String,
      ((r['messageCount'] ?? 0) as num).toInt(),
      running: r['running'] == true,
      cwd: (r['cwd'] ?? c.settings.cwd) as String,
      isTemp: temp,
    );
    // 两个列表互相独立,并行拉:弹层打开等待时间减半
    final rs = await Future.wait<Map<String, dynamic>>([
      c.api!.get('/api/sessions', {'cwd': c.settings.cwd}),
      // 临时会话 cwd=/tmp,文件在 SDK 的 --tmp-- 目录;分 tab 展示,不做自动清理
      c.api!
          .get('/api/sessions', {'cwd': '/tmp'})
          .catchError((_) => <String, dynamic>{}),
    ]);
    final fResp = rs[0];
    final tResp = rs[1];
    var formal = ((fResp['sessions'] as List?) ?? const [])
        .map((s) => mk(s as Map<String, dynamic>))
        .toList();
    var temp = ((tResp['sessions'] as List?) ?? const [])
        .map((s) => mk(s as Map<String, dynamic>, temp: true))
        .toList();
    final all = [...formal, ...temp];
    var tab = 0; // 0=正式 1=临时
    var selecting = false;
    final picked = <String>{};
    if (!context.mounted) return;
    await showModalBottomSheet(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerLow,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(T.rSheet)),
      ),
      isScrollControlled: true,
      builder: (_) => StatefulBuilder(
        builder: (context, setSheet) {
          final cs = Theme.of(context).colorScheme;
          final sheetH =
              MediaQuery.of(context).size.height * 0.72; // 固定高度,不随会话数伸缩
          Future<void> doDelete() async {
            final targets = all.where((s) => picked.contains(s.id)).toList();
            final anyRunning = targets.any((s) => s.running);
            final ok = await showDialog<bool>(
              context: context,
              builder: (dctx) => AlertDialog(
                title: const Text('删除会话', style: TextStyle(fontSize: 16)),
                content: Text(
                  '删除选中的 ${targets.length} 个会话？聊天记录文件将被删除，不可恢复。'
                  '${anyRunning ? '\n\n注意：其中有正在运行的会话，任务将被中止。' : ''}',
                  style: const TextStyle(fontSize: 13),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dctx, false),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: cs.errorContainer,
                      foregroundColor: cs.onErrorContainer,
                    ),
                    onPressed: () => Navigator.pop(dctx, true),
                    child: const Text('删除'),
                  ),
                ],
              ),
            );
            if (ok != true) return;
            for (final s in targets) {
              try {
                await c.api!.delete(
                  '/api/sessions/${s.id}?file=1&cwd=${Uri.encodeComponent(s.cwd.isEmpty ? c.settings.cwd : s.cwd)}',
                );
                ErrorLog.add('已删除会话: ${s.name}');
              } catch (e) {
                // 删除失败不进气泡(transcript 属于会话),提示条即可
                ErrorLog.add('删除「${s.name}」失败: $e');
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('删除「${s.name}」失败'),
                      duration: const Duration(seconds: 3),
                    ),
                  );
                }
              }
            }
            if (!context.mounted) return;
            final deletedCur = targets.any((s) => s.id == c.sessionId);
            setSheet(() {
              for (final t in targets) {
                all.remove(t);
                formal.remove(t);
                temp.remove(t);
              }
              picked.clear();
              selecting = false;
            });
            if (deletedCur) {
              c.clearAfterDelete();
              Navigator.pop(context);
            }
          }

          return SizedBox(
            height: sheetH,
            child: SafeArea(
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 8, 2),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '历史会话 (${all.length})',
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 15,
                            ),
                          ),
                        ),
                        if (selecting)
                          TextButton(
                            onPressed: () => setSheet(() {
                              final cur = tab == 0 ? formal : temp;
                              if (cur.every((s) => picked.contains(s.id))) {
                                picked.removeAll(cur.map((s) => s.id));
                              } else {
                                picked.addAll(cur.map((s) => s.id));
                              }
                            }),
                            child: Text(
                              (tab == 0 ? formal : temp).every(
                                    (s) => picked.contains(s.id),
                                  )
                                  ? '取消全选'
                                  : '全选',
                              style: const TextStyle(fontSize: 13),
                            ),
                          ),
                        TextButton(
                          onPressed: () => setSheet(() {
                            selecting = !selecting;
                            picked.clear();
                          }),
                          child: Text(
                            selecting ? '取消' : '选择',
                            style: const TextStyle(fontSize: 13),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
                    child: Row(
                      children: [
                        _tabPill(
                          cs,
                          '正式 (${formal.length})',
                          tab == 0,
                          () => setSheet(() => tab = 0),
                        ),
                        const SizedBox(width: 8),
                        _tabPill(
                          cs,
                          '临时 (${temp.length})',
                          tab == 1,
                          () => setSheet(() => tab = 1),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: ListView.builder(
                      padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
                      itemCount: (tab == 0 ? formal : temp).isEmpty
                          ? 1
                          : (tab == 0 ? formal : temp).length,
                      itemBuilder: (context, i) {
                        final curTab = tab == 0 ? formal : temp;
                        if (curTab.isEmpty) {
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 28),
                            child: Center(
                              child: Text(
                                tab == 0 ? '暂无会话' : '还没有临时会话',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                          );
                        }
                        final s = curTab[i];
                        final cur = s.id == c.sessionId;
                        return Container(
                              margin: const EdgeInsets.only(bottom: 8),
                              decoration: BoxDecoration(
                                color: cs.surfaceContainerLow,
                                borderRadius: BorderRadius.circular(T.rBubble),
                                border: Border.all(
                                  color: cur ? cs.primary : cs.outlineVariant,
                                  width: cur ? 1.2 : 0.5,
                                ),
                              ),
                              child: ListTile(
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(
                                    T.rBubble,
                                  ),
                                ),
                                leading: selecting
                                    ? SizedBox(
                                        width: 24,
                                        height: 24,
                                        child: Checkbox(
                                          value: picked.contains(s.id),
                                          onChanged: (_) => setSheet(
                                            () => picked.contains(s.id)
                                                ? picked.remove(s.id)
                                                : picked.add(s.id),
                                          ),
                                        ),
                                      )
                                    : CircleAvatar(
                                        radius: 17,
                                        backgroundColor:
                                            cs.surfaceContainerHigh,
                                        child: Icon(
                                          cur
                                              ? Icons.chat_bubble
                                              : Icons.chat_bubble_outline,
                                          size: 17,
                                          color: cs.tertiary,
                                        ),
                                      ),
                                title: Text(
                                  s.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: cur
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                  ),
                                ),
                                subtitle: Text.rich(
                                  TextSpan(
                                    children: [
                                      if (s.running) ...[
                                        WidgetSpan(
                                          alignment:
                                              PlaceholderAlignment.middle,
                                          child: Icon(
                                            Icons.play_circle,
                                            size: 12,
                                            color: cs.primary,
                                          ),
                                        ),
                                        TextSpan(
                                          text: ' 运行中 · ',
                                          style: TextStyle(color: cs.primary),
                                        ),
                                      ],
                                      TextSpan(
                                        text:
                                            '${relTime(s.modified)} · ${s.messageCount}条',
                                      ),
                                    ],
                                  ),
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                                trailing: selecting
                                    ? null
                                    : Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          if (cur)
                                            Text(
                                              '当前',
                                              style: TextStyle(
                                                fontSize: 11,
                                                color: cs.primary,
                                              ),
                                            ),
                                          IconButton(
                                            icon: Icon(
                                              Icons.delete_outline,
                                              size: 18,
                                              color: cs.onSurfaceVariant,
                                            ),
                                            tooltip: '删除',
                                            onPressed: () async {
                                              final ok = await showDialog<bool>(
                                                context: context,
                                                builder: (dctx) => AlertDialog(
                                                  title: const Text(
                                                    '删除会话',
                                                    style: TextStyle(
                                                      fontSize: 16,
                                                    ),
                                                  ),
                                                  content: Text(
                                                    '删除「${s.name}」？聊天记录文件将被删除，不可恢复。',
                                                    style: const TextStyle(
                                                      fontSize: 13,
                                                    ),
                                                  ),
                                                  actions: [
                                                    TextButton(
                                                      onPressed: () =>
                                                          Navigator.pop(
                                                            dctx,
                                                            false,
                                                          ),
                                                      child: const Text('取消'),
                                                    ),
                                                    FilledButton(
                                                      style:
                                                          FilledButton.styleFrom(
                                                            backgroundColor: cs
                                                                .errorContainer,
                                                            foregroundColor: cs
                                                                .onErrorContainer,
                                                          ),
                                                      onPressed: () =>
                                                          Navigator.pop(
                                                            dctx,
                                                            true,
                                                          ),
                                                      child: const Text('删除'),
                                                    ),
                                                  ],
                                                ),
                                              );
                                              if (ok != true) return;
                                              try {
                                                await c.api!.delete(
                                                  '/api/sessions/${s.id}?file=1&cwd=${Uri.encodeComponent(s.cwd.isEmpty ? c.settings.cwd : s.cwd)}',
                                                );
                                                ErrorLog.add(
                                                  '已删除会话: ${s.name}',
                                                );
                                                if (!context.mounted) return;
                                                setSheet(() {
                                                  all.remove(s);
                                                  formal.remove(s);
                                                  temp.remove(s);
                                                });
                                                if (cur) {
                                                  c.clearAfterDelete();
                                                  Navigator.pop(context);
                                                }
                                              } catch (e) {
                                                ErrorLog.add(
                                                  '删除会话失败: $e',
                                                );
                                                if (context.mounted) {
                                                  ScaffoldMessenger.of(
                                                    context,
                                                  ).showSnackBar(
                                                    SnackBar(
                                                      content: Text(
                                                        '删除「${s.name}」失败',
                                                      ),
                                                      duration: const Duration(
                                                        seconds: 3,
                                                      ),
                                                    ),
                                                  );
                                                }
                                              }
                                            },
                                          ),
                                        ],
                                      ),
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 2,
                                ),
                                onTap: () async {
                                  if (selecting)
                                    return setSheet(
                                      () => picked.contains(s.id)
                                          ? picked.remove(s.id)
                                          : picked.add(s.id),
                                    );
                                  Navigator.pop(context);
                                  try {
                                    final r = await c.api!.post(
                                      '/api/sessions',
                                      {
                                        'cwd': s.cwd.isEmpty
                                            ? c.settings.cwd
                                            : s.cwd,
                                        'path': s.path,
                                      },
                                    );
                                    await c.useSession(
                                      r['id'] as String,
                                      s.name,
                                      temp: s.isTemp,
                                      running: r['running'] == true,
                                    );
                                  } catch (e) {
                                    c.error('$e');
                                  }
                                },
                              ),
                            );
                          },
                        ),
                      ),
                  if (selecting)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                      child: SizedBox(
                        width: double.infinity,
                        child: FilledButton(
                          onPressed: picked.isEmpty ? null : doDelete,
                          child: Text('删除 (${picked.length})'),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  } catch (e) {
    c.error('获取会话列表失败: $e');
  } finally {
    LayerGuard.end('sessions');
  }
}

// 历史 tab 胶囊(正式/临时切换)
Widget _tabPill(ColorScheme cs, String label, bool sel, VoidCallback onTap) =>
    Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 7),
          decoration: BoxDecoration(
            color: sel ? cs.primary.withValues(alpha: .15) : Colors.transparent,
            borderRadius: BorderRadius.circular(T.rChip),
            border: Border.all(color: sel ? cs.primary : cs.outlineVariant),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              color: sel ? cs.primary : cs.onSurfaceVariant,
              fontWeight: sel ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
        ),
      ),
    );
