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

  /// true = 不占栈里一根胶囊,收进栈底一行紧凑图标条(菜单信息架构:脚本胶囊
  /// 是主要视觉,管理类固定项全部降级到图标条);[label] 仍用于长按提示与读屏。
  final bool compact;

  /// 测试锚点(图标条没有文字,用 key 找)。
  final Key? key;
  const RadialAction({
    required this.icon,
    required this.label,
    required this.color,
    this.onTap,
    this.dividedAbove = false,
    this.compact = false,
    this.key,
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

/// 径向菜单宿主(发送/附件/项目底行按钮三处共用):持有菜单句柄的生命周期。
/// [open] 以宿主自身(context 的 RenderObject)中心为锚点;任意原因收起(点遮罩/
/// 中心钮/点动作)都会把句柄清空。点动作时菜单先收起、动作后执行 —— 由
/// openRadialMenu 统一做,调用方不用再在每个 onTap 首行手写关闭。
class RadialMenuHost {
  RadialMenu? _menu;

  bool get isOpen => _menu != null;

  void close() {
    _menu?.close();
    _menu = null;
  }

  void dispose() => close();

  void open(
    BuildContext context, {
    required IconData centerIcon,
    required String centerTooltip,
    List<RadialAction> actions = const [],
    List<RadialAction> Function()? actionsBuilder,
    Listenable? listenable,
  }) {
    close();
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    _menu = openRadialMenu(
      context: context,
      center: box.localToGlobal(box.size.center(Offset.zero)),
      centerIcon: centerIcon,
      centerTooltip: centerTooltip,
      onClosed: () => _menu = null,
      actions: actions,
      actionsBuilder: actionsBuilder,
      listenable: listenable,
    );
  }
}

/// 以 [center](全局坐标)为锚点弹出纵向栈浮动菜单:动作以「图标+文字」胶囊
/// 右对齐竖排悬在锚点上方(input-bottom 原型 C 方案),可读性优先、后续加子项不挤;
/// 锚点贴屏幕左缘时传 [alignLeft],胶囊改为左对齐(栈从锚点左下角长出),否则会被
/// 窄屏边距挤出屏幕;不传时自动判断:锚点在屏幕左半边就左对齐。
/// 压暗背景保留、中心换成 [centerIcon](品牌渐变圆钮),点胶囊执行动作,
/// 点遮罩或中心关闭。发送键(忙时:排队/插话/终止)、附件键(相册/拍照/文件)
/// 与底行快捷按钮的 ▷ 钮共用。
/// 传 [listenable] + [actionsBuilder] 时菜单项在每次通知后重建
/// (项目按钮菜单:运行耗时实时、状态变化实时),入场动画不受重建影响。
RadialMenu openRadialMenu({
  required BuildContext context,
  required Offset center,
  List<RadialAction>? actions,
  required IconData centerIcon,
  required String centerTooltip,
  bool alignLeft = false,
  VoidCallback? onClosed,
  Listenable? listenable,
  List<RadialAction> Function()? actionsBuilder,
}) {
  // 锚点在屏幕左半边时自动左对齐(右对齐栈会往左溢出屏幕),否则右对齐
  final left = alignLeft || center.dx < MediaQuery.of(context).size.width / 2;
  final cs = Theme.of(context).colorScheme;
  late final RadialMenu menu;
  Widget view() => _RadialMenuView(
    cs: cs,
    center: center,
    actions: actionsBuilder?.call() ?? actions ?? const <RadialAction>[],
    centerIcon: centerIcon,
    centerTooltip: centerTooltip,
    alignLeft: left,
    onDismiss: menu.close,
  );
  final entry = OverlayEntry(
    builder: (_) => listenable == null
        ? view()
        : ListenableBuilder(listenable: listenable, builder: (_, _) => view()),
  );
  menu = RadialMenu._(entry, () => onClosed?.call());
  Overlay.of(context).insert(entry);
  return menu;
}

/// 胶囊间隔:_RadialMenuView 量栈高(定栈顶位置)与 _RadialStack 排版共用,两处必须同值
const _pillGap = 4.0;

class _RadialMenuView extends StatelessWidget {
  const _RadialMenuView({
    required this.cs,
    required this.center,
    required this.actions,
    required this.centerIcon,
    required this.centerTooltip,
    required this.alignLeft,
    required this.onDismiss,
  });

  final ColorScheme cs;
  final Offset center;
  final List<RadialAction> actions;
  final IconData centerIcon;
  final String centerTooltip;
  final bool alignLeft;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    const pillH = 38.0;
    const dividerH = 11.0; // 发丝线 + 上下各 5 呼吸
    // compact 项收进栈底图标条,不占胶囊;普通项(脚本/停止/主行动)竖排
    final pills = [
      for (final a in actions)
        if (!a.compact) a,
    ];
    final footer = [
      for (final a in actions)
        if (a.compact) a,
    ];
    // 栈高 = 胶囊 + 普通间隔;分组处用 dividerH 替代普通间隔
    var stackH = 0.0;
    for (var i = 0; i < pills.length; i++) {
      if (i > 0) {
        stackH += pills[i].dividedAbove ? dividerH : _pillGap;
      }
      stackH += pillH;
    }
    if (footer.isNotEmpty) stackH += dividerH + pillH;
    // 栈底悬在锚点钮上方:锚点半高 20 + 10 呼吸;顶到屏幕上沿时保底 12 边距
    final top = (center.dy - 30 - stackH).clamp(12.0, double.infinity);
    // 默认栈右缘对齐锚点右缘;左对齐时栈左缘对齐锚点左缘;窄屏保底 12 边距
    final side = alignLeft
        ? (center.dx - 20).clamp(12.0, double.infinity)
        : (MediaQuery.of(context).size.width - center.dx - 20).clamp(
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
              child: const ColoredBox(color: T.scrim),
            ),
          ),
          Positioned(
            left: alignLeft ? side : null,
            right: alignLeft ? null : side,
            top: top,
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              // 无障碍:减少动画时动作直接落位
              duration: reduceMotion(context) ? Duration.zero : T.durBase,
              curve: T.curveSpring,
              // 整栈从锚点方向"长"出来:生长原点在锚点一侧的下角
              builder: (_, v, child) => Transform.translate(
                offset: Offset(0, (1 - v) * 24),
                child: Transform.scale(
                  scale: 0.72 + 0.28 * v,
                  alignment: alignLeft
                      ? Alignment.bottomLeft
                      : Alignment.bottomRight,
                  child: Opacity(opacity: v.clamp(0.0, 1.0), child: child),
                ),
              ),
              child: _RadialStack(
                cs: cs,
                alignLeft: alignLeft,
                pills: pills,
                footer: footer,
                onDismiss: onDismiss,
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
}

/// 栈的排版:胶囊按组竖排(分组处发丝线替代普通间隔),底行是紧凑图标条。
/// 量栈高(定栈顶位置)在 _RadialMenuView;可点壳 / 胶囊 / 图标格的构建跟排版一起放这里
class _RadialStack extends StatelessWidget {
  const _RadialStack({
    required this.cs,
    required this.alignLeft,
    required this.pills,
    required this.footer,
    required this.onDismiss,
  });

  final ColorScheme cs;
  final bool alignLeft;
  final List<RadialAction> pills; // 普通项,竖排胶囊
  final List<RadialAction> footer; // compact 项,收进栈底图标条
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    const chipW = 40.0;
    const chipGap = 6.0;
    final footerW = footer.length * chipW + (footer.length - 1) * chipGap;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: alignLeft
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.end,
      children: [
        for (var i = 0; i < pills.length; i++) ...[
          if (i > 0 && pills[i].dividedAbove)
            // 分组发丝线:右对齐短横线,宽同最小胶囊
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Container(
                width: 116,
                height: 1,
                color: context.palette.hairline,
              ),
            )
          else if (i > 0)
            const SizedBox(height: _pillGap),
          _pill(pills[i]),
        ],
        if (footer.isNotEmpty) ...[
          // 图标条与胶囊之间的分组发丝线,宽随图标条
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Container(
              width: footerW,
              height: 1,
              color: context.palette.hairline,
            ),
          ),
          const SizedBox(height: 5),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < footer.length; i++) ...[
                if (i > 0) const SizedBox(width: chipGap),
                _compactChip(footer[i]),
              ],
            ],
          ),
        ],
      ],
    );
  }

  /// 动作可点壳:禁用淡显 + Material/InkWell,点按先收菜单再执行
  Widget _actionTap({
    required RadialAction a,
    Key? key,
    required Widget child,
  }) {
    final disabled = a.onTap == null;
    final r = BorderRadius.circular(12);
    return Opacity(
      opacity: disabled ? 0.35 : 1,
      child: Material(
        key: key,
        color: cs.surfaceContainerHighest,
        borderRadius: r,
        elevation: 4,
        child: InkWell(
          borderRadius: r,
          // 点动作:先收菜单再执行(三个宿主的 onTap 首行原本都是手动关闭)
          onTap: disabled
              ? null
              : () {
                  onDismiss();
                  a.onTap!();
                },
          child: child,
        ),
      ),
    );
  }

  Widget _pill(RadialAction a) {
    final disabled = a.onTap == null;
    return _actionTap(
      a: a,
      // 紧凑胶囊(38 高,浮层属于瞬时操作,按压目标略小于底行按钮可接受)
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 38, minWidth: 116),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(a.icon, size: 16, color: a.color),
              const SizedBox(width: 8),
              Text(
                a.label,
                style: TextStyle(
                  fontSize: T.fsLabel,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurface.withValues(alpha: disabled ? 0.5 : 0.9),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 栈底紧凑图标条的一格:40×38 图标 chip,长按出文字提示,
  /// 读屏显式 button + 完整文字(图标对读屏是匿名的)。
  Widget _compactChip(RadialAction a) {
    final disabled = a.onTap == null;
    return Semantics(
      button: true,
      enabled: !disabled,
      excludeSemantics: true,
      label: a.label,
      child: Tooltip(
        message: a.label,
        child: _actionTap(
          a: a,
          key: a.key,
          child: SizedBox(
            width: 40,
            height: 38,
            child: Icon(a.icon, size: 18, color: a.color),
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
  final VoidCallback? onLongPress;
  final Color? color;
  final Color? iconColor;
  const BrandDotButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.onLongPress,
    this.color,
    this.iconColor,
    super.key,
  });

  @override
  State<BrandDotButton> createState() => _BrandDotButtonState();
}

class _BrandDotButtonState extends State<BrandDotButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final bg = widget.color;
    return Tooltip(
      message: widget.tooltip,
      // 有长按动作时禁用默认 longPress 触发,避免与手势竞技场冲突
      triggerMode: widget.onLongPress != null
          ? TooltipTriggerMode.manual
          : null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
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
                  color: bg,
                  gradient: bg == null ? context.palette.actionGradient : null,
                  shape: BoxShape.circle,
                  boxShadow: bg == null ? context.palette.shadowBrand : null,
                ),
                child: Icon(
                  widget.icon,
                  color: widget.iconColor ?? context.palette.onAction,
                  size: 20,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
