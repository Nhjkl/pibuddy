// 输入卡内输入框上方的插话条(忙时显示):快捷 chip 直发固定文本 +
// 待送达计数 + 有草稿时的一键「插话发送」。样式对齐子代理详情页 ChildSteerBar
part of 'input_bar.dart';

/// 主会话插话条:点 chip 即插话(不动输入框草稿);输入框有内容时另有
/// 「插话发送」按钮,走 send(steer) 的完整语义(文本+附件+引用+skill 一起发)。
/// 草稿监听挂 input(controller 自身)+ 门面(pendingImages 等集合变化经 _notify)
class _SteerStrip extends StatelessWidget {
  final ChatController c;
  const _SteerStrip(this.c);

  /// 快捷 chip:点按即发固定文本(「进度?」问进度;「继续」是问停后的手动兜底)
  static const quickChips = <String>['进度?', '继续'];

  /// 输入区是否攒了待发内容(文本/图片/文件/skill tag 任一;引用块跟随文本等出现,不单算)
  bool _hasDraft() =>
      c.input.text.trim().isNotEmpty ||
      c.pendingImages.isNotEmpty ||
      c.pendingFiles.isNotEmpty ||
      c.selectedSkill != null;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: ListenableBuilder(
        listenable: Listenable.merge([c.input, c]),
        builder: (context, _) {
          final cs = Theme.of(context).colorScheme;
          return Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final label in quickChips)
                ActionChip(
                  label: Text(
                    label,
                    style: TextStyle(
                      fontSize: T.fsLabel,
                      height: 1.2,
                      color: cs.onSurface,
                    ),
                  ),
                  onPressed: () => c.quickSteer(label),
                ),
              if (c.steerPending > 0)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.hourglass_top,
                      size: 13,
                      color: cs.onSurfaceVariant,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      '${c.steerPending} 条插话待送达',
                      style: TextStyle(
                        fontSize: T.fsMicro,
                        height: 1.2,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              if (_hasDraft())
                TextButton.icon(
                  onPressed: () => c.send(steer: true),
                  icon: const Icon(Icons.bolt_rounded, size: 16),
                  label: const Text('插话发送'),
                  style: TextButton.styleFrom(
                    foregroundColor: cs.tertiary,
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
