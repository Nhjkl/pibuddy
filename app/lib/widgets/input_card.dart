// 输入卡外壳:自上而下路径条 / skill tag / 排队 / 输入框 / 底行,用量条浮在顶边
part of 'input_bar.dart';

/// 输入卡本体:内容竖排成列;顶边用量条与右上角小数字是 Stack 上的浮层,
/// 显隐由 ctxPct 是否为 null 决定(无快照或窗口未知时整块不占位)
class _InputCard extends StatelessWidget {
  final ChatController c;
  final double? ctxPct; // 已用 / 窗口,0–1;null = 用量条整块隐藏
  final String modelLabel; // 模型 chip 文字:模型名 + 思考档
  final VoidCallback onModelTap; // 点模型 chip → 模型 / 思考等级弹层
  final VoidCallback onCtxTap; // 点右上角小数字 → 用量明细
  const _InputCard(
    this.c, {
    required this.ctxPct,
    required this.modelLabel,
    required this.onModelTap,
    required this.onCtxTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final pct = ctxPct; // 局部变量才能做 null 提升(字段不提升)
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      // 深色:低一级表面;浅色:纯白卡片,靠阴影浮起
      decoration: BoxDecoration(
        color: cs.brightness == Brightness.dark
            ? cs.surfaceContainerLow.withValues(alpha: 0.96)
            : cs.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(T.rCard),
        border: Border.all(color: context.palette.hairline),
        boxShadow: context.palette.shadowLift,
      ),
      // 不套 ClipRRect:顶边用量条端部要方角(input-polish 备注);
      // 条已在内边距内、距圆角弧线尚远,方形不会溢出卡片
      child: Stack(
        children: [
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 顶部路径条:当前工作区常驻可见,是工作区/历史树的唯一入口(C 方案);
              // 右上角有用量小数字时让出顶部空间
              _PathBar(c, ctxTop: pct != null),
              _SkillTag(c),
              if (c.pendingQ.isNotEmpty) _QueueStrip(c),
              _InputField(c),
              _BottomRow(c, modelLabel: modelLabel, onModelTap: onModelTap),
            ],
          ),
          if (pct != null) _CtxBar(pct),
          if (pct != null) _CtxPctBadge(pct, onTap: onCtxTap),
        ],
      ),
    );
  }
}
