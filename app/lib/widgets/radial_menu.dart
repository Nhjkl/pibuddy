import 'package:flutter/material.dart';

import '../tokens.dart';
import '../util.dart';

/// 纵向栈浮动菜单里的一个动作:[onTap] 为 null 表示当前不可用(整体变淡)。
/// [dividedAbove] 为 true 时在本项上方画分组发丝线(菜单项多时拆组,如附件组/会话组)。
class RadialAction {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback? onTap;
  final bool dividedAbove;
  const RadialAction({
    required this.icon,
    required this.label,
    required this.color,
    this.onTap,
    this.dividedAbove = false,
  });
}

/// 浮动菜单句柄:插入后用 [close] 收起(重复调用安全)。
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

/// 以 [center](全局坐标)为锚点弹出纵向栈浮动菜单:动作以「图标+文字」胶囊
/// 右对齐竖排悬在锚点上方(input-bottom 原型 C 方案),可读性优先、后续加子项不挤。
/// 压暗背景保留、中心换成 [centerIcon](品牌渐变圆钮),点胶囊执行动作,
/// 点遮罩或中心关闭。发送键(忙时:排队/插话/终止)与附件键(相册/拍照/文件)共用。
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
    const pillH = 44.0;
    const pillGap = 8.0;
    const dividerH = 17.0; // 发丝线 + 上下各 8 呼吸
    // 栈高 = 胶囊 + 普通间隔;分组处用 dividerH 替代普通间隔
    var stackH = 0.0;
    for (var i = 0; i < actions.length; i++) {
      if (i > 0) {
        stackH += actions[i].dividedAbove ? dividerH : pillGap;
      }
      stackH += pillH;
    }
    // 栈底悬在锚点钮上方:锚点半高 20 + 10 呼吸;顶到屏幕上沿时保底 12 边距
    final top = (center.dy - 30 - stackH).clamp(12.0, double.infinity);
    // 栈右缘对齐锚点右缘;窄屏保底 12 边距
    final right = (MediaQuery.of(context).size.width - center.dx - 20).clamp(
      12.0,
      double.infinity,
    );
    return Material(
      color: Colors.transparent,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: onDismiss,
              // 轻微压暗底层,让动作成为唯一焦点(input-bottom 原型:保留)
              child: const ColoredBox(color: Color(0x3D000000)),
            ),
          ),
          Positioned(
            right: right,
            top: top,
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              // 无障碍:减少动画时动作直接落位
              duration: reduceMotion(context) ? Duration.zero : T.durBase,
              curve: T.curveSpring,
              // 整栈从锚点方向"长"出来:右下角为生长原点
              builder: (_, v, child) => Transform.translate(
                offset: Offset(0, (1 - v) * 24),
                child: Transform.scale(
                  scale: 0.72 + 0.28 * v,
                  alignment: Alignment.bottomRight,
                  child: Opacity(opacity: v.clamp(0.0, 1.0), child: child),
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  for (var i = 0; i < actions.length; i++) ...[
                    if (i > 0 && actions[i].dividedAbove)
                      // 分组发丝线:右对齐短横线,宽同最小胶囊
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Container(
                          width: 132,
                          height: 1,
                          color: context.palette.hairline,
                        ),
                      )
                    else if (i > 0)
                      const SizedBox(height: pillGap),
                    _pill(actions[i]),
                  ],
                ],
              ),
            ),
          ),
          Positioned(
            left: center.dx - 22,
            top: center.dy - 22,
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

  Widget _pill(RadialAction a) {
    final disabled = a.onTap == null;
    final r = BorderRadius.circular(14);
    return Opacity(
      opacity: disabled ? 0.35 : 1,
      // 44 高热区;胶囊自带文字(input-bottom 原型:可读性优先)
      child: Material(
        color: cs.surfaceContainerHighest,
        borderRadius: r,
        elevation: 4,
        child: InkWell(
          borderRadius: r,
          onTap: a.onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44, minWidth: 132),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(a.icon, size: 18, color: a.color),
                  const SizedBox(width: 10),
                  Text(
                    a.label,
                    style: TextStyle(
                      fontSize: T.fsLabel,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurface.withValues(
                        alpha: disabled ? 0.5 : 0.9,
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

/// 品牌渐变 40×40 圆钮(44×44 拇指热区),按下 0.94 的"咔嗒"缩放。
/// 发送键本体与浮动菜单的中心钮共用。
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
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onTap,
        // 44×44 热区包住 40 视觉圆钮(input-bottom 原型:热区统一 44)
        child: SizedBox(
          width: 44,
          height: 44,
          child: Center(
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
        ),
      ),
    );
  }
}
