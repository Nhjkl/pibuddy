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
    return _CodeBlockView(element.textContent);
  }
}

class _CodeBlockView extends StatefulWidget {
  final String code;
  const _CodeBlockView(this.code);

  @override
  State<_CodeBlockView> createState() => _CodeBlockViewState();
}

class _CodeBlockViewState extends State<_CodeBlockView> {
  bool _copied = false;
  Timer? _reset;

  @override
  void dispose() {
    _reset?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Stack(children: [
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: SelectableText(widget.code,
            style: TextStyle(fontSize: 13, height: 1.4, color: cs.onSurface, fontFamily: 'monospace')),
      ),
      Positioned(
        top: 4,
        right: 4,
        child: IconButton(
          tooltip: '复制代码',
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
          icon: Icon(_copied ? Icons.check : Icons.copy, size: 14, color: _copied ? T.success : cs.onSurfaceVariant),
          onPressed: () {
            Clipboard.setData(ClipboardData(text: widget.code));
            _reset?.cancel();
            setState(() => _copied = true);
            _reset = Timer(const Duration(milliseconds: 1200), () {
              if (mounted) setState(() => _copied = false);
            });
          },
        ),
      ),
    ]);
  }
}
