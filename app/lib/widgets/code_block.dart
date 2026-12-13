import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:markdown/markdown.dart' as md;

import '../tokens.dart';
import '../util.dart';
import 'syntax.dart';
import 'quotes.dart';

// ---------------- markdown code block with copy ----------------

class CodeBlockBuilder extends MarkdownElementBuilder {
  @override
  bool isBlockElement() => true;

  /// 绕过 flutter_markdown 的 inline 栈 bug:消息以代码块开头时,
  /// visitText 默认返回 null → inline(pre).children 为空 → _addAnonymousBlockIfNeeded
  /// 不清理 _inlines → build 末尾 assert(_inlines.isEmpty) 炸成 ErrorWidget。
  /// 返回一个空占位 widget 让 children 非空即可(真实内容由 visitElementAfterWithContext 渲染)。
  @override
  Widget? visitText(md.Text text, TextStyle? preferredStyle) =>
      const SizedBox.shrink();

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    // ```dart → <code class="language-dart">;语言标签显示在代码块顶部
    String? lang;
    for (final child in element.children ?? const <md.Node>[]) {
      if (child is md.Element && child.tag == 'code') {
        final cls = child.attributes['class'] ?? '';
        final m = RegExp(r'language-(\w+)').firstMatch(cls);
        if (m != null) lang = m.group(1);
      }
    }
    return CodeBlockView(element.textContent, language: lang);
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
  final String? language; // markdown 代码块语言(```dart);有则显示顶部标签条
  const CodeBlockView(
    this.code, {
    super.key,
    this.title = '代码',
    this.fontSize = 13,
    this.maxHeight,
    this.inlineLines,
    this.inlineChars,
    this.color,
    this.language,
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
        builder: (_) => FullScreenCodePage(
          title: widget.language ?? widget.title,
          code: widget.code,
          language: widget.language,
          // 从气泡里进来时把「引用」入口带过去(全屏页在路由外,拿不到气泡的 scope)
          onQuote: QuoteScope.maybeOf(context),
        ),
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
    TextStyle mono() => TextStyle(
      fontSize: widget.fontSize,
      height: 1.4,
      color: widget.color ?? cs.onSurface,
      fontFamily: 'monospace',
    );
    Widget content = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.fromLTRB(12, 10, 40, truncated ? 2 : 10),
      child: SelectableText.rich(
        codeSpan(context, shown, widget.language, base: mono()),
        style: mono(),
        contextMenuBuilder: (ctx, e) =>
            codeContextMenu(ctx, e, full: widget.code),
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
                        : '已省略 · 全文 ${fmtTok(widget.code.length)} 字 · 全屏查看',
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
    final card = _CodeCard(
      content: content,
      language: widget.language,
      maxHeight: widget.maxHeight,
      expandBtn: _expandBtn(cs),
      copyBtn: _copyBtn(cs),
    );
    // 退出答案卡的 SelectionArea:代码块保留自己的 SelectableText 选区 + 横向拖动
    // 滚动(不被外层选区接管),工具条单独加「引用」
    return SelectionContainer.disabled(child: card);
  }

  Widget _expandBtn(ColorScheme cs) => IconButton(
    tooltip: '全屏查看',
    visualDensity: VisualDensity.compact,
    padding: EdgeInsets.zero,
    constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
    icon: Icon(
      Icons.open_in_full_rounded,
      size: 15,
      color: cs.onSurfaceVariant,
    ),
    onPressed: _fullscreen,
  );

  Widget _copyBtn(ColorScheme cs) => IconButton(
    tooltip: '复制',
    visualDensity: VisualDensity.compact,
    padding: EdgeInsets.zero,
    constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
    // 复制成功:图标交叉淡入为勾号
    icon: AnimatedSwitcher(
      duration: T.durFast,
      transitionBuilder: (child, anim) => ScaleTransition(
        scale: Tween(begin: 0.6, end: 1.0).animate(anim),
        child: FadeTransition(opacity: anim, child: child),
      ),
      child: Icon(
        _copied ? Icons.check_rounded : Icons.content_copy_rounded,
        key: ValueKey(_copied),
        size: 14,
        color: _copied ? context.palette.success : cs.onSurfaceVariant,
      ),
    ),
    onPressed: _copy,
  );
}

/// 代码卡片外壳:语言标签条(markdown 带语言的代码块才有)+ 内容区;
/// 全屏 / 复制按钮由 _CodeBlockViewState 构建后传入(复制成功的交叉淡入与计时器归它管)
class _CodeCard extends StatelessWidget {
  final Widget content; // 代码正文(已含省略脚注 / 纵向滚动条)
  final String? language; // 语言标签;null = 无标签条,按钮浮动在右上角
  final double? maxHeight; // 限高;null = 不限
  final Widget expandBtn;
  final Widget copyBtn;
  const _CodeCard({
    required this.content,
    required this.language,
    required this.maxHeight,
    required this.expandBtn,
    required this.copyBtn,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: context.palette.codeBg,
        borderRadius: BorderRadius.circular(T.rCode),
      ),
      constraints: BoxConstraints(maxHeight: maxHeight ?? double.infinity),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 语言标签条:markdown 带语言的代码块才有;工具结果等无语言保持纯净
          if (language != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 4, 0),
              child: Row(
                children: [
                  Icon(
                    Icons.code_rounded,
                    size: 13,
                    color: cs.onSurfaceVariant,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    language!,
                    style: TextStyle(
                      fontSize: T.fsMicro,
                      height: 1.3,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.4,
                      color: cs.onSurfaceVariant,
                      fontFamily: 'monospace',
                    ),
                  ),
                  const Spacer(),
                  expandBtn,
                  copyBtn,
                ],
              ),
            ),
          Expanded(
            flex: 0,
            child: Stack(
              children: [
                content,
                // 无语言时保留右上角浮动按钮
                if (language == null)
                  Positioned(
                    top: 0,
                    right: 0,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [expandBtn, copyBtn],
                    ),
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
  final String? language; // 语法高亮用(B4)
  final QuoteCallback? onQuote; // 选区工具条「引用」;null = 不提供
  const FullScreenCodePage({
    super.key,
    required this.title,
    required this.code,
    this.language,
    this.onQuote,
  });

  @override
  State<FullScreenCodePage> createState() => _FullScreenCodePageState();
}

class _FullScreenCodePageState extends State<FullScreenCodePage> {
  bool _wrap = false;
  bool _copied = false;
  bool _lineNumbers = false;

  Widget _menu(BuildContext ctx, EditableTextState e) =>
      codeContextMenu(ctx, e, full: widget.code);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final mono = TextStyle(
      fontSize: 13,
      height: 1.45,
      color: cs.onSurface,
      fontFamily: 'monospace',
    );
    // 行号:与代码同字高等宽,右侧留白分隔;行号列淡色不抢阅读
    // B4:全屏页同样按语言高亮
    Widget codeText = SelectableText.rich(
      codeSpan(context, widget.code, widget.language, base: mono),
      style: mono,
      contextMenuBuilder: _menu,
    );
    if (_lineNumbers) {
      final lines = widget.code.split('\n');
      final gutterW = lines.length.toString().length * 8.0 + 16;
      codeText = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: gutterW,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (var i = 1; i <= lines.length; i++)
                  Text(
                    '$i',
                    style: mono.copyWith(
                      color: cs.onSurfaceVariant.withValues(alpha: 0.45),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          // 换行模式下行号会与折行错位,此时禁用(见开关)
          SelectableText.rich(
            codeSpan(context, widget.code, widget.language, base: mono),
            style: mono,
            contextMenuBuilder: _menu,
          ),
        ],
      );
    }
    Widget body = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(16, 12, 24, 24),
      child: codeText,
    );
    if (!_wrap) {
      body = Scrollbar(child: SingleChildScrollView(child: body));
    } else {
      body = SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        child: SelectableText.rich(
          codeSpan(context, widget.code, widget.language, base: mono),
          style: mono,
          contextMenuBuilder: _menu,
        ),
      );
    }
    final codeBg = context.palette.codeBg;
    final page = Scaffold(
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
            onPressed: () => setState(() {
              _wrap = !_wrap;
              if (_wrap) _lineNumbers = false; // 折行时行号对不齐,自动关
            }),
          ),
          IconButton(
            tooltip: _lineNumbers ? '隐藏行号' : '显示行号',
            icon: Icon(
              Icons.format_list_numbered_rounded,
              color: _lineNumbers ? cs.primary : cs.onSurfaceVariant,
            ),
            onPressed: _wrap
                ? null // 折行模式下行号无意义,禁用
                : () => setState(() => _lineNumbers = !_lineNumbers),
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
    final onQuote = widget.onQuote;
    if (onQuote == null) return page;
    return QuoteScope(onQuote: onQuote, child: page);
  }
}
