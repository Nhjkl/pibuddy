// 输入卡底行高频动作:模型 chip / 新会话(长按临时) / 附件 / 发送
part of 'input_bar.dart';

/// 底行高频动作(模型 / 新会话 / 附件 / 发送):热区统一 44dp、6px 间距,
/// 与文字区之间加发丝线自成一层;历史/工作区入口在顶部路径条,这里只放模型 chip
class _BottomRow extends StatelessWidget {
  final ChatController c;
  final String modelLabel; // 模型名 + 思考档(思:xx)
  final VoidCallback onModelTap; // 点模型 chip → 模型 / 思考等级弹层
  const _BottomRow(
    this.c, {
    required this.modelLabel,
    required this.onModelTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Container(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: context.palette.hairline)),
        ),
        padding: const EdgeInsets.only(top: 8),
        child: Row(
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: _Chip(
                  icon: Icons.auto_awesome_outlined,
                  iconColor: cs.primary,
                  label: modelLabel,
                  labelColor: cs.onSurface,
                  tooltip: '切换模型 / 思考等级',
                  onTap: onModelTap,
                  trailing: Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 18,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            // 模型 chip 与右侧按钮之间留 8px 缝隙(chip 文字长时不顶住)
            const SizedBox(width: 8),
            // 新会话钮:短按新会话,长按临时会话
            _NewSessionButton(c),
            const SizedBox(width: 6),
            // 附件键(相册 / 拍照 / 文件):淡底胶囊,与模型 chip 同款;
            // 点开在上方弹出纵向栈动作,与忙时发送键同一套浮动菜单
            AttachButton(c),
            const SizedBox(width: 6),
            RadialSendButton(c),
          ],
        ),
      ),
    );
  }
}

/// 底行新会话钮:短按新建正式会话,长按新建临时会话(不进历史列表)。
/// Tooltip 设为 manual:避免默认的 longPress 触发器抢占 InkWell.onLongPress 手势竞技场
class _NewSessionButton extends StatelessWidget {
  final ChatController c;
  const _NewSessionButton(this.c);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Tooltip(
      message: '新会话（长按临时会话）',
      triggerMode: TooltipTriggerMode.manual,
      child: Material(
        color: context.palette.fillSubtle,
        borderRadius: BorderRadius.circular(T.rChip),
        child: InkWell(
          key: const ValueKey('new-session-btn'),
          onTap: () {
            Haptics.light();
            c.newSession();
          },
          onLongPress: () {
            Haptics.send();
            c.newSession(temp: true);
          },
          borderRadius: BorderRadius.circular(T.rChip),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Icon(
                Icons.add_comment_outlined,
                size: 22,
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
