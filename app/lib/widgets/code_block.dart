import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:markdown/markdown.dart' as md;

import '../tokens.dart';
import '../util.dart';

// ---------------- markdown code block with copy ----------------

class CodeBlockBuilder extends MarkdownElementBuilder {
  @override
  bool isBlockElement() => true;

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    return CodeBlockView(element.textContent);
  }
}

/// 通用代码块:完整内容不丢失 · 等宽 · 横向滚动 · 复制/全屏用全文
/// inlineLines/inlineChars:行内展示省略(先按行截,再按字数截;全屏与复制仍是完整内容);null = 不省略
class CodeBlockView extends StatefulWidget {
  final String code;
  final String title; // 全屏页标题
  final double fontSize;
  final double? maxHeight; // 行内最大高度,超出内部滚动;null = 不限
  final int? inlineLines;
  final int? inlineChars;
  final Color? color; // 文本色(如错误红)
  const CodeBlockView(
    this.code, {
    super.key,
    this.title = '代码',
    this.fontSize = 13,
    this.maxHeight,
    this.inlineLines,
    this.inlineChars,
    this.color,
  });

  @override
  State<CodeBlockView> createState() => _CodeBlockViewState();
}

class _CodeBlockViewState extends State<CodeBlockView> {
  bool _copied = false;
  Timer? _reset;
  ScrollController? _vScroll;

  @override
  void initState() {
    super.initState();
    if (widget.maxHeight != null) _vScroll = ScrollController();
  }

  @override
  void dispose() {
    _reset?.cancel();
    _vScroll?.dispose();
    super.dispose();
  }

  void _copy() {
    Clipboard.setData(ClipboardData(text: widget.code));
    _reset?.cancel();
    setState(() => _copied = true);
    _reset = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  void _fullscreen() {
    Navigator.of(context).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) =>
            FullScreenCodePage(title: widget.title, code: widget.code),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    // 省略策略:先按行数截(多行日志的行高才是占屏大头),再按字数截(长单行);
    // 全屏与复制始终用完整 code
    var shown = widget.code;
    if (widget.inlineLines != null || widget.inlineChars != null) {
      final lines = widget.code.split('\n');
      var cut = false;
      if (widget.inlineLines != null && lines.length > widget.inlineLines!) {
        lines.removeRange(widget.inlineLines!, lines.length);
        cut = true;
      }
      var s = lines.join('\n');
      if (widget.inlineChars != null && s.length > widget.inlineChars!) {
        s = s.substring(0, widget.inlineChars!);
        cut = true;
      }
      if (cut) shown = s;
    }
    final truncated = shown.length < widget.code.length;
    final omittedLines = truncated
        ? '\n'.allMatches(widget.code).length +
              1 -
              ('\n'.allMatches(shown).length + 1)
        : 0;
    Widget content = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.fromLTRB(12, 10, 40, truncated ? 2 : 10),
      child: SelectableText(
        shown,
        style: TextStyle(
          fontSize: widget.fontSize,
          height: 1.4,
          color: widget.color ?? cs.onSurface,
          fontFamily: 'monospace',
        ),
      ),
    );
    if (!truncated && widget.maxHeight != null) {
      content = Scrollbar(
        controller: _vScroll,
        child: SingleChildScrollView(controller: _vScroll, child: content),
      );
    }
    if (truncated) {
      // 省略脚注:点它即全屏看完整内容(比右上角小图标更大更好点)
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          content,
          InkWell(
            onTap: _fullscreen,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Row(
                children: [
                  Icon(
                    Icons.more_horiz_rounded,
                    size: 14,
                    color: cs.onSurfaceVariant,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    omittedLines > 0
                        ? '已省略 $omittedLines 行 · 全屏查看完整'
                        : '已省略 · 全文 ${fmtNum(widget.code.length)} 字 · 全屏查看',
                    style: TextStyle(
                      fontSize: T.fsMicro,
                      height: 1.3,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    }
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: context.palette.codeBg,
        borderRadius: BorderRadius.circular(T.rCode),
      ),
      constraints: BoxConstraints(
        maxHeight: widget.maxHeight ?? double.infinity,
      ),
      child: Stack(
        children: [
          content,
          Positioned(
            top: 0,
            right: 0,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: '全屏查看',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 28,
                    minHeight: 28,
                  ),
                  icon: Icon(
                    Icons.open_in_full_rounded,
                    size: 15,
                    color: cs.onSurfaceVariant,
                  ),
                  onPressed: _fullscreen,
                ),
                IconButton(
                  tooltip: '复制',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 28,
                    minHeight: 28,
                  ),
                  // 复制成功:图标交叉淡入为勾号
                  icon: AnimatedSwitcher(
                    duration: T.durFast,
                    transitionBuilder: (child, anim) => ScaleTransition(
                      scale: Tween(begin: 0.6, end: 1.0).animate(anim),
                      child: FadeTransition(opacity: anim, child: child),
                    ),
                    child: Icon(
                      _copied
                          ? Icons.check_rounded
                          : Icons.content_copy_rounded,
                      key: ValueKey(_copied),
                      size: 14,
                      color: _copied
                          ? context.palette.success
                          : cs.onSurfaceVariant,
                    ),
                  ),
                  onPressed: _copy,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 全屏代码页:纵向滚动 · 可切换自动换行 · 复制全部
class FullScreenCodePage extends StatefulWidget {
  final String title;
  final String code;
  const FullScreenCodePage({
    super.key,
    required this.title,
    required this.code,
  });

  @override
  State<FullScreenCodePage> createState() => _FullScreenCodePageState();
}

class _FullScreenCodePageState extends State<FullScreenCodePage> {
  bool _wrap = false;
  bool _copied = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final mono = TextStyle(
      fontSize: 13,
      height: 1.45,
      color: cs.onSurface,
      fontFamily: 'monospace',
    );
    Widget body = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(16, 12, 24, 24),
      child: SelectableText(widget.code, style: mono),
    );
    if (!_wrap) {
      body = Scrollbar(child: SingleChildScrollView(child: body));
    } else {
      body = SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        child: SelectableText(widget.code, style: mono),
      );
    }
    final codeBg = context.palette.codeBg;
    return Scaffold(
      backgroundColor: codeBg,
      appBar: AppBar(
        backgroundColor: codeBg,
        title: Text(widget.title),
        actions: [
          IconButton(
            tooltip: _wrap ? '取消自动换行' : '自动换行',
            icon: Icon(
              Icons.wrap_text_rounded,
              color: _wrap ? cs.primary : cs.onSurfaceVariant,
            ),
            onPressed: () => setState(() => _wrap = !_wrap),
          ),
          IconButton(
            tooltip: '复制全部',
            icon: Icon(
              _copied ? Icons.check_rounded : Icons.content_copy_rounded,
              color: _copied ? context.palette.success : cs.onSurfaceVariant,
            ),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: widget.code));
              setState(() => _copied = true);
              Timer(const Duration(milliseconds: 1200), () {
                if (mounted) setState(() => _copied = false);
              });
            },
          ),
          const SizedBox(width: 6),
        ],
      ),
      body: SafeArea(child: body),
    );
  }
}
