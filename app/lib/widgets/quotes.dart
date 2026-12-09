// 选区引用:长按回答/代码块选中一段 →「引用」→ 输入框上方 chip 区 → 发送时序列化成
// 引用块放在正文前(models.dart serializeQuotes),用户气泡再按引用块渲染成卡片。
// 服务端只当普通文本,零改动。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../chat_controller.dart';
import '../models.dart';
import '../tokens.dart';
import '../util.dart';

/// 「引用」回调:把一段选区文字加入输入框;返回 false = 被拒(超上限)
typedef QuoteCallback = bool Function(String text, String source);

/// 让气泡深处的子树(回答选区工具条 / 代码块选区工具条)都能找到引用入口,
/// 不用把回调沿 Markdown builder 一路传下去
class QuoteScope extends InheritedWidget {
  final QuoteCallback onQuote;
  const QuoteScope({super.key, required this.onQuote, required super.child});

  static QuoteCallback? maybeOf(BuildContext context) => context
      .getInheritedWidgetOfExactType<QuoteScope>()
      ?.onQuote;

  @override
  bool updateShouldNotify(QuoteScope old) => onQuote != old.onQuote;
}

String quoteSourceZh(String source) => source == 'user' ? '用户消息' : '助手回复';

/// chip / 卡片折叠态的标签:第一行非空文字,超长截断
String quotePreview(String text) {
  final first = text
      .split('\n')
      .map((l) => l.trim())
      .firstWhere((l) => l.isNotEmpty, orElse: () => '');
  return first.length > 40 ? '${first.substring(0, 40)}…' : first;
}

/// 代码块 SelectableText 的工具条:原生全选/复制 + 「引用」(在 QuoteScope 内才出现)
Widget codeContextMenu(
  BuildContext context,
  EditableTextState e, {
  required String full,
}) {
  final sel = e.textEditingValue.selection;
  final inside =
      !sel.isCollapsed &&
      sel.textInside(e.textEditingValue.text).trim().isNotEmpty;
  // 工具条建在 Overlay 里,传进来的 context 在 QuoteScope 之外;用 EditableText 自己的 context 取
  final quote = QuoteScope.maybeOf(e.context);
  return AdaptiveTextSelectionToolbar.buttonItems(
    anchors: e.contextMenuAnchors,
    buttonItems: [
      ContextMenuButtonItem(
        label: '全选',
        onPressed: () => e.selectAll(SelectionChangedCause.toolbar),
      ),
      if (inside)
        ContextMenuButtonItem(
          label: '复制选中',
          onPressed: () {
            e.copySelection(SelectionChangedCause.toolbar);
            e.hideToolbar();
            toast(context, '已复制选中', small: true);
          },
        ),
      if (inside && quote != null)
        ContextMenuButtonItem(
          label: '引用',
          onPressed: () {
            final t = sel.textInside(e.textEditingValue.text).trim();
            e.hideToolbar();
            if (quote(t, 'assistant')) {
              toast(context, '已加入输入框,发送时附在正文前', small: true);
            }
          },
        ),
      ContextMenuButtonItem(
        label: '复制全部',
        onPressed: () {
          Clipboard.setData(ClipboardData(text: full));
          e.hideToolbar();
          toast(context, '已复制全部', small: true);
        },
      ),
    ],
  );
}

/// 输入框上方的引用 chip 区(与图片/文件 chip 同一视觉族)
class PendingQuoteStrip extends StatelessWidget {
  final ChatController c;
  const PendingQuoteStrip(this.c, {super.key});

  @override
  Widget build(BuildContext context) {
    if (c.pendingQuotes.isEmpty) return const SizedBox.shrink();
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 2, 2, 6),
      child: SizedBox(
        height: 40,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: c.pendingQuotes.length,
          separatorBuilder: (_, __) => const SizedBox(width: 8),
          itemBuilder: (bc, i) {
            final q = c.pendingQuotes[i];
            return Container(
              key: ValueKey('quote-$i-${q.hashCode}'),
              constraints: const BoxConstraints(maxWidth: 240),
              padding: const EdgeInsets.only(left: 10, right: 2),
              decoration: BoxDecoration(
                color: context.palette.fillSubtle,
                borderRadius: BorderRadius.circular(T.rCard),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 外层也包 Flexible:Row 的非 flex 子项拿到的宽度无上限,
                  // 里面的 Flexible(Text 省略号)就不会生效,长引用会把 ✕ 顶出 chip
                  Flexible(
                    child: InkWell(
                      borderRadius: BorderRadius.circular(T.rCard),
                      onTap: () => showQuotePreview(
                        bc,
                        q,
                        onRemove: () => c.removePendingQuote(i),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.format_quote_rounded,
                            size: 18,
                            color: cs.onSurfaceVariant,
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              quotePreview(q.text),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: T.fsLabel,
                                fontWeight: FontWeight.w600,
                                color: cs.onSurface,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '移除',
                    onPressed: () => c.removePendingQuote(i),
                    iconSize: 18,
                    visualDensity: VisualDensity.compact,
                    color: cs.onSurfaceVariant,
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 点 chip 看全文;截断过的会标注;顺手可移除
Future<void> showQuotePreview(
  BuildContext bc,
  Quote q, {
  required VoidCallback onRemove,
}) {
  return showModalBottomSheet<void>(
    context: bc,
    showDragHandle: true,
    builder: (ctx) {
      final cs = Theme.of(ctx).colorScheme;
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '引用 · ${quoteSourceZh(q.source)}',
                style: TextStyle(
                  fontSize: T.fsLabel,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurface,
                ),
              ),
              if (q.text.length >= quoteMaxLen)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    '过长已截断(保留前 $quoteMaxLen 字)',
                    style: TextStyle(fontSize: T.fsMicro, color: ctx.palette.microInk),
                  ),
                ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 260),
                child: SingleChildScrollView(
                  child: SelectableText(
                    q.text,
                    style: TextStyle(
                      fontSize: T.fsRead,
                      height: 1.45,
                      color: cs.onSurface,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () {
                    Navigator.of(ctx).pop();
                    onRemove();
                  },
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                  label: const Text('移除引用'),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// 用户气泡里的引用卡:折叠 = 标题 + 一行预览,展开 = 全文(与技能 chip 同款)
class QuoteCard extends StatefulWidget {
  final Quote quote;
  const QuoteCard(this.quote, {super.key});

  @override
  State<QuoteCard> createState() => _QuoteCardState();
}

class _QuoteCardState extends State<QuoteCard> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final bright = Theme.of(context).brightness == Brightness.dark;
    final q = widget.quote;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: () => setState(() => _open = !_open),
          borderRadius: BorderRadius.circular(8),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.white.withValues(alpha: 0.28)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.format_quote_rounded,
                      size: 14,
                      color: T.textOnGradient,
                    ),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        '引用 · ${quoteSourceZh(q.source)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: T.fsLabel,
                          fontWeight: FontWeight.w600,
                          color: T.textOnGradient,
                        ),
                      ),
                    ),
                    const SizedBox(width: 5),
                    Icon(
                      _open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                      size: 15,
                      color: T.textOnGradient.withValues(alpha: 0.8),
                    ),
                  ],
                ),
                if (!_open && quotePreview(q.text).isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(
                      quotePreview(q.text),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: T.fsMicro,
                        color: T.textOnGradient.withValues(alpha: 0.85),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (_open)
          Container(
            margin: const EdgeInsets.only(top: 6),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(10),
            ),
            constraints: const BoxConstraints(maxHeight: 280),
            child: SingleChildScrollView(
              child: SelectableText(
                q.text,
                style: TextStyle(
                  fontSize: T.fsMicro + 2,
                  height: 1.45,
                  color: T.textOnGradient.withValues(alpha: 0.9),
                  fontFamily: bright ? null : 'monospace',
                ),
              ),
            ),
          ),
      ],
    );
  }
}
