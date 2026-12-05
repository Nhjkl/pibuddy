import 'package:flutter/material.dart';

import '../tokens.dart';
import '../util.dart';

/// 弧线浮动菜单里的一个动作:[offset] 是相对锚点中心(全局坐标)的位移;
/// [onTap] 为 null 表示当前不可用(整体变淡)。
class RadialAction {
  final Offset offset;
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback? onTap;
  const RadialAction({
    required this.offset,
    required this.icon,
    required this.label,
    required this.color,
    this.onTap,
  });
}

/// 弧线浮动菜单句柄:插入后用 [close] 收起(重复调用安全)。
class RadialMenu {
  RadialMenu._(this._entry, this._onClosed);

  final OverlayEntry _entry;
  final VoidCallback _onClosed;

  bool get isOpen => _entry.mounted;

  void close() {
    if (_entry.mounted) _entry.remove();
    _onClosed();
  }
}

/// 以 [center](全局坐标)为锚点弹出弧线浮动菜单:动作沿左上弧线从小到大落位,
/// 中心换成 [centerIcon](品牌渐变圆钮),点遮罩或中心关闭。
/// 发送键(忙时:排队/插话/终止)与附件键(相册/拍照/文件)共用这一套。
RadialMenu openRadialMenu({
  required BuildContext context,
  required Offset center,
  required List<RadialAction> actions,
  required IconData centerIcon,
  required String centerTooltip,
  VoidCallback? onClosed,
}) {
  final cs = Theme.of(context).colorScheme;
  late final RadialMenu menu;
  final entry = OverlayEntry(
    builder: (_) => _RadialMenuView(
      cs: cs,
      center: center,
      actions: actions,
      centerIcon: centerIcon,
      centerTooltip: centerTooltip,
      onDismiss: menu.close,
    ),
  );
  menu = RadialMenu._(entry, () => onClosed?.call());
  Overlay.of(context).insert(entry);
  return menu;
}

class _RadialMenuView extends StatelessWidget {
  const _RadialMenuView({
    required this.cs,
    required this.center,
    required this.actions,
    required this.centerIcon,
    required this.centerTooltip,
    required this.onDismiss,
  });

  final ColorScheme cs;
  final Offset center;
  final List<RadialAction> actions;
  final IconData centerIcon;
  final String centerTooltip;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: onDismiss,
              // 轻微压暗底层,让动作成为唯一焦点
              child: const ColoredBox(color: Color(0x3D000000)),
            ),
          ),
          for (final a in actions) _action(context, a),
          Positioned(
            left: center.dx - 20,
            top: center.dy - 20,
            child: BrandDotButton(
              icon: centerIcon,
              tooltip: centerTooltip,
              onTap: onDismiss,
            ),
          ),
        ],
      ),
    );
  }

  Widget _action(BuildContext context, RadialAction a) {
    final disabled = a.onTap == null;
    // 贴着锚点高度的动作(左下位):标签改放按钮上方,否则会被屏幕/键盘底边裁掉
    final low = a.offset.dy > -40;
    const labelH = 21.0; // fsMicro×1.2 ≈ 15 + 间距 6
    final label = Text(
      a.label,
      style: TextStyle(
        fontSize: T.fsMicro,
        height: 1.2,
        fontWeight: FontWeight.w600,
        color: cs.onSurface.withValues(alpha: disabled ? 0.5 : 0.9),
      ),
    );
    final button = Opacity(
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
              tooltip: a.label,
              backgroundColor: cs.surfaceContainerHighest,
              foregroundColor: a.color,
              elevation: 4,
              onPressed: a.onTap,
              child: Icon(a.icon, size: 20),
            ),
          ),
        ),
      ),
    );
    return Positioned(
      left: center.dx + a.offset.dx - 20,
      top: center.dy + a.offset.dy - 20 - (low ? labelH : 0),
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        // 无障碍:减少动画时动作直接落位
        duration: reduceMotion(context) ? Duration.zero : T.durBase,
        curve: T.curveSpring,
        builder: (_, v, child) => Transform.translate(
          offset: -a.offset * (1 - v),
          child: Transform.scale(
            scale: 0.6 + 0.4 * v,
            child: Opacity(opacity: v.clamp(0.0, 1.0), child: child),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: low
              ? [label, const SizedBox(height: 6), button]
              : [button, const SizedBox(height: 6), label],
        ),
      ),
    );
  }
}

/// 品牌渐变 40×40 圆钮:按下 0.94 的"咔嗒"缩放。发送键本体与浮动菜单的中心钮共用。
class BrandDotButton extends StatefulWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  const BrandDotButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    super.key,
  });

  @override
  State<BrandDotButton> createState() => _BrandDotButtonState();
}

class _BrandDotButtonState extends State<BrandDotButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.tooltip,
      child: GestureDetector(
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _pressed ? 0.94 : 1,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          child: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              gradient: T.bubbleGradient,
              shape: BoxShape.circle,
              boxShadow: context.palette.shadowBrand,
            ),
            child: Icon(widget.icon, color: T.textOnGradient, size: 20),
          ),
        ),
      ),
    );
  }
}
