// 输入卡内的文本输入框(只在点击时聚焦;回车行为按平台分流)
part of 'input_bar.dart';

/// 输入框:控制器与焦点策略都在外面(controller 由 ChatController 持有,
/// 焦点节点由 _TapToFocus 持有),这里只负责外观与回车行为
class _InputField extends StatelessWidget {
  final ChatController c;
  const _InputField(this.c);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return _TapToFocus(
      builder: (context, node) => TextField(
        focusNode: node,
        controller: c.input,
        minLines: 1,
        maxLines: 5,
        // 手机软键盘:回车即换行(不要“发送”键把回车抢走);
        // web/桌面有物理键盘,回车发送、Shift+Enter 换行
        textInputAction: kIsWeb
            ? TextInputAction.send
            : TextInputAction.newline,
        onSubmitted: kIsWeb ? (_) => c.send() : null,
        style: TextStyle(fontSize: T.fsRead, height: 1.45, color: cs.onSurface),
        decoration: InputDecoration(
          // web/桌面有物理键盘,提示换行快捷键;手机软键盘用回车即可换行;
          // 选了 skill 后提示变参数位(skill 本身就是内容,可空发送)
          hintText: c.api == null
              ? '连接服务器后开始对话…'
              : c.selectedSkill != null
              ? '给 ${c.selectedSkill!.name} 的参数(可空)'
              : kIsWeb
              ? '输入消息,/ 调用技能,Shift+Enter 换行'
              : '输入消息,/ 调用技能',
          hintStyle: TextStyle(
            color: cs.onSurfaceVariant.withValues(alpha: 0.7),
          ),
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          filled: false,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 10,
            vertical: 16,
          ),
        ),
      ),
    );
  }
}
