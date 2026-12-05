import 'package:flutter/material.dart';

import '../tokens.dart';
import '../util.dart';

/// 骨架屏微光:一层高光带 1.4s 往复扫过子树。系统"减少动画"时直接静态呈现子树。
/// 只包骨架占位(自身是纯色块),ShaderMask 的离屏代价可忽略。
class Shimmer extends StatefulWidget {
  const Shimmer({super.key, required this.child});

  final Widget child;

  @override
  State<Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<Shimmer> with SingleTickerProviderStateMixin {
  late final AnimationController _ac = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final rm = reduceMotion(context);
    if (rm && _ac.isAnimating) _ac.stop();
    if (!rm && !_ac.isAnimating) _ac.repeat();
  }

  @override
  void dispose() {
    _ac.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (reduceMotion(context)) return widget.child;
    return AnimatedBuilder(
      animation: _ac,
      builder: (context, _) {
        final t = _ac.value;
        // 高光带从左侧扫到右侧:Alignment 允许超出 [-1,1],用平移 begin/end 实现
        final dx = -2.2 + 4.4 * t;
        return ShaderMask(
          blendMode: BlendMode.srcATop,
          shaderCallback: (bounds) => LinearGradient(
            begin: Alignment(dx - 0.8, -0.6),
            end: Alignment(dx + 0.8, 0.6),
            colors: const [
              Color(0x00FFFFFF),
              Color(0x59FFFFFF),
              Color(0x00FFFFFF),
            ],
            stops: const [0, 0.5, 1],
          ).createShader(bounds),
          child: widget.child,
        );
      },
      child: widget.child,
    );
  }
}

/// 历史会话载入中的占位:按真实气泡的版式/配色/圆角画一组假对话,外面包微光。
/// 出现时机:从新会话切到历史会话,快照还没拉回来 —— 之前这段时间停在新会话空态,
/// 像是"卡住";骨架屏让用户立刻知道正在载入,而内容落位时版式也对得上,不跳。
class HistorySkeleton extends StatelessWidget {
  const HistorySkeleton({super.key});

  static const _userRadius = BorderRadius.only(
    topLeft: Radius.circular(T.rBubble),
    topRight: Radius.circular(T.rBubble),
    bottomLeft: Radius.circular(T.rBubble),
    bottomRight: Radius.circular(6),
  );
  static const _botRadius = BorderRadius.only(
    topLeft: Radius.circular(T.rBubble),
    topRight: Radius.circular(T.rBubble),
    bottomLeft: Radius.circular(6),
    bottomRight: Radius.circular(T.rBubble),
  );

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final dark = cs.brightness == Brightness.dark;
    final barColor = cs.onSurfaceVariant.withValues(alpha: dark ? 0.16 : 0.13);
    final bubbleColor = dark ? cs.surfaceContainerHigh : cs.surfaceContainerLowest;
    final maxW = MediaQuery.sizeOf(context).width - 24;

    Widget bar(double h, {double? w}) => Container(
      height: h,
      width: w,
      decoration: BoxDecoration(color: barColor, borderRadius: BorderRadius.circular(6)),
    );

    // 假的一轮:右侧用户短气泡 + 左侧助手多行卡;行数/宽度带点变化,不像网格
    List<Widget> exchange(int i) {
      final userW = maxW * const [0.52, 0.38, 0.6, 0.45, 0.56, 0.42][i % 6];
      final lines = const [3, 4, 2, 5, 3, 2][i % 6];
      return [
        Align(
          alignment: Alignment.centerRight,
          child: Container(
            width: userW,
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            alignment: Alignment.centerRight,
            decoration: BoxDecoration(color: barColor, borderRadius: _userRadius),
            child: bar(12, w: userW * 0.55),
          ),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: Container(
            width: maxW,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: bubbleColor,
              borderRadius: _botRadius,
              boxShadow: dark
                  ? null
                  : const [
                      BoxShadow(
                        color: Color(0x14000000),
                        blurRadius: 16,
                        offset: Offset(0, 4),
                      ),
                    ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var j = 0; j < lines; j++) ...[
                  if (j > 0) const SizedBox(height: 9),
                  FractionallySizedBox(
                    widthFactor: j == lines - 1 ? 0.55 : (j % 2 == 0 ? 0.97 : 0.9),
                    alignment: Alignment.centerLeft,
                    child: bar(12),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
      ];
    }

    return Semantics(
      label: '正在载入历史消息',
      child: ExcludeSemantics(
        child: Shimmer(
          child: ListView(
            physics: const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: Center(
                  child: Text(
                    '正在载入历史消息…',
                    style: TextStyle(fontSize: T.fsMicro, height: 1.2, color: cs.onSurfaceVariant),
                  ),
                ),
              ),
              for (var i = 0; i < 6; i++) ...exchange(i),
            ],
          ),
        ),
      ),
    );
  }
}
