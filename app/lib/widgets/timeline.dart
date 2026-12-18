// 主聊天时间轴的行级小件:插话行。面板/节点/竖线/折叠条等骨架在
// timeline_skeleton.dart(独立库,与子代理详情页共用)。
part of 'bubbles.dart';

/// 主聊天时间轴的插话行:行头「插话」,未回显时跟 dim 小字「待送达」,
/// 正文为详情页同款文本卡
(Widget, Widget) _steerRow(BuildContext context, UserMsg m) {
  final cs = Theme.of(context).colorScheme;
  return (
    tlNode(Icons.front_hand_outlined, cs.primary),
    Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '插话',
              style: TextStyle(
                fontSize: T.fsLabel,
                height: 1.3,
                color: cs.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (!m.echoed) ...[
              const SizedBox(width: 8),
              Text(
                '待送达',
                style: TextStyle(
                  fontSize: T.fsMicro,
                  height: 1.3,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 6),
        steerCard(context, m.text),
      ],
    ),
  );
}
