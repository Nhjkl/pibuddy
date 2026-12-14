import 'package:flutter/material.dart';

import '../chat_controller.dart';
import '../notices.dart';
import '../tokens.dart';
import '../util.dart';

/// 铃铛图标 + 未读数字角标(数字变化时轻微回弹一下;系统减少动画时静止)。
/// [urgent] 为真表示存在后台待答决策卡,角标与铃铛走琥珀警示色
class NoticeBell extends StatelessWidget {
  final int count;
  final bool urgent;
  const NoticeBell({super.key, required this.count, this.urgent = false});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final reduce = reduceMotion(context);
    final label = count > 99 ? '99+' : '$count';
    final badgeBg = urgent ? p.warn : cs.error;
    final badgeFg = urgent
        ? (cs.brightness == Brightness.dark ? cs.surface : Colors.white)
        : cs.onError;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Icon(
          urgent
              ? Icons.notifications_active_outlined
              : Icons.notifications_outlined,
          color: urgent ? p.warn : null,
        ),
        Positioned(
          top: -5,
          right: -7,
          child: TweenAnimationBuilder<double>(
            key: ValueKey('$count|$urgent'), // 计数或紧急态变化即重放一次弹跳
            tween: Tween(begin: reduce ? 1 : 0.4, end: 1),
            duration: reduce ? Duration.zero : T.durBase,
            curve: T.curveSpring,
            builder: (_, s, child) => Transform.scale(
              scale: s,
              alignment: Alignment.center,
              child: child,
            ),
            child: Container(
              constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
              padding: const EdgeInsets.symmetric(horizontal: 3),
              decoration: BoxDecoration(
                color: badgeBg,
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
                  color: badgeFg,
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
  bool _closing = false; // 已发起退场:之后 controller 的通知不再触发第二次 pop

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
    if (!mounted || _closing) return;
    setState(() {});
    if (c.notices.isEmpty && c.bgAsks.isEmpty) _close(); // 读空且无待答时自动收起
  }

  /// 收起面板,整个生命周期只发一次。退场动画期间本 State 仍 mounted、监听仍在:
  /// 点条目进会话时 useSession → enterSession 会就地清掉该会话的未读,若它是最后一条,
  /// 托盘空了会再触发「自动收起」——此时栈顶已是主页,被弹掉 = 黑屏(请求快于动画时必现)
  void _close() {
    _closing = true;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final asks = c.bgAsks.entries.toList();
    final list = c.notices;
    final empty = asks.isEmpty && list.isEmpty;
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
              child: empty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: T.sp6,
                        horizontal: T.sp5,
                      ),
                      child: Text(
                        '没有未读',
                        style: TextStyle(color: p.microInk, fontSize: T.fsBody),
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
                      itemCount: asks.length + list.length,
                      itemBuilder: (_, i) => i < asks.length
                          ? _askTile(
                              context,
                              asks[i].key,
                              asks[i].value,
                              cs: cs,
                              p: p,
                            )
                          : _tile(
                              context,
                              list[i - asks.length],
                              cs: cs,
                              p: p,
                            ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  /// 后台待答决策卡条目:置顶展示、琥珀标,不可左滑消掉(需进会话应答或等自动收敛)
  Widget _askTile(
    BuildContext context,
    String sid,
    String title, {
    required ColorScheme cs,
    required Palette p,
  }) {
    final meta = c.bgAskMeta[sid] ?? const <String, String>{};
    final cwd = meta['cwd'] ?? '';
    final path = meta['path'];
    final dir = cwd.split('/').where((s) => s.isNotEmpty).lastOrNull;
    final sub = [
      if (dir != null) dir else if (cwd.isNotEmpty) cwd,
      '等待你的选择',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: T.sp2),
      child: Material(
        color: p.warn.withValues(alpha: 0.12),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(T.rBubble),
          side: BorderSide(color: p.warn.withValues(alpha: 0.30)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            _close();
            widget.onOpen(
              NoticeEntry(
                sid: sid,
                cwd: cwd,
                path: path != null && path.isNotEmpty ? path : null,
                name: title.isEmpty ? '后台会话' : title,
                ts: 0,
              ),
            );
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: T.sp3,
              vertical: T.sp3,
            ),
            child: Row(
              children: [
                Icon(Icons.help_outline_rounded, color: p.warn, size: 24),
                const SizedBox(width: T.sp3),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title.isEmpty ? '等待你的选择' : title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: T.fsBody,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        sub,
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
                Container(
                  margin: const EdgeInsets.only(left: T.sp2),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: p.warn.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(T.rChip),
                  ),
                  child: Text(
                    '待答',
                    style: TextStyle(
                      fontSize: T.fsMicro,
                      fontWeight: FontWeight.w600,
                      color: p.warn,
                    ),
                  ),
                ),
              ],
            ),
          ),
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
        onDismissed: (_) =>
            c.markNoticeRead(e.sid, e.ts), // 左滑=单条已读(推 seen,扫描不重报)
        child: Material(
          color: p.fillSubtle,
          borderRadius: BorderRadius.circular(T.rBubble),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () {
              _close();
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
