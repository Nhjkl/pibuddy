// 输入卡底行高频动作:模型 chip / 脚本 / 附件 / 发送
part of 'input_bar.dart';

/// 底行高频动作(模型/快捷按钮/图片/发送):热区统一 44dp、6px 间距,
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
            // 模型 chip 与 + 键之间留 8px 缝隙(chip 文字长时不顶住)
            const SizedBox(width: 8),
            // 项目快捷按钮(▷):点开在上方弹出纵向栈菜单(本项目按钮 +
            // 管理/补齐/刷新),与 + 键、忙时发送键同一套浮动菜单
            ScriptButton(c),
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
