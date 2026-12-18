import 'package:flutter/material.dart';

import '../tokens.dart';

// ---------------- 设置页(各子页共用的原子部件) ----------------

/// 分组标题:小号、略加字距、弱化色;统一承载组间垂直节奏
Widget settingsSection(BuildContext context, String t, {bool first = false}) =>
    Padding(
      padding: EdgeInsets.fromLTRB(4, first ? 2 : 20, 4, 8),
      child: Text(
        t,
        style: TextStyle(
          fontSize: T.fsMicro,
          height: 1.3,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.8,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );

/// 分组卡片:用 Material 承载淡底,确保子行 InkWell 水波纹与圆角裁切正常显示
Widget settingsCard(
  BuildContext context,
  Widget child, {
  EdgeInsetsGeometry padding = const EdgeInsets.symmetric(
    horizontal: 12,
    vertical: 4,
  ),
}) => Material(
  color: context.palette.fillSubtle,
  borderRadius: BorderRadius.circular(T.rPanel),
  clipBehavior: Clip.antiAlias,
  child: Padding(padding: padding, child: child),
);

Widget settingsHairline(BuildContext context, {double indent = 0}) => Divider(
  height: 1,
  thickness: 1,
  indent: indent,
  color: context.palette.hairline,
);

/// 统一图标盒:传 [color] 时走淡彩底,省略时走中性低饱和灰底(只读/次级入口降级用)
Widget settingsIconBox(
  BuildContext context,
  IconData icon, {
  Color? color,
  double size = 34,
  double iconSize = 18,
}) {
  final cs = Theme.of(context).colorScheme;
  final fg = color ?? cs.onSurfaceVariant;
  final bg = color != null
      ? color.withValues(alpha: 0.13)
      : cs.onSurfaceVariant.withValues(alpha: 0.11);
  return Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: bg,
      borderRadius: BorderRadius.circular(size > 34 ? T.rCard : T.rInner),
    ),
    child: Icon(icon, size: iconSize, color: fg),
  );
}

/// 轻状态胶囊(如「使用中」「2 条」「已添加 1 个」)
Widget settingsStatusPill(
  BuildContext context,
  String label, {
  required Color color,
  required Color bg,
}) => Container(
  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
  decoration: BoxDecoration(
    color: bg,
    borderRadius: BorderRadius.circular(T.rChip),
  ),
  child: Text(
    label,
    style: TextStyle(
      fontSize: T.fsMicro,
      height: 1.25,
      fontWeight: FontWeight.w600,
      color: color,
      fontFeatures: const [FontFeature.tabularFigures()],
    ),
  ),
);

/// 设置行左段:标题/副标题两行(settingsEntryRow / settingsSwitchRow / 外观行共用)
Expanded settingsLead(String title, String subtitle, ColorScheme cs) =>
    Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: T.fsBody,
              height: 1.3,
              fontWeight: FontWeight.w600,
              color: cs.onSurface,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: T.fsMicro,
              height: 1.3,
              color: cs.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );

/// 入口行:统一 34px 图标盒 + 标题/副标题 + 可选右侧摘要 + 箭头
Widget settingsEntryRow(
  BuildContext context, {
  required IconData icon,
  Color? color,
  required String title,
  required String subtitle,
  Widget? trailing,
  required VoidCallback onTap,
}) {
  final cs = Theme.of(context).colorScheme;
  return InkWell(
    borderRadius: BorderRadius.circular(T.rInner),
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
      child: Row(
        children: [
          settingsIconBox(context, icon, color: color),
          const SizedBox(width: 12),
          settingsLead(title, subtitle, cs),
          if (trailing != null) ...[const SizedBox(width: 8), trailing],
          const SizedBox(width: 4),
          Icon(
            Icons.chevron_right_rounded,
            size: 18,
            color: cs.onSurfaceVariant,
          ),
        ],
      ),
    ),
  );
}

/// 开关行:复用与 [settingsEntryRow] 一致的图标盒与文字基线,整行可点切换
Widget settingsSwitchRow(
  BuildContext context, {
  required IconData icon,
  Color? color,
  required String title,
  required String subtitle,
  required bool value,
  required ValueChanged<bool> onChanged,
}) {
  final cs = Theme.of(context).colorScheme;
  return InkWell(
    borderRadius: BorderRadius.circular(T.rInner),
    onTap: () => onChanged(!value),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
      child: Row(
        children: [
          settingsIconBox(context, icon, color: color),
          const SizedBox(width: 12),
          settingsLead(title, subtitle, cs),
          const SizedBox(width: 8),
          SizedBox(
            height: 28,
            child: FittedBox(
              fit: BoxFit.contain,
              child: Switch(value: value, onChanged: onChanged),
            ),
          ),
        ],
      ),
    ),
  );
}

Widget settingsFooter(BuildContext context, String text) => Center(
  child: Text(
    text,
    textAlign: TextAlign.center,
    style: TextStyle(
      color: Theme.of(context).colorScheme.onSurfaceVariant
          .withValues(alpha: 0.72),
      fontSize: T.fsMicro,
      height: 1.4,
    ),
  ),
);
