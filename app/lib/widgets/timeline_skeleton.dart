// 时间轴骨架:面板 / 轨道行 / 节点 / 折叠条 / 折叠正文 / 工具行头与命令结果块
// ——主聊天展开的过程时间轴与子代理详情页共用。
// 库顶层函数(非 extension):不依赖任何 State,context 一律显式传参。
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';

import '../tokens.dart';
import 'code_block.dart';

// 时间轴/气泡卡片的最大宽度:手机全宽,宽屏限 720 避免超长行
double bubbleMax(BuildContext context) =>
    math.min(MediaQuery.sizeOf(context).width - 24, 720.0);

/// 时间轴面板:淡底圆角容器 + AnimatedSize(行内展开/收起时高度平滑过渡)
Widget tlPanel(BuildContext context, Widget child) {
  final cs = Theme.of(context).colorScheme;
  return Container(
    margin: const EdgeInsets.only(bottom: 6),
    padding: const EdgeInsets.fromLTRB(14, 14, 14, 6),
    constraints: BoxConstraints(maxWidth: bubbleMax(context)),
    decoration: BoxDecoration(
      color: cs.surfaceContainer,
      borderRadius: BorderRadius.circular(T.rPanel),
    ),
    child: AnimatedSize(
      duration: T.durBase,
      curve: T.curve,
      alignment: Alignment.topCenter,
      child: child,
    ),
  );
}

/// 节点:彩色淡底圆 + 同色图标(不描边,靠色相区分思考/工具/回复)
Widget tlNode(IconData icon, Color color) {
  return Container(
    width: 22,
    height: 22,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: color.withValues(alpha: 0.14),
    ),
    child: Icon(icon, size: 12, color: color),
  );
}

/// 轨道行:左侧节点圆 + 向下竖线(末行无),右侧内容。
/// 轮次胶囊(筛选模式)由行内容自己带在头部,不在这里占右列
Widget tlRow(
  BuildContext context,
  Widget node,
  Widget content, {
  bool last = false,
}) {
  // 不用 IntrinsicHeight:内部代码块的横向滚动文本在 intrinsic 查询下会按
  // "换行后"的高度虚报(布局实际是不换行横向滚动),导致行被撑高、底部留白。
  // Stack:行高完全由内容自然决定,竖线用 Positioned 拉满剩余高度。
  return Stack(
    children: [
      if (!last)
        Positioned(
          left: 10,
          top: 22,
          bottom: 0,
          width: 2,
          child: ColoredBox(color: context.palette.stroke),
        ),
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          node,
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: last ? 8 : 16),
              child: content,
            ),
          ),
        ],
      ),
    ],
  );
}

/// 折叠条:标题 + 展开箭头,点击切换(思考行/回复行共用)。
/// tag 非空(筛选模式)时跟在箭头后:label+箭头是成组的折叠提示,不拆开
Widget foldBar(
  BuildContext context, {
  required String label,
  required bool open,
  required Color color,
  required VoidCallback onToggle,
  Widget? tag,
}) => InkWell(
  borderRadius: BorderRadius.circular(T.rTiny),
  onTap: onToggle,
  child: Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: T.fsLabel,
            height: 1.3,
            color: color,
            fontWeight: FontWeight.w600,
          ),
        ),
        Icon(
          open ? Icons.expand_less : Icons.expand_more,
          size: 15,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
        if (tag != null) ...[const SizedBox(width: 8), tag],
      ],
    ),
  ),
);

/// 折叠正文:淡色底圆角容器,超高内滚(思考/回复正文共用)
Widget foldBody({required Color color, required Widget child}) => Container(
  width: double.infinity,
  margin: const EdgeInsets.only(top: 6),
  padding: const EdgeInsets.all(12),
  constraints: const BoxConstraints(maxHeight: 260),
  decoration: BoxDecoration(
    color: color,
    borderRadius: BorderRadius.circular(T.rInner),
  ),
  child: SingleChildScrollView(child: child),
);

/// 插话文本卡:淡 primary 底圆角全文展示(不折叠);waiting 为真时行尾
/// 「等送达」小字。主聊天时间轴与子代理详情页共用
Widget steerCard(BuildContext context, String text, {bool waiting = false}) {
  final cs = Theme.of(context).colorScheme;
  return Container(
    width: double.infinity,
    padding: const EdgeInsets.all(10),
    decoration: BoxDecoration(
      color: cs.primary.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(T.rInner),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: SelectableText(
            text,
            style: TextStyle(
              fontSize: T.fsLabel,
              height: 1.45,
              color: cs.onSurface,
            ),
          ),
        ),
        if (waiting) ...[
          const SizedBox(width: 8),
          Text(
            '等送达',
            style: TextStyle(
              fontSize: T.fsMicro,
              height: 1.45,
              color: cs.primary,
            ),
          ),
        ],
      ],
    ),
  );
}

/// 工具行头:单行文本(错误红/正文色)+ 状态尾件 + 可选徽标 + 展开箭头。
/// 主聊天工具行与子代理详情"在跑"行共用;chevron=false 表示不可展开(在跑行)。
/// tag 非空(筛选模式)时插在标题与状态尾件之间:跟状态图标成组贴在行头,
/// 不占右列,工具行展开后代码块不被挤窄
Widget tlToolHead(
  BuildContext context, {
  required String text,
  required bool isError,
  required Widget trailing,
  Widget? hint,
  Widget? badge,
  bool open = false,
  VoidCallback? onTap,
  bool chevron = true,
  bool navigate = false,
  Widget? tag,
}) {
  final cs = Theme.of(context).colorScheme;
  return InkWell(
    borderRadius: BorderRadius.circular(T.rTiny),
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: T.fsLabel,
                height: 1.3,
                fontWeight: FontWeight.w500,
                color: isError ? cs.error : cs.onSurface,
              ),
            ),
          ),
          if (tag != null) ...[
            const SizedBox(width: 6),
            tag,
            const SizedBox(width: 6),
          ],
          // 行尾规模提示(行即入口):在状态尾件左侧,与徽标同样隔 6
          if (hint != null) ...[
            const SizedBox(width: 6),
            hint,
            const SizedBox(width: 6),
          ],
          trailing,
          // 徽标(如图片数):与正文隔开一点,不挤标题
          if (badge != null) ...[const SizedBox(width: 6), badge],
          const SizedBox(width: 4),
          if (chevron)
            Icon(
              navigate
                  ? Icons.chevron_right
                  : (open ? Icons.expand_less : Icons.expand_more),
              size: navigate ? 16 : 15,
              color: cs.onSurfaceVariant,
            ),
        ],
      ),
    ),
  );
}

/// 工具名 → 专属图标:折叠条/时间轴统一,识别不了的回退通用工具图标
IconData toolIcon(String n) {
  final s = n.toLowerCase();
  if (s.contains('bash') ||
      s.contains('shell') ||
      s.contains('terminal') ||
      s.contains('exec')) {
    return Icons.terminal;
  }
  if (s.contains('web') ||
      s.contains('browser') ||
      s.contains('http') ||
      s.contains('url')) {
    return Icons.public;
  }
  if (s.contains('figma') || s.contains('design')) return Icons.design_services;
  if (s.contains('screenshot') ||
      s.contains('image') ||
      s.contains('photo') ||
      s.contains('vision')) {
    return Icons.image_outlined;
  }
  if (s.contains('delegate') || s.contains('agent')) return Icons.groups;
  if (s.contains('edit') || s.contains('patch') || s.contains('modify')) {
    return Icons.edit_outlined;
  }
  if (s.contains('write') || s.contains('save') || s.contains('create')) {
    return Icons.save_outlined;
  }
  if (s.contains('compress')) return Icons.compress;
  if (s.contains('read') || s.contains('view') || s.contains('cat')) {
    return Icons.description_outlined;
  }
  if (s.contains('grep') || s.contains('search') || s == 'rg') {
    return Icons.search;
  }
  if (s == 'fd' ||
      s.contains('find') ||
      s.contains('glob') ||
      s.contains('folder')) {
    return Icons.folder_open;
  }
  return Icons.build_circle_outlined;
}

/// 工具行展开块:命令/参数(外层 Padding(top:6) 由调用方包)
Widget tlCmdBlock(String label, String cmd) => CodeBlockView(
  cmd,
  title: '$label · 命令',
  fontSize: T.fsMicro,
  inlineLines: 3, // 普通展示省略(3行/200字),全屏看完整命令
  inlineChars: 200,
);

/// 工具行展开块:文本结果,出错红字(外层 Padding(top:6) 由调用方包)
Widget tlResultBlock(
  BuildContext context,
  String label,
  String result, {
  bool isError = false,
}) => CodeBlockView(
  result,
  title: '$label · 结果',
  fontSize: T.fsMicro,
  inlineLines: 8, // 普通展示省略(8行/500字),全屏看完整结果
  inlineChars: 500,
  color: isError ? Theme.of(context).colorScheme.error : null,
);

/// 答案气泡 / 中间轮共用的 markdown 底样(标题、表格由调用方按需 copyWith):
/// 主题色全部显式给定,不依赖 fromTheme 的默认色:
/// flutter_markdown 的 Text(richText) 合并 DefaultTextStyle 时,若样式缺失颜色,
/// 切主题动画(AnimatedTheme 300ms 插值)期间会烘出中间态颜色,之后默认样式不再通知,
/// 文字就永久停在中间色(用户可见:切主题后气泡不跟手)。显式色在解析时直接落在 span 上,根治。
MarkdownStyleSheet mdSheet(
  BuildContext context,
  ColorScheme cs, {
  required double fontSize,
  required double codeSize,
  EdgeInsets codePadding = const EdgeInsets.symmetric(
    horizontal: 14,
    vertical: 12,
  ),
}) {
  final p = context.palette;
  return MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
    p: TextStyle(fontSize: fontSize, height: T.lhRead, color: cs.onSurface),
    a: TextStyle(
      color: cs.primary,
      decoration: TextDecoration.underline,
      decorationColor: cs.primary.withValues(alpha: 0.5),
    ),
    code: TextStyle(
      fontSize: codeSize,
      height: 1.4,
      // 行内代码与链接同色会被当成可点;行内代码用正文色 + 代码底色区分
      color: cs.onSurface,
      backgroundColor: cs.onSurface.withValues(alpha: 0.08),
    ),
    codeblockPadding: codePadding,
    codeblockDecoration: BoxDecoration(
      color: p.codeBg,
      borderRadius: BorderRadius.circular(T.rCode),
    ),
    blockquoteDecoration: BoxDecoration(
      border: Border(left: BorderSide(color: p.stroke, width: 3)),
    ),
    listBullet: TextStyle(
      fontSize: fontSize,
      height: T.lhRead,
      color: cs.onSurface,
    ),
  );
}

/// 中间轮文本的 markdown 样式
MarkdownStyleSheet tlSheet(BuildContext context, ColorScheme cs) =>
    mdSheet(
      context,
      cs,
      fontSize: T.fsLabel,
      codeSize: 12,
      codePadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    ).copyWith(
      h2: TextStyle(
        fontSize: 16,
        height: 1.3,
        fontWeight: FontWeight.w600,
        color: cs.onSurface,
      ),
      h2Padding: const EdgeInsets.only(top: 10, bottom: 4),
      h3: TextStyle(
        fontSize: 14.5,
        height: 1.3,
        fontWeight: FontWeight.w600,
        color: cs.onSurface,
      ),
      h3Padding: const EdgeInsets.only(top: 8, bottom: 2),
    );
