import 'package:flutter/material.dart';

import '../chat_controller.dart';
import '../tokens.dart';

/// 忙时发送键:点击沿左上弧线展开插话/排队/终止,点空白或中心关闭。
class RadialSendButton extends StatefulWidget {
  final ChatController c;
  const RadialSendButton(this.c, {super.key});

  @override
  State<RadialSendButton> createState() => _RadialSendButtonState();
}

class _RadialSendButtonState extends State<RadialSendButton> {
  OverlayEntry? _entry;

  void _close() {
    _entry?.remove();
    _entry = null;
  }

  @override
  void didUpdateWidget(covariant RadialSendButton old) {
    super.didUpdateWidget(old);
    if (!widget.c.busy && _entry != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _close());
    }
  }

  @override
  void dispose() {
    _close();
    super.dispose();
  }

  void _open() {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final center = box.localToGlobal(box.size.center(Offset.zero));
    final cs = Theme.of(context).colorScheme;
    final hasText = widget.c.input.text.trim().isNotEmpty;
    _entry = OverlayEntry(
      builder: (_) => Material(
        color: Colors.transparent,
        child: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: _close,
              ),
            ),
            _action(
              center,
              const Offset(-112, -8),
              Icons.schedule,
              '排队发送',
              cs.primary,
              hasText
                  ? () {
                      _close();
                      widget.c.send();
                    }
                  : null,
            ),
            _action(
              center,
              const Offset(-82, -82),
              Icons.bolt,
              '插话发送',
              cs.tertiary,
              hasText
                  ? () {
                      _close();
                      widget.c.send(steer: true);
                    }
                  : null,
            ),
            _action(
              center,
              const Offset(-8, -112),
              Icons.stop_circle_outlined,
              '终止任务',
              cs.error,
              () {
                _close();
                widget.c.stop();
              },
            ),
            Positioned(
              left: center.dx - 24,
              top: center.dy - 24,
              child: _mainButton(Icons.close, '关闭发送选项', _close),
            ),
          ],
        ),
      ),
    );
    Overlay.of(context).insert(_entry!);
  }

  Widget _action(
    Offset center,
    Offset offset,
    IconData icon,
    String label,
    Color color,
    VoidCallback? onTap,
  ) {
    return Positioned(
      left: center.dx + offset.dx - 20,
      top: center.dy + offset.dy - 20,
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutBack,
        builder: (_, v, child) => Transform.translate(
          offset: -offset * (1 - v),
          child: Transform.scale(
            scale: 0.6 + 0.4 * v,
            child: Opacity(opacity: v.clamp(0.0, 1.0), child: child),
          ),
        ),
        child: Opacity(
          opacity: onTap == null ? 0.35 : 1,
          child: FloatingActionButton.small(
            heroTag: null,
            tooltip: label,
            backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
            foregroundColor: color,
            onPressed: onTap,
            child: Icon(icon, size: 20),
          ),
        ),
      ),
    );
  }

  Widget _mainButton(IconData icon, String tooltip, VoidCallback onPressed) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        gradient: T.bubbleGradient,
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: cs.primary.withValues(alpha: 0.35),
            blurRadius: 10,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: IconButton(
        tooltip: tooltip,
        icon: Icon(icon, color: T.textOnGradient),
        onPressed: onPressed,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return _mainButton(
      widget.c.busy ? Icons.unfold_more : Icons.arrow_upward,
      widget.c.busy ? '发送选项' : '发送',
      () => widget.c.busy ? _open() : widget.c.send(),
    );
  }
}
