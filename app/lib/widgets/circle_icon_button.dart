import 'package:flutter/material.dart';

import '../tokens.dart';

/// 输入卡底行圆钮(新会话 / 附件键)共用骨架:44×44 拇指热区包住 40×40 淡底
/// 正圆,居中图标(onSurfaceVariant);视觉尺寸与热区口径固定,调用方只给
/// 图标 / tooltip / 手势。Tooltip 触发模式默认 manual——长按要留给业务手势
/// (如新会话的长按临时会话),不抢占手势竞技场。
class CircleIconButton extends StatelessWidget {
  final IconData icon;
  final double iconSize;
  final String tooltip;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final TooltipTriggerMode tooltipTriggerMode; // 默认 manual
  final Key? inkKey; // 给 InkResponse 的 key

  const CircleIconButton({
    super.key,
    required this.icon,
    required this.iconSize,
    required this.tooltip,
    required this.onTap,
    this.onLongPress,
    this.tooltipTriggerMode = TooltipTriggerMode.manual,
    this.inkKey,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      triggerMode: tooltipTriggerMode,
      child: Material(
        type: MaterialType.transparency,
        child: InkResponse(
          key: inkKey,
          onTap: onTap,
          onLongPress: onLongPress,
          highlightShape: BoxShape.circle,
          radius: 20,
          child: SizedBox.square(
            dimension: 44,
            child: Center(
              child: Ink(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: context.palette.fillSubtle,
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: Icon(icon, size: iconSize, color: cs.onSurfaceVariant),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
