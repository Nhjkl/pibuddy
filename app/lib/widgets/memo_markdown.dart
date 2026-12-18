// Markdown 正文的共享渲染与交互件:答案气泡、中间轮时间轴、子代理详情页共用。
// MemoMarkdown 负责内容不变的复用渲染,openLink/copyText 是正文链接与
// 长按复制的统一入口。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:url_launcher/url_launcher.dart';

import '../util.dart';
import 'code_block.dart';

/// 已完成轮次的 markdown 缓存:内容不变时复用同一 MarkdownBody 实例。
/// 父级每条 SSE 通知都重建,但返回同一实例时 Flutter 按“相同 widget 短路”直接跳过
/// 整个子树,不再重复解析 markdown;流式中的轮次 data 每次都变,缓存自然失效重建。
/// 按 data + 亮度 + 样式表三重判新旧:切主题 AnimatedTheme 插值中途可能先烘出中间态,
/// 只按亮度判断会漏掉插值期间的第二次刷新;把 sheet 也纳入比较,主题色变化即重建。
class MemoMarkdown extends StatefulWidget {
  final String data;
  final MarkdownStyleSheet sheet;
  final void Function(String? href)? onTapLink;

  /// 自定义元素 builder;null = 默认挂 CodeBlockBuilder(pre 块变成代码块组件)。
  /// 要 flutter_markdown 默认的裸渲染(如详情页结果区)传 const {}
  final Map<String, MarkdownElementBuilder>? builders;
  const MemoMarkdown({
    super.key,
    required this.data,
    required this.sheet,
    this.onTapLink,
    this.builders,
  });

  @override
  State<MemoMarkdown> createState() => MemoMarkdownState();
}

class MemoMarkdownState extends State<MemoMarkdown> {
  String? _data;
  Brightness? _brightness;
  MarkdownStyleSheet? _sheet;
  Widget? _cached;

  @override
  Widget build(BuildContext context) {
    final b = Theme.of(context).brightness;
    if (_cached == null ||
        widget.data != _data ||
        b != _brightness ||
        widget.sheet != _sheet) {
      _data = widget.data;
      _brightness = b;
      _sheet = widget.sheet;
      // 正文样式显式绑到 DefaultTextStyle(主题 bodyMedium 为底、叠上 p 的字号/行高/色),
      // 绕过框架在 AnimatedTheme 插值/零时长下 DefaultTextStyle 更新通知不传播的边界
      // (否则 Text.rich 根样式停在旧主题色)。
      final base = (Theme.of(context).textTheme.bodyMedium ?? const TextStyle())
          .merge(widget.sheet.p ?? const TextStyle());
      _cached = DefaultTextStyle(
        style: base,
        child: MarkdownBody(
          data: widget.data,
          // selectable 会抢占长按弹系统选择菜单;这里关掉,交给外层气泡的长按操作菜单
          // (复制全文 / 重新生成)。需要选词复制的场景用菜单里的“复制全文”。
          selectable: false,
          onTapLink: (_, href, _) => widget.onTapLink?.call(href),
          builders: widget.builders ?? {'pre': CodeBlockBuilder()},
          styleSheet: widget.sheet,
        ),
      );
    }
    return _cached!;
  }
}

/// 打开正文里的链接:解析不了/打不开时提示,能打开就走系统外部浏览器
void openLink(BuildContext context, String? href) async {
  if (href == null) return;
  final u = Uri.tryParse(href);
  if (u == null || !u.hasScheme || !await canLaunchUrl(u)) {
    if (context.mounted) {
      toast(context, '无法打开链接: $href', error: true, small: true);
    }
    return;
  }
  await launchUrl(u, mode: LaunchMode.externalApplication);
}

void copyText(BuildContext context, String text) {
  Clipboard.setData(ClipboardData(text: text));
  toast(context, '已复制');
}
