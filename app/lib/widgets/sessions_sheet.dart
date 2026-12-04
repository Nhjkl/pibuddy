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
    // 各列表互相独立,并行拉:弹层打开等待时间更短
    final rs = await Future.wait<Map<String, dynamic>>([
      c.api!.get('/api/sessions', {'cwd': c.settings.cwd}),
      // 临时会话 cwd=ChatController.tempCwd;旧版临时会话 cwd=/tmp(文件在 SDK 的 --tmp-- 目录),
      // 一并并入临时 tab。分 tab 展示,不做自动清理
      c.api!
          .get('/api/sessions', {'cwd': ChatController.tempCwd})
          .catchError((_) => <String, dynamic>{}),
      c.api!
          .get('/api/sessions', {'cwd': '/tmp'})
          .catchError((_) => <String, dynamic>{}),
    ]);
    var formal = ((rs[0]['sessions'] as List?) ?? const [])
        .map((s) => mk(s as Map<String, dynamic>))
        .toList();
    var temp = [
      ...(rs[1]['sessions'] as List? ?? const []),
      ...(rs[2]['sessions'] as List? ?? const []),
    ].map((s) => mk(s as Map<String, dynamic>, temp: true)).toList();
    // modified 是 ISO 串,字典序即时间序
    temp.sort((a, b) => b.modified.compareTo(a.modified));
    final all = [...formal, ...temp];
    var tab = 0; // 0=正式 1=临时
    var selecting = false;
    final picked = <String>{};
    if (!context.mounted) return;
    await showModalBottomSheet(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => StatefulBuilder(
        builder: (context, setSheet) {
          final cs = Theme.of(context).colorScheme;
          final sheetH =
              MediaQuery.of(context).size.height * 0.72; // 固定高度,不随会话数伸缩
          // 删除确认弹窗(单个/批量共用),危险操作用 error 实色
          Future<bool> confirmDelete(String body) async =>
              await showDialog<bool>(
                context: context,
                builder: (dctx) => AlertDialog(
                  title: const Text('删除会话'),
                  content: Text(body),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(dctx, false),
                      child: const Text('取消'),
                    ),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: cs.error,
                        foregroundColor: Colors.white,
                      ),
                      onPressed: () => Navigator.pop(dctx, true),
                      child: const Text('删除'),
                    ),
                  ],
                ),
              ) ==
              true;
          Future<void> doDelete() async {
            final targets = all.where((s) => picked.contains(s.id)).toList();
            final anyRunning = targets.any((s) => s.running);
            final ok = await confirmDelete(
              '删除选中的 ${targets.length} 个会话？聊天记录文件将被删除，不可恢复。'
              '${anyRunning ? '\n\n注意：其中有正在运行的会话，任务将被中止。' : ''}',
            );
            if (!ok) return;
            // 只把真正删成功的从列表移除：部分失败时保留条目，用户可重试，不能凭空消失
            final okDeleted = <SessionInfo>[];
            final failed = <String>[];
            for (final s in targets) {
              try {
                await c.api!.delete(
                  '/api/sessions/${s.id}?file=1&cwd=${Uri.encodeComponent(s.cwd.isEmpty ? c.settings.cwd : s.cwd)}',
                );
                okDeleted.add(s);
                ErrorLog.add('已删除会话: ${s.name}');
              } catch (e) {
                // 删除失败不进气泡(transcript 属于会话),汇总提示
                failed.add(s.name);
                ErrorLog.add('删除「${s.name}」失败: $e');
              }
            }
            if (!context.mounted) return;
            if (failed.isNotEmpty) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text('${failed.length} 个会话删除失败：${failed.join('、')}'),
                  duration: const Duration(seconds: 3),
                ),
              );
            }
            if (okDeleted.isEmpty) return;
            final deletedCur = okDeleted.any((s) => s.id == c.sessionId);
            setSheet(() {
              for (final t in okDeleted) {
                all.remove(t);
                formal.remove(t);
                temp.remove(t);
              }
              picked.removeAll(okDeleted.map((s) => s.id));
              if (picked.isEmpty) selecting = false; // 还有未删成的选中项时保持多选态,方便重试
            });
            if (deletedCur) {
              c.clearAfterDelete();
              Navigator.pop(context);
            }
          }

          final muted = TextStyle(
            fontSize: T.fsMicro,
            height: 1.3,
            color: cs.onSurfaceVariant,
          );
          return SizedBox(
            height: sheetH,
            child: SafeArea(
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 6, 8, 2),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '历史会话 (${all.length})',
                            style: TextStyle(
                              fontSize: 15,
                              height: 1.3,
                              fontWeight: FontWeight.w700,
                              color: cs.onSurface,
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
                            ),
                          ),
                        TextButton(
                          onPressed: () => setSheet(() {
                            selecting = !selecting;
                            picked.clear();
                          }),
                          child: Text(selecting ? '取消' : '选择'),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 6, 20, 10),
                    child: Row(
                      children: [
                        _tabPill(
                          context,
                          '正式 (${formal.length})',
                          tab == 0,
                          () => setSheet(() => tab = 0),
                        ),
                        const SizedBox(width: 8),
                        _tabPill(
                          context,
                          '临时 (${temp.length})',
                          tab == 1,
                          () => setSheet(() => tab = 1),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: ListView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      itemCount: (tab == 0 ? formal : temp).isEmpty
                          ? 1
                          : (tab == 0 ? formal : temp).length,
                      itemBuilder: (context, i) {
                        final curTab = tab == 0 ? formal : temp;
                        if (curTab.isEmpty) {
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 40),
                            child: Center(
                              child: Text(
                                tab == 0 ? '暂无会话' : '还没有临时会话',
                                style: TextStyle(
                                  fontSize: T.fsBody,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                          );
                        }
                        final s = curTab[i];
                        final cur = s.id == c.sessionId;
                        final r = BorderRadius.circular(T.rBubble);
                        // 单个删除:图标按钮与左滑 Dismissible 共用同一套确认+删除流程
                        Future<bool> deleteOne() async {
                          final ok = await confirmDelete(
                            '删除「${s.name}」？聊天记录文件将被删除，不可恢复。',
                          );
                          if (!ok) return false;
                          try {
                            await c.api!.delete(
                              '/api/sessions/${s.id}?file=1&cwd=${Uri.encodeComponent(s.cwd.isEmpty ? c.settings.cwd : s.cwd)}',
                            );
                            ErrorLog.add('已删除会话: ${s.name}');
                            if (!context.mounted) return true;
                            setSheet(() {
                              all.remove(s);
                              formal.remove(s);
                              temp.remove(s);
                            });
                            if (cur) {
                              c.clearAfterDelete();
                              Navigator.pop(context);
                            }
                            return true;
                          } catch (e) {
                            ErrorLog.add('删除会话失败: $e');
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text('删除「${s.name}」失败'),
                                  duration: const Duration(seconds: 3),
                                ),
                              );
                            }
                            return false;
                          }
                        }

                        // 卡片本体(Material + ListTile)
                        final card = Material(
                          // 当前会话用主色淡底标记,不靠描边
                          color: cur
                              ? cs.primary.withValues(alpha: 0.10)
                              : context.palette.fillSubtle,
                          borderRadius: r,
                          child: ListTile(
                            shape: RoundedRectangleBorder(borderRadius: r),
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
                                    backgroundColor: context.palette.stroke,
                                    child: Icon(
                                      cur
                                          ? Icons.chat_bubble
                                          : Icons.chat_bubble_outline_rounded,
                                      size: 17,
                                      color: cur
                                          ? cs.primary
                                          : cs.onSurfaceVariant,
                                    ),
                                  ),
                            title: Text(
                              s.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14,
                                height: 1.3,
                                color: cs.onSurface,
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
                                      alignment: PlaceholderAlignment.middle,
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
                              style: muted,
                            ),
                            trailing: selecting
                                ? null
                                : Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (cur)
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: cs.primary.withValues(
                                              alpha: 0.14,
                                            ),
                                            borderRadius: BorderRadius.circular(
                                              T.rInner,
                                            ),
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
                                      IconButton(
                                        icon: Icon(
                                          Icons.delete_outline,
                                          size: 18,
                                          color: cs.onSurfaceVariant,
                                        ),
                                        tooltip: '删除',
                                        onPressed: deleteOne,
                                      ),
                                    ],
                                  ),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 4,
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
                                final r = await c.api!.post('/api/sessions', {
                                  'cwd': s.cwd.isEmpty ? c.settings.cwd : s.cwd,
                                  'path': s.path,
                                });
                                await c.useSession(
                                  r['id'] as String,
                                  s.name,
                                  temp: s.isTemp,
                                  running: r['running'] == true,
                                  cwd: s.cwd,
                                );
                              } catch (e) {
                                c.error('$e');
                              }
                            },
                          ),
                        );
                        // 左滑删除(批量选择模式下禁用);确认不通过则弹回原位
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: selecting
                              ? card
                              : Dismissible(
                                  key: ValueKey('session-${s.id}'),
                                  direction: DismissDirection.endToStart,
                                  confirmDismiss: (_) => deleteOne(),
                                  background: Container(
                                    alignment: Alignment.centerRight,
                                    padding: const EdgeInsets.only(right: 20),
                                    decoration: BoxDecoration(
                                      color: cs.error,
                                      borderRadius: r,
                                    ),
                                    child: const Icon(
                                      Icons.delete_outline,
                                      color: Colors.white,
                                      size: 22,
                                    ),
                                  ),
                                  child: card,
                                ),
                        );
                      },
                    ),
                  ),
                  if (selecting)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                      child: SizedBox(
                        width: double.infinity,
                        child: FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: cs.error,
                            foregroundColor: Colors.white,
                          ),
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

// 历史 tab 胶囊(正式/临时切换):选中 = 主色淡底 + 主色加粗,不描边
Widget _tabPill(
  BuildContext context,
  String label,
  bool sel,
  VoidCallback onTap,
) {
  final cs = Theme.of(context).colorScheme;
  final r = BorderRadius.circular(T.rChip);
  return Expanded(
    child: Material(
      color: Colors.transparent,
      borderRadius: r,
      child: InkWell(
        borderRadius: r,
        onTap: onTap,
        child: AnimatedContainer(
          duration: T.durFast,
          curve: T.curve,
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: sel
                ? cs.primary.withValues(alpha: 0.14)
                : context.palette.fillSubtle,
            borderRadius: r,
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: T.fsLabel,
              height: 1.3,
              color: sel ? cs.primary : cs.onSurfaceVariant,
              fontWeight: sel ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    ),
  );
}
