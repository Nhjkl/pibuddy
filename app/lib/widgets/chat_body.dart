part of 'chat_screen.dart';

// ---------------- 转录区与回底悬浮件 ----------------

/// 转录区:包一层滚动通知监听,只认带 dragDetails 的真实手指事件——
/// 一拖动就通知聊天页夺回滚动权(放弃贴底、停掉追逐),程序化滚动不触发。
class _TranscriptArea extends StatelessWidget {
  final ChatController c;
  final ScrollController scroll;
  final bool stick;
  final bool userDragging;
  final VoidCallback onDragStart;
  final VoidCallback onDragEnd;
  const _TranscriptArea({
    required this.c,
    required this.scroll,
    required this.stick,
    required this.userDragging,
    required this.onDragStart,
    required this.onDragEnd,
  });

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        final drag = switch (n) {
          ScrollStartNotification(:final dragDetails) => dragDetails,
          ScrollUpdateNotification(:final dragDetails) => dragDetails,
          _ => null,
        };
        if (drag != null) {
          onDragStart();
        } else if (n is ScrollEndNotification) {
          onDragEnd();
        }
        return false;
      },
      child: TranscriptView(
        c,
        scroll: scroll,
        stick: stick,
        userDragging: userDragging,
      ),
    );
  }
}

/// 回到最新消息的悬浮按钮:不贴底且有消息时出现。
/// 44×44 热区(FAB.small 只有 40);点击走逐帧追逐而非 animateTo,原因见 _ChatScreenState._startChase。
class _ToBottomFab extends StatelessWidget {
  final VoidCallback onTap;
  const _ToBottomFab({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Positioned(
      right: 12,
      bottom: 12,
      child: Semantics(
        label: '回到最新消息',
        button: true,
        child: Material(
          color: cs.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(22),
          elevation: 3,
          shadowColor: Colors.black.withValues(alpha: 0.4),
          child: InkWell(
            borderRadius: BorderRadius.circular(22),
            onTap: onTap,
            child: const SizedBox(
              width: 44,
              height: 44,
              child: Icon(Icons.arrow_downward_rounded, size: 20),
            ),
          ),
        ),
      ),
    );
  }
}
