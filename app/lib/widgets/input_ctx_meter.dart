// 输入卡顶边上下文用量条(≥60% 才亮,平时静默,明细在模型弹层查看)
part of 'input_bar.dart';

/// 上下文用量条显现阈值:低于 60% 不占位不打扰,满载前再渐进警示
const double ctxBarThreshold = 0.60;

/// 顶边用量条:宽度 = ctxUsed/modelCw,像电量条,达到阈值后亮起、快满变色。
/// 作为 Stack 的直接子级定位在卡顶,不套 ClipRRect,端部保持方角
class _CtxBar extends StatelessWidget {
  final double pct; // 已用 / 窗口,0–1
  const _CtxBar(this.pct);

  /// 配色:60–70% 青→紫;70–85% 琥珀;>85% 红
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
