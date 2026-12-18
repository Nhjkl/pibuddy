import 'package:flutter/material.dart';

import '../tokens.dart';

/// 横滑 chip 条的公共外壳:固定高 40 的水平 ListView,chip 间隔 8。
/// 待发文件 / 引用 / 排队三条共用;各处只有「条与上方内容的间距」不同,用 padding
/// 表达(默认 (2,2,2,6) = 输入卡上方留白;排队条贴着输入框,传 EdgeInsets.only(top: 8))。
/// 「没有内容时整条不渲染」的判断留在调用方,外壳不做空态。
class ChipStrip extends StatelessWidget {
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final EdgeInsets padding;
  const ChipStrip({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    this.padding = const EdgeInsets.fromLTRB(2, 2, 2, 6),
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: SizedBox(
        height: 40,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: itemCount,
          separatorBuilder: (_, _) => const SizedBox(width: 8),
          itemBuilder: itemBuilder,
        ),
      ),
    );
  }
}

/// 「图标 + 内容 + 可选移除钮」的浅底胶囊(chipDeco),附件 / 引用 chip 共用视觉。
/// 当前约束:
/// - maxWidth 由调用方传(文件 260 / 引用 240),超长靠内容里的省略号截断;
/// - 热区:有 onTap 时整个「图标+内容」都可在点(引用 chip 点按弹预览),
///   无 onTap 时只有右侧移除 IconButton 可点(文件 chip 即如此);
///   移除钮是独立 IconButton(tooltip「移除」、iconSize 18、compact 视觉密度),
///   热区比 18px 图标大,chip 右缘 padding 只留 2 就是给这个钮让位。
/// - InkWell 外面还要再包一层 Flexible:Row 的非 flex 子项拿到的宽度约束无上限,
///   内层 Flexible(child 省略号)不会生效,长文字会把 ✕ 顶出 chip。
class PendingChip extends StatelessWidget {
  final IconData icon;
  final Widget child;
  final VoidCallback? onRemove;
  final VoidCallback? onTap;
  final double maxWidth;
  final Key? chipKey; // 挂在 Container 上:测试/调试按 chip 本体找,而不是整条
  const PendingChip({
    super.key,
    required this.icon,
    required this.child,
    required this.maxWidth,
    this.onRemove,
    this.onTap,
    this.chipKey,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      key: chipKey,
      constraints: BoxConstraints(maxWidth: maxWidth),
      padding: const EdgeInsets.only(left: 10, right: 2),
      decoration: chipDeco(context),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (onTap != null)
            Flexible(
              child: InkWell(
                borderRadius: BorderRadius.circular(T.rCard),
                onTap: onTap,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 18, color: cs.onSurfaceVariant),
                    const SizedBox(width: 8),
                    Flexible(child: child),
                  ],
                ),
              ),
            )
          else ...[
            Icon(icon, size: 18, color: cs.onSurfaceVariant),
            const SizedBox(width: 8),
            Flexible(child: child),
          ],
          if (onRemove != null)
            IconButton(
              tooltip: '移除',
              onPressed: onRemove,
              iconSize: 18,
              visualDensity: VisualDensity.compact,
              color: cs.onSurfaceVariant,
              icon: const Icon(Icons.close_rounded),
            ),
        ],
      ),
    );
  }
}

/// 深色渐变底上的通用「玻璃片」外壳:白玻璃标题条 + 可展开的黑玻璃正文。
/// 引用卡(quotes.dart 的 QuoteCard)与气泡技能片(bubbles 库 answer_block.dart 的
/// _SkillChip)共用;放 chip_strip.dart 与 ChipStrip/PendingChip 同为 chip 家族共享件,
/// 两个使用方都已 import 本文件。
Widget gradientChipShell({
  required bool open,
  required VoidCallback onToggle,
  required Widget header,
  Widget? body,
}) => Column(
  crossAxisAlignment: CrossAxisAlignment.stretch,
  children: [
    InkWell(
      onTap: onToggle,
      borderRadius: BorderRadius.circular(T.rTiny),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(T.rTiny),
          border: Border.all(color: Colors.white.withValues(alpha: 0.28)),
        ),
        child: header,
      ),
    ),
    if (body != null && open)
      Container(
        margin: const EdgeInsets.only(top: 6),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.18),
          borderRadius: BorderRadius.circular(10),
        ),
        constraints: const BoxConstraints(maxHeight: 280),
        child: SingleChildScrollView(child: body),
      ),
  ],
);
