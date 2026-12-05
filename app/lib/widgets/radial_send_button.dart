import 'package:flutter/material.dart';

import '../chat_controller.dart';
import '../util.dart';
import 'radial_menu.dart';

/// 忙时发送键:点击沿左上弧线展开插话/排队/终止(radial_menu.dart),点空白或中心关闭。
/// 空闲时是主操作键:按下有 0.94 的"咔嗒"缩放,输入为空时整体变淡。
class RadialSendButton extends StatefulWidget {
  final ChatController c;
  const RadialSendButton(this.c, {super.key});

  @override
  State<RadialSendButton> createState() => _RadialSendButtonState();
}

class _RadialSendButtonState extends State<RadialSendButton> {
  RadialMenu? _menu;

  void _close() {
    _menu?.close();
    _menu = null;
  }

  @override
  void didUpdateWidget(covariant RadialSendButton old) {
    super.didUpdateWidget(old);
    if (!widget.c.busy && _menu != null) {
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
    final c = widget.c;
    final cs = Theme.of(context).colorScheme;
    final hasText =
        c.input.text.trim().isNotEmpty ||
        c.selectedSkill != null; // skill 本身就是内容,空参数也可发
    _menu = openRadialMenu(
      context: context,
      center: box.localToGlobal(box.size.center(Offset.zero)),
      centerIcon: Icons.close,
      centerTooltip: '关闭发送选项',
      onClosed: () => _menu = null, // 点遮罩/中心钮收起时同步句柄(didUpdateWidget 收尾用)
      actions: [
        RadialAction(
          offset: const Offset(-112, -8),
          icon: Icons.schedule,
          label: '排队发送',
          color: cs.primary,
          onTap: hasText
              ? () {
                  _close();
                  Haptics.send();
                  c.send();
                }
              : null,
        ),
        RadialAction(
          offset: const Offset(-82, -82),
          icon: Icons.bolt,
          label: '插话发送',
          color: cs.tertiary,
          onTap: hasText
              ? () {
                  _close();
                  Haptics.send();
                  c.send(steer: true);
                }
              : null,
        ),
        RadialAction(
          offset: const Offset(-8, -112),
          icon: Icons.stop_circle_outlined,
          label: '终止任务',
          color: cs.error,
          onTap: () {
            _close();
            Haptics.alert();
            c.stop();
          },
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: widget.c.input,
      builder: (_, v, _) {
        // 忙时始终可点(展开选项);空闲时输入为空且无 skill/附件则变淡
        final ready =
            widget.c.busy ||
            v.text.trim().isNotEmpty ||
            widget.c.pendingImages.isNotEmpty ||
            widget.c.pendingFiles.isNotEmpty ||
            widget.c.selectedSkill != null;
        return Opacity(
          opacity: ready ? 1 : 0.55,
          child: Semantics(
            label: widget.c.busy ? '发送选项' : '发送',
            button: true,
            child: BrandDotButton(
              icon: widget.c.busy
                  ? Icons.unfold_more_rounded
                  : Icons.arrow_upward_rounded,
              tooltip: widget.c.busy ? '发送选项' : '发送',
              onTap: () {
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
