// 子代理详情页底部插话输入栏(仅 status == running 时挂上):待送达提示行 +
// 快捷 chip(固定文本直发)+ 输入框/发送。同 library part,纯展示:文本与发送中
// 状态都在详情页 State,这里经 controller 与回调收发
part of 'bubbles.dart';

class ChildSteerBar extends StatelessWidget {
  final int pending; // 子会话待交付插话数:> 0 时顶部提示行
  final bool sending; // 请求在途:chip 与发送键全部禁用
  final TextEditingController controller;
  final ValueChanged<String> onSend; // 点发送/chip:原样上抛,trim 在 State 里做

  const ChildSteerBar({
    super.key,
    required this.pending,
    required this.sending,
    required this.controller,
    required this.onSend,
  });

  /// 快捷 chip:点按即发固定文本(问进度走 steer 同款框架;「继续」是问停后的
  /// 手动兜底)
  static const quickChips = <String>['进度?', '继续'];

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
        decoration: BoxDecoration(
          color: cs.surfaceContainerLow,
          border: Border(top: BorderSide(color: p.hairline)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (pending > 0)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  '$pending 条插话等当前工具跑完后送达',
                  style: TextStyle(
                    fontSize: T.fsLabel,
                    height: 1.35,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ),
            Row(
              children: [
                for (final label in quickChips) ...[
                  ActionChip(
                    label: Text(
                      label,
                      style: TextStyle(
                        fontSize: T.fsLabel,
                        height: 1.2,
                        color: cs.onSurface,
                      ),
                    ),
                    onPressed: sending ? null : () => onSend(label),
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: TextField(
                    controller: controller,
                    minLines: 1,
                    maxLines: 4, // 指令可换行,超过 4 行内滚
                    style: TextStyle(
                      fontSize: T.fsRead,
                      height: 1.35,
                      color: cs.onSurface,
                    ),
                    decoration: const InputDecoration(
                      hintText: '插话:问进度或补充指示',
                      isDense: true,
                      border: InputBorder.none,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: sending ? null : () => onSend(controller.text),
                  icon:
                      sending
                          ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                          : const Icon(Icons.send_outlined),
                  tooltip: '发送插话',
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
