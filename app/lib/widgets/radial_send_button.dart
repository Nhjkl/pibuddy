import 'package:flutter/material.dart';

import '../chat_controller.dart';
import '../tokens.dart';
import '../util.dart';

/// 忙时发送键:点击沿左上弧线展开插话/排队/终止,点空白或中心关闭。
/// 空闲时是主操作键:按下有 0.94 的"咔嗒"缩放,输入为空时整体变淡。
class RadialSendButton extends StatefulWidget {
  final ChatController c;
  const RadialSendButton(this.c, {super.key});

  @override
  State<RadialSendButton> createState() => _RadialSendButtonState();
}

class _RadialSendButtonState extends State<RadialSendButton> {
  OverlayEntry? _entry;
  bool _pressed = false;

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
    final hasText =
        widget.c.input.text.trim().isNotEmpty ||
        widget.c.selectedSkill != null; // skill 本身就是内容,空参数也可发
    _entry = OverlayEntry(
      builder: (_) => Material(
        color: Colors.transparent,
        child: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: _close,
                // 轻微压暗底层,让三个动作成为唯一焦点
                child: const ColoredBox(color: Color(0x3D000000)),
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
                      Haptics.send();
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
                      Haptics.send();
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
                Haptics.alert();
                widget.c.stop();
              },
            ),
            Positioned(
              left: center.dx - 22,
              top: center.dy - 22,
              child: _mainButton(context, Icons.close, '关闭发送选项', _close),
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
    final cs = Theme.of(context).colorScheme;
    final disabled = onTap == null;
    return Positioned(
      left: center.dx + offset.dx - 20,
      top: center.dy + offset.dy - 20,
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        // 无障碍:减少动画时动作直接落位
        duration: reduceMotion(context) ? Duration.zero : T.durBase,
        curve: T.curveSpring,
        builder: (_, v, child) => Transform.translate(
          offset: -offset * (1 - v),
          child: Transform.scale(
            scale: 0.6 + 0.4 * v,
            child: Opacity(opacity: v.clamp(0.0, 1.0), child: child),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Opacity(
              opacity: disabled ? 0.35 : 1,
              // 44×44 热区(FAB.small 只有 40),视觉仍是小圆钮
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: SizedBox(
                    width: 40,
                    height: 40,
                    child: FloatingActionButton.small(
                      heroTag: null,
                      tooltip: label,
                      backgroundColor: cs.surfaceContainerHighest,
                      foregroundColor: color,
                      elevation: 4,
                      onPressed: onTap,
                      child: Icon(icon, size: 20),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: T.fsMicro,
                height: 1.2,
                fontWeight: FontWeight.w600,
                color: cs.onSurface.withValues(alpha: disabled ? 0.5 : 0.9),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _mainButton(
    BuildContext context,
    IconData icon,
    String tooltip,
    VoidCallback onPressed,
  ) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: onPressed,
        child: AnimatedScale(
          scale: _pressed ? 0.94 : 1,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              gradient: T.bubbleGradient,
              shape: BoxShape.circle,
              boxShadow: context.palette.shadowBrand,
            ),
            child: Icon(icon, color: T.textOnGradient, size: 22),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: widget.c.input,
      builder: (_, v, _) {
        // 忙时始终可点(展开选项);空闲时输入为空且无 skill/图片则变淡
        final ready =
            widget.c.busy ||
            v.text.trim().isNotEmpty ||
            widget.c.pendingImages.isNotEmpty ||
            widget.c.selectedSkill != null;
        return Opacity(
          opacity: ready ? 1 : 0.55,
          child: Semantics(
            label: widget.c.busy ? '发送选项' : '发送',
            button: true,
            child: _mainButton(
              context,
              widget.c.busy
                  ? Icons.unfold_more_rounded
                  : Icons.arrow_upward_rounded,
              widget.c.busy ? '发送选项' : '发送',
              () {
                if (widget.c.busy) {
                  _open();
                } else {
                  Haptics.send();
                  widget.c.send();
                }
              },
            ),
          ),
        );
      },
    );
  }
}
