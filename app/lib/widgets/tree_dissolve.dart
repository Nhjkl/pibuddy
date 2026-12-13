part of 'workspace_tree_sheet.dart';

/// 会话行「消散」:确认删除后整行淡出 + 微缩 + 发虚,同时高度塌缩让邻行平滑上移;
/// dying 标记撤掉(删失败)时动画反向,行原样复原。
/// idle(value=0)直接返回 child 本体,不额外包裹,无布局/绘制成本。
class _Dissolving extends StatefulWidget {
  final bool dying;
  final Widget child;
  const _Dissolving({required this.dying, required this.child});

  @override
  State<_Dissolving> createState() => _DissolvingState();
}

class _DissolvingState extends State<_Dissolving>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctl = AnimationController(
    vsync: this,
    duration: T.durDissolve,
    value: widget.dying ? 1 : 0, // 首建就带标记的行直接落终态,不闪回
  );

  @override
  void didUpdateWidget(covariant _Dissolving old) {
    super.didUpdateWidget(old);
    if (widget.dying != old.dying) {
      widget.dying ? _ctl.forward() : _ctl.reverse();
    }
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctl,
      child: widget.child,
      builder: (context, child) {
        final t = _ctl.value;
        if (t == 0) return child!;
        // 淡出走 easeIn:前段只发虚不动声色,后段快速散掉,收得干脆
        final e = Curves.easeIn.transform(t);
        return ClipRect(
          child: Align(
            alignment: Alignment.topCenter,
            heightFactor: 1 - e, // 塌缩时裁掉溢出的下半截(ClipRect)
            child: IgnorePointer(
              ignoring: true, // 消散中的行不可再点
              child: Opacity(
                opacity: 1 - e,
                child: Transform.scale(
                  scale: 1 - 0.08 * e,
                  child: ImageFiltered(
                    imageFilter: ImageFilter.blur(
                      sigmaX: 2.5 * t,
                      sigmaY: 2.5 * t,
                    ),
                    enabled: t < 1, // 终态不再跑模糊滤镜
                    child: child,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
