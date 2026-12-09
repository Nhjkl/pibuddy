part of 'workspace_tree_sheet.dart';

/// 首次加载的占位:几条工作区形状的灰条,避免闪一下"空"
class _RowsSkeleton extends StatelessWidget {
  const _RowsSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    Widget bar(double w, double h, double r) => Container(
      width: w,
      height: h,
      decoration: BoxDecoration(
        color: p.fillHover,
        borderRadius: BorderRadius.circular(r),
      ),
    );
    return ListView(
      padding: const EdgeInsets.fromLTRB(_kListPadH, 0, _kListPadH, 8),
      children: [
        for (var i = 0; i < 6; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: _kGroupGap),
            child: Container(
              height: 44,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              decoration: BoxDecoration(
                color: p.fillSubtle,
                borderRadius: BorderRadius.circular(T.rCard),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [bar(120, 10, 5), bar(i.isEven ? 200 : 160, 8, 4)],
              ),
            ),
          ),
      ],
    );
  }
}
