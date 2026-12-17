// 子代理详情页底部插话输入栏(常驻):待送达提示行 + 输入框/发送。子代理
// 结束后(running=false)转只读:不可输入、发送禁用、提示行隐藏。同 library
// part,纯展示:文本与发送中状态都在详情页 State,这里经 controller 与回调收发
part of 'bubbles.dart';

class ChildSteerBar extends StatelessWidget {
  final int pending; // 子会话待交付插话数:> 0 且在跑时顶部提示行
  final bool sending; // 请求在途:发送键禁用
  final bool running; // 子代理在跑:false = 输入栏只读(不可再插话)
  final TextEditingController controller;
  final ValueChanged<String> onSend; // 点发送:原样上抛,trim 在 State 里做

  const ChildSteerBar({
    super.key,
    required this.pending,
    required this.sending,
    this.running = true,
    required this.controller,
    required this.onSend,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        border: Border(top: BorderSide(color: p.hairline)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (running && pending > 0)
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
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  controller: controller,
                  // readOnly 而非 enabled:false:样式不变灰,文字颜色保持可读
                  readOnly: !running,
                  minLines: 1,
                  maxLines: 4, // 指令可换行,超过 4 行内滚
                  style: TextStyle(
                    fontSize: T.fsRead,
                    height: 1.35,
                    color: cs.onSurface,
                  ),
                  decoration: InputDecoration(
                    hintText: running ? '插话:问进度或补充指示' : '子代理已结束，无法插话',
                    isDense: true,
                    border: InputBorder.none,
                  ),
                ),
              ),
              IconButton(
                onPressed:
                    (sending || !running) ? null : () => onSend(controller.text),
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
    );
  }
}
