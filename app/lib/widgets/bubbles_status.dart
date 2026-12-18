// 气泡行尾状态尾巴:running 转圈 / failed 叉 / idle 调用方自定义,时间轴三处行共用
part of 'bubbles.dart';

/// 行尾状态三态:running → 14×14 转圈(strokeWidth 2);failed → 15px 叉
/// (cs.error);否则 idle 非空用它(如 ask 行的「已取消」灰字,自动应答徽章
/// 之类覆盖逻辑仍可在外面重写),再否则 14px 勾(palette.success)。
/// 转圈 / 勾 / 叉的字面值只在此出现一处。
class _StatusTrailing extends StatelessWidget {
  final bool running;
  final bool failed;
  final Widget? idle;
  const _StatusTrailing({
    required this.running,
    this.failed = false,
    this.idle,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (running) {
      return const SizedBox(
        width: 14,
        height: 14,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    if (failed) {
      return Icon(Icons.close, size: 15, color: cs.error);
    }
    if (idle != null) return idle!;
    return Icon(Icons.check, size: 14, color: context.palette.success);
  }
}
