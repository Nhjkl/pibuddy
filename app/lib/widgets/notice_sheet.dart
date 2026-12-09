import 'package:flutter/material.dart';

import '../chat_controller.dart';
import '../notices.dart';
import '../tokens.dart';
import '../util.dart';

/// 铃铛图标 + 未读数字角标(数字变化时轻微回弹一下;系统减少动画时静止)
class NoticeBell extends StatelessWidget {
  final int count;
  const NoticeBell({super.key, required this.count});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final reduce = reduceMotion(context);
    final label = count > 99 ? '99+' : '$count';
    return Stack(
      clipBehavior: Clip.none,
      children: [
        const Icon(Icons.notifications_outlined),
        Positioned(
          top: -5,
          right: -7,
          child: TweenAnimationBuilder<double>(
            key: ValueKey(count), // 计数变化即重放一次弹跳
            tween: Tween(begin: reduce ? 1 : 0.4, end: 1),
            duration: reduce ? Duration.zero : T.durBase,
            curve: T.curveSpring,
            builder: (_, s, child) =>
                Transform.scale(scale: s, alignment: Alignment.center, child: child),
            child: Container(
              constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
              padding: const EdgeInsets.symmetric(horizontal: 3),
              decoration: BoxDecoration(
                color: cs.error,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: cs.surface, width: 1.5),
              ),
              alignment: Alignment.center,
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: T.fsMicroDecor,
                  height: 1.1,
                  fontWeight: FontWeight.w600,
                  color: cs.onError,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 通知面板:活绑定 controller.notices(只读展示,不清托盘)。
/// 消未读的途径:点条目进会话 / 左滑单条已读 / 「全部已读」;托盘空了自动收起
Future<void> showNoticeSheet(
  BuildContext context, {
  required ChatController controller,
  required ValueChanged<NoticeEntry> onOpen,
}) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => _NoticeSheet(controller: controller, onOpen: onOpen),
  );
}

class _NoticeSheet extends StatefulWidget {
  final ChatController controller;
  final ValueChanged<NoticeEntry> onOpen;
  const _NoticeSheet({required this.controller, required this.onOpen});

  @override
  State<_NoticeSheet> createState() => _NoticeSheetState();
}

class _NoticeSheetState extends State<_NoticeSheet> {
  ChatController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    c.addListener(_onChanged); // 活绑定:进会话消一条时面板实时收缩
  }

  @override
  void dispose() {
    c.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() {});
    if (c.notices.isEmpty) Navigator.of(context).pop(); // 读空了自动收起
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final list = c.notices;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.7,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(T.sp5, T.sp1, T.sp3, 0),
              child: Row(
                children: [
                  Text(
                    '通知',
                    style: TextStyle(
                      fontSize: T.fsRead + 1,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  if (list.isNotEmpty)
                    TextButton(
                      onPressed: c.markAllNoticesRead,
                      child: const Text('全部已读'),
                    ),
                ],
              ),
            ),
            Flexible(
              child: list.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: T.sp6,
                        horizontal: T.sp5,
                      ),
                      child: Text(
                        '没有未读',
                        style: TextStyle(
                          color: p.microInk,
                          fontSize: T.fsBody,
                        ),
                      ),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(
                        T.sp4,
                        T.sp2,
                        T.sp4,
                        T.sp4,
                      ),
                      itemCount: list.length,
                      itemBuilder: (_, i) =>
                          _tile(context, list[i], cs: cs, p: p),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tile(
    BuildContext context,
    NoticeEntry e, {
    required ColorScheme cs,
    required Palette p,
  }) {
    final dir = e.cwd.split('/').where((s) => s.isNotEmpty).lastOrNull;
    return Padding(
      padding: const EdgeInsets.only(bottom: T.sp2),
      child: Dismissible(
        key: ValueKey('notice-${e.sid}-${e.ts}'),
        direction: DismissDirection.endToStart,
        background: Container(
          alignment: Alignment.centerRight,
          padding: const EdgeInsets.only(right: T.sp4),
          decoration: BoxDecoration(
            color: cs.error,
            borderRadius: BorderRadius.circular(T.rBubble),
          ),
          child: Icon(Icons.delete_outline, color: cs.onError),
        ),
        onDismissed: (_) => c.markNoticeRead(e.sid, e.ts), // 左滑=单条已读(推 seen,扫描不重报)
        child: Material(
          color: p.fillSubtle,
          borderRadius: BorderRadius.circular(T.rBubble),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () {
              Navigator.of(context).pop();
              widget.onOpen(e);
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: T.sp3,
                vertical: T.sp3,
              ),
              child: Row(
                children: [
                  Icon(
                    e.aborted
                        ? Icons.cancel_outlined
                        : Icons.check_circle_outline,
                    color: e.aborted ? cs.error : p.success,
                    size: 24,
                  ),
                  const SizedBox(width: T.sp3),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '「${e.name}」${e.aborted ? '已中止' : '已完成'}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: T.fsBody,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${dir ?? e.cwd} · ${fmtTs(e.ts)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: T.fsMicro,
                            color: p.microInk,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (e.count > 1)
                    Container(
                      margin: const EdgeInsets.only(left: T.sp2),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: p.fillHover,
                        borderRadius: BorderRadius.circular(T.rChip),
                      ),
                      child: Text(
                        '×${e.count}',
                        style: TextStyle(
                          fontSize: T.fsMicro,
                          color: p.microInk,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
