// 输入卡顶边上下文用量条 + 右上角百分比小数字
part of 'input_bar.dart';

/// 顶边用量条:宽度 = ctxUsed/modelCw,像电量条,平时无感快满变色。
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
    );
  }
}

/// 右上角小数字:低时弱化,过阈值后跟条同色报警;点按直开用量明细
class _CtxPctBadge extends StatelessWidget {
  final double pct; // 已用 / 窗口,0–1
  final VoidCallback onTap; // 点按 → 用量明细弹层
  const _CtxPctBadge(this.pct, {required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final color = pct >= 0.85
        ? p.danger
        : pct >= 0.70
        ? p.warn
        : cs.onSurfaceVariant.withValues(alpha: 0.5);
    return Positioned(
      key: const ValueKey('ctx-pct'),
      top: 0,
      right: 6,
      child: Tooltip(
        message: '上下文用量明细',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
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
