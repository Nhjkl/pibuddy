// 输入卡上下文用量:顶边细条常显(低用量淡色)+ 路径条右端百分比小字(点开明细)
part of 'input_bar.dart';

/// 顶边条淡化阈值:低于 60% 半透明,过线实色,70 / 85% 再转琥珀 / 红
const double ctxBarDimBelow = 0.60;

/// 顶边用量条:宽度 = ctxUsed/modelCw,像电量条;常显,低时淡、快满变色。
/// 作为 Stack 的直接子级定位在卡顶,不套 ClipRRect,端部保持方角
class _CtxBar extends StatelessWidget {
  final double pct; // 已用 / 窗口,0–1
  const _CtxBar(this.pct);

  /// 配色:青→紫正常;70–85% 琥珀;>85% 红
  List<Color> _colors(Palette p) {
    if (pct >= 0.85) return [p.danger, p.danger];
    if (pct >= 0.70) return [p.warn, p.warn];
    return [p.accent, p.violet];
  }

  @override
  Widget build(BuildContext context) {
    return Positioned(
      key: const ValueKey('ctx-bar'),
      top: 0,
      left: 0,
      right: 0,
      child: AnimatedOpacity(
        opacity: pct < ctxBarDimBelow ? 0.45 : 1,
        duration: T.durBase,
        curve: T.curve,
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: pct),
          duration: T.durBase,
          curve: T.curve,
          builder: (_, v, _) => Align(
            alignment: Alignment.centerLeft,
            child: FractionallySizedBox(
              widthFactor: v,
              child: Container(
                height: 2,
                decoration: BoxDecoration(
                  gradient: LinearGradient(colors: _colors(context.palette)),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 路径条右端百分比小字:常驻,过阈值跟条同色报警;点按直开用量明细
class _CtxPctLabel extends StatelessWidget {
  final double pct; // 已用 / 窗口,0–1
  final VoidCallback onTap; // 点按 → 用量明细弹层
  const _CtxPctLabel(this.pct, {required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final color = pct >= 0.85
        ? p.danger
        : pct >= 0.70
        ? p.warn
        : cs.onSurfaceVariant.withValues(alpha: 0.5);
    return Tooltip(
      message: '上下文用量明细',
      child: Semantics(
        button: true,
        label: '上下文用量 ${(pct * 100).round()}%,查看明细',
        child: GestureDetector(
          key: const ValueKey('ctx-pct'),
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
            child: Text(
              '${(pct * 100).round()}%',
              style: TextStyle(
                fontSize: T.fsMicroDecor,
                height: 1,
                fontFamily: 'monospace',
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
