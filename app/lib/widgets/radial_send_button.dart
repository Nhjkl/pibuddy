import 'package:flutter/material.dart';

import '../chat_controller.dart';
import '../util.dart';
import 'radial_menu.dart';

/// 发送键:空闲时点按发送(空输入淡显);忙时按输入状态直达:
/// - 输入为空:变红「■ 终止」,一键终止当前轮;
/// - 输入有内容:点按直接「排队发送」,长按弹出「⚡ 插话发送」/「■ 终止任务」。
class RadialSendButton extends StatefulWidget {
  final ChatController c;
  const RadialSendButton(this.c, {super.key});

  @override
  State<RadialSendButton> createState() => _RadialSendButtonState();
}

class _RadialSendButtonState extends State<RadialSendButton> {
  final _host = RadialMenuHost();

  @override
  void didUpdateWidget(covariant RadialSendButton old) {
    super.didUpdateWidget(old);
    // 任务结束若还挂着长按菜单,下帧收起
    if (!widget.c.busy && _host.isOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _host.close());
    }
  }

  @override
  void dispose() {
    _host.dispose();
    super.dispose();
  }

  void _openSteerMenu() {
    final c = widget.c;
    final cs = Theme.of(context).colorScheme;
    Haptics.light();
    _host.open(
      context,
      centerIcon: Icons.close,
      centerTooltip: '关闭发送选项',
      actions: [
        RadialAction(
          icon: Icons.bolt,
          label: '插话发送',
          color: cs.tertiary,
          onTap: () {
            Haptics.send();
            c.send(steer: true);
          },
        ),
        RadialAction(
          icon: Icons.stop_circle_outlined,
          label: '终止任务',
          color: cs.error,
          onTap: () {
            Haptics.alert();
            c.stop();
          },
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: widget.c.input,
      builder: (_, v, _) {
        final hasContent =
            v.text.trim().isNotEmpty ||
            widget.c.pendingImages.isNotEmpty ||
            widget.c.pendingFiles.isNotEmpty ||
            widget.c.selectedSkill != null;
        final busy = widget.c.busy;
        if (busy && !hasContent) {
          return Semantics(
            label: '终止任务',
            button: true,
            child: BrandDotButton(
              icon: Icons.stop_rounded,
              tooltip: '终止任务',
              color: cs.error,
              iconColor: cs.onError,
              onTap: () {
                Haptics.alert();
                widget.c.stop();
              },
            ),
          );
        }
        if (busy) {
          return Semantics(
            label: '排队发送',
            button: true,
            child: BrandDotButton(
              icon: Icons.schedule,
              tooltip: '排队发送（长按插话）',
              onTap: () {
                Haptics.send();
                widget.c.send();
              },
              onLongPress: _openSteerMenu,
            ),
          );
        }
        return Opacity(
          opacity: hasContent ? 1 : 0.55,
          child: Semantics(
            label: '发送',
            button: true,
            child: BrandDotButton(
              icon: Icons.arrow_upward_rounded,
              tooltip: '发送',
              onTap: () {
                Haptics.send();
                widget.c.send();
              },
            ),
          ),
        );
      },
    );
  }
}
