// 输入卡外壳:自上而下路径条(右端上下文百分比)/ skill tag / 排队 / 输入框 / 底行,用量条浮在顶边
part of 'input_bar.dart';

/// 输入卡本体:内容竖排成列;顶边用量条是 Stack 上的浮层,
/// 有快照且窗口已知就常显(低用量淡色),否则整块不占位
class _InputCard extends StatelessWidget {
  final ChatController c;
  final double? ctxPct; // 已用 / 窗口,0–1;null = 无快照或窗口未知,条与百分比都不显示
  final VoidCallback onCtxTap; // 点路径条右端百分比 → 用量明细弹层
  final String modelLabel; // 模型 chip 文字:模型名 + 思考档
  final VoidCallback onModelTap; // 点模型 chip → 模型 / 思考等级弹层
  const _InputCard(
    this.c, {
    required this.ctxPct,
    required this.onCtxTap,
    required this.modelLabel,
    required this.onModelTap,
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
              // 顶部路径条:当前工作区常驻可见,右端带上下文百分比;点按打开工作区/历史树
              _PathBar(c, ctxPct: pct, onCtxTap: onCtxTap),
              _SkillTag(c),
              if (c.pendingQ.isNotEmpty) _QueueStrip(c),
              _InputField(c),
              _BottomRow(c, modelLabel: modelLabel, onModelTap: onModelTap),
            ],
          ),
          if (pct != null) _CtxBar(pct),
        ],
      ),
    );
  }
}
