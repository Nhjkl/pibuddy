// 输入卡内输入框上方的排队待发横排
part of 'input_bar.dart';

/// 排队待发:不进消息体,轮到开跑才落进气泡;点按撤回,文本放回输入框
class _QueueStrip extends StatelessWidget {
  final ChatController c;
  const _QueueStrip(this.c);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: SizedBox(
        height: 40,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: c.pendingQ.length,
          separatorBuilder: (_, _) => const SizedBox(width: 8),
          itemBuilder: (_, i) {
            // 引用块 / skill 前缀不进标签,只留正文
            final q = queueLabel(c.pendingQ[i]);
            final r = BorderRadius.circular(T.rChip);
            return Material(
              color: context.palette.fillHover,
              borderRadius: r,
              child: InkWell(
                borderRadius: r,
                onTap: () => c.unqueue(i), // 点按撤回,文本放回输入框
                child: SizedBox(
                  height: 40,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.hourglass_top,
                          size: 13,
                          color: cs.onSurfaceVariant,
                        ),
                        const SizedBox(width: 5),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 170),
                          child: Text(
                            q.length > 24
                                ? '排队${i + 1}: ${q.substring(0, 24)}…'
                                : '排队${i + 1}: $q',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: T.fsMicro,
                              height: 1.2,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(Icons.close, size: 13, color: cs.onSurfaceVariant),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
