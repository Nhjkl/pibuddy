import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:markdown/markdown.dart' as md;

import '../tokens.dart';

// ---------------- markdown code block with copy ----------------

class CodeBlockBuilder extends MarkdownElementBuilder {
  @override
  bool isBlockElement() => true;

  @override
  Widget? visitElementAfterWithContext(BuildContext context, md.Element element, TextStyle? preferredStyle, TextStyle? parentStyle) {
    return CodeBlockView(element.textContent);
  }
}

/// 通用代码块:完整内容(不裁剪)· 等宽 · 横向滚动 · 复制 · 全屏查看
/// markdown 代码块与工具行(命令/结果)共用。
class CodeBlockView extends StatefulWidget {
  final String code;
  final String title; // 全屏页标题
  final double fontSize;
  final double? maxHeight; // 行内最大高度,超出内部滚动;null = 不限
  final Color? color; // 文本色(如错误红)
  const CodeBlockView(
    this.code, {
    super.key,
    this.title = '代码',
    this.fontSize = 13,
    this.maxHeight,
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
        builder: (_) => FullScreenCodePage(title: widget.title, code: widget.code),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    Widget content = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(12, 10, 40, 10),
      child: SelectableText(
        widget.code,
        style: TextStyle(
          fontSize: widget.fontSize,
          height: 1.4,
          color: widget.color ?? cs.onSurface,
          fontFamily: 'monospace',
        ),
      ),
    );
    if (widget.maxHeight != null) {
      content = Scrollbar(
        controller: _vScroll,
        child: SingleChildScrollView(controller: _vScroll, child: content),
      );
    }
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: T.codeBg,
        borderRadius: BorderRadius.circular(T.rCode),
      ),
      constraints: BoxConstraints(maxHeight: widget.maxHeight ?? double.infinity),
      child: Stack(children: [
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
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                icon: Icon(Icons.fullscreen, size: 15, color: cs.onSurfaceVariant),
                onPressed: _fullscreen,
              ),
              IconButton(
                tooltip: '复制',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                icon: Icon(
                  _copied ? Icons.check : Icons.copy,
                  size: 14,
                  color: _copied ? T.success : cs.onSurfaceVariant,
                ),
                onPressed: _copy,
              ),
            ],
          ),
        ),
      ]),
    );
  }
}

/// 全屏代码页:纵向滚动 · 可切换自动换行 · 复制全部
class FullScreenCodePage extends StatefulWidget {
  final String title;
  final String code;
  const FullScreenCodePage({super.key, required this.title, required this.code});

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
    return Scaffold(
      backgroundColor: T.codeBg,
      appBar: AppBar(
        backgroundColor: T.codeBg,
        title: Text(
          widget.title,
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
        actions: [
          IconButton(
            tooltip: _wrap ? '取消自动换行' : '自动换行',
            icon: Icon(
              Icons.wrap_text,
              color: _wrap ? cs.primary : cs.onSurfaceVariant,
            ),
            onPressed: () => setState(() => _wrap = !_wrap),
          ),
          IconButton(
            tooltip: '复制全部',
            icon: Icon(_copied ? Icons.check : Icons.copy, color: _copied ? T.success : cs.onSurfaceVariant),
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
