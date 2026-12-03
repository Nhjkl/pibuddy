import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:url_launcher/url_launcher.dart';

import '../chat_controller.dart';
import '../models.dart';
import '../tokens.dart';
import '../util.dart';
import 'code_block.dart';
import 'remote_image.dart';

// ---------------- 消息气泡区 ----------------

void openLink(BuildContext context, String? href) async {
  if (href == null) return;
  final u = Uri.tryParse(href);
  if (u == null || !u.hasScheme || !await canLaunchUrl(u)) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('无法打开链接: $href')));
    return;
  }
  await launchUrl(u, mode: LaunchMode.externalApplication);
}

void copyText(BuildContext context, String text) {
  Clipboard.setData(ClipboardData(text: text));
  ScaffoldMessenger.of(context).hideCurrentSnackBar();
  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已复制'), duration: Duration(milliseconds: 900)));
}

/// 长按用户气泡:复制 / 编辑重发
void userActions(BuildContext context, ChatController c, UserMsg m) {
  final cs = Theme.of(context).colorScheme;
  showModalBottomSheet(
    context: context,
    backgroundColor: cs.surfaceContainerLow,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(T.rPanel))),
    builder: (bctx) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(
          leading: const Icon(Icons.copy),
          title: const Text('复制内容', style: TextStyle(fontSize: 14)),
          onTap: () {
            Navigator.pop(bctx);
            copyText(bctx, m.text);
          },
        ),
        ListTile(
          leading: const Icon(Icons.edit_outlined),
          title: const Text('编辑重发(放回输入框)', style: TextStyle(fontSize: 14)),
          onTap: () {
            Navigator.pop(bctx);
            c.input.text = m.text;
          },
        ),
      ]),
    ),
  );
}

// 独立成行的绝对路径且以图片扩展名结尾 → 视为上传图片,气泡内回显
final _imgPathRe = RegExp(r'^/\S+\.(?:jpe?g|png|gif|webp|bmp)$', caseSensitive: false);

/// 消息列表:按"用户消息开一轮,中间过程折叠成条,末轮答案展开"分组渲染
class TranscriptView extends StatelessWidget {
  final ChatController c;
  final ScrollController? scroll;
  const TranscriptView(this.c, {super.key, this.scroll});

  @override
  Widget build(BuildContext context) {
    return ListView(
      controller: scroll,
      padding: const EdgeInsets.all(12),
      children: _blocks(context),
    );
  }

  List<Widget> _blocks(BuildContext context) {
    final out = <Widget>[];
    var run = <AssistantMsg>[];
    UserMsg? curUser;
    void flush() {
      if (run.isEmpty) return;
      final inter = run.length > 1 ? run.sublist(0, run.length - 1) : <AssistantMsg>[];
      final last = run.last;
      if (inter.isNotEmpty) {
        final th = inter.fold<int>(0, (s, a) => s + a.thinking.length);
        final nTools = inter.fold<int>(0, (s, a) => s + a.tools.length);
        final busyTools = inter.any((a) => a.tools.any((t) => t.running));
        out.add(_runStrip(context, curUser, turns: inter.length, thinkingChars: th, tools: nTools, busyTools: busyTools));
        if (curUser?.runOpen == true) out.addAll(inter.map((m) => _assistantTurn(context, m)));
      }
      out.add(_assistantTurn(context, last));
      run = [];
    }

    for (final it in c.items) {
      if (it is UserMsg) {
        flush();
        curUser = it;
        out.add(_userBubble(context, it));
      } else if (it is AssistantMsg) {
        run.add(it);
      } else if (it is ErrorMsg) {
        out.add(_errorBubble(context, it));
      }
    }
    flush();
    return out;
  }

  Widget _runStrip(BuildContext context, UserMsg? user, {required int turns, required int thinkingChars, required int tools, required bool busyTools}) {
    final cs = Theme.of(context).colorScheme;
    final open = user?.runOpen == true;
    return Align(
      alignment: Alignment.centerLeft,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => user != null ? c.toggleRun(user) : null,
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(color: cs.surfaceContainerLow, borderRadius: BorderRadius.circular(T.rInner), border: Border.all(color: cs.outlineVariant, width: 0.5)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(open ? Icons.expand_less : Icons.expand_more, size: 16, color: cs.onSurfaceVariant),
            const SizedBox(width: 2),
            Text('中间过程 · ${turns}轮', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            const SizedBox(width: 10),
            if (thinkingChars > 0) ...[
              const Icon(Icons.psychology_alt, size: 13, color: T.thinking),
              const SizedBox(width: 3),
              Text('思考 ${fmtNum(thinkingChars)}字', style: const TextStyle(fontSize: 12, color: T.thinking)),
              const SizedBox(width: 8),
            ],
            if (tools > 0) ...[
              const Icon(Icons.build_circle_outlined, size: 13, color: T.tool),
              const SizedBox(width: 3),
              Text('工具 ×$tools', style: const TextStyle(fontSize: 12, color: T.tool)),
            ],
            if (busyTools) ...[
              const SizedBox(width: 8),
              const SizedBox(width: 13, height: 13, child: CircularProgressIndicator(strokeWidth: 2)),
            ],
          ]),
        ),
      ),
    );
  }

  Widget _userBubble(BuildContext context, UserMsg m) {
    final cs = Theme.of(context).colorScheme;
    final words = m.text.split(RegExp(r'\s+'));
    final imgs = words.where((w) => _imgPathRe.hasMatch(w)).toList();
    final rest = words.where((w) => !_imgPathRe.hasMatch(w)).join(' ').trim();
    final ts = fmtTs(m.ts);
    final meta = m.cancelled
        ? '已取消'
        : m.queued
            ? '排队中${ts.isEmpty ? '' : ' · $ts'}'
            : ts;
    return Align(
      alignment: Alignment.centerRight,
      child: Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
        GestureDetector(
          onLongPress: () => userActions(context, c, m),
          child: Container(
            margin: const EdgeInsets.symmetric(vertical: 4),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width - 24),
            decoration: BoxDecoration(
              gradient: T.bubbleGradient,
              borderRadius: BorderRadius.circular(T.rBubble),
              boxShadow: [BoxShadow(color: cs.primary.withValues(alpha: 0.25), blurRadius: 12, offset: const Offset(0, 3))],
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
              for (final p in imgs)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: RemoteImage(c.api, p, key: ValueKey(p)),
                ),
              if (rest.isNotEmpty)
                SelectableText(rest, style: const TextStyle(color: T.textOnGradient, fontSize: 15, height: 1.4)),
            ]),
          ),
        ),
        if (meta.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(right: 6, bottom: 2),
            child: Text(meta, style: TextStyle(fontSize: 10, color: m.cancelled ? cs.error : cs.onSurfaceVariant.withValues(alpha: 0.7))),
          ),
      ]),
    );
  }

  Widget _errorBubble(BuildContext context, ErrorMsg m) {
    final cs = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width - 24),
        decoration: BoxDecoration(color: cs.error.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(T.rBubble)),
        child: Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.error_outline, color: cs.error, size: 18),
          const SizedBox(width: 8),
          Flexible(child: SelectableText(m.text, style: TextStyle(color: cs.error, fontSize: 14, height: 1.4))),
        ]),
      ),
    );
  }

  /// One assistant turn: collapsible meta (thinking + tool cards), then the text bubble.
  Widget _assistantTurn(BuildContext context, AssistantMsg m) {
    final hasMeta = m.thinking.isNotEmpty || m.tools.isNotEmpty;
    final anyRunning = m.tools.any((t) => t.running);
    final cs = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width - 24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (hasMeta)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => c.toggleMeta(m),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(color: cs.surfaceContainerLow, borderRadius: BorderRadius.circular(T.rInner), border: Border.all(color: cs.outlineVariant, width: 0.5)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(m.metaOpen ? Icons.expand_less : Icons.expand_more, size: 16, color: cs.onSurfaceVariant),
                    if (m.thinking.isNotEmpty) ...[
                      const Icon(Icons.psychology_alt, size: 14, color: T.thinking),
                      const SizedBox(width: 3),
                      Text('思考 ${m.thinking.length}字', style: const TextStyle(fontSize: 12, color: T.thinking)),
                      if (m.tools.isNotEmpty) const SizedBox(width: 10),
                    ],
                    if (m.tools.isNotEmpty) ...[
                      const Icon(Icons.build_circle_outlined, size: 14, color: T.tool),
                      const SizedBox(width: 3),
                      Text('工具 ×${m.tools.length}', style: const TextStyle(fontSize: 12, color: T.tool)),
                    ],
                    if (anyRunning) ...[
                      const SizedBox(width: 8),
                      const SizedBox(width: 13, height: 13, child: CircularProgressIndicator(strokeWidth: 2)),
                    ],
                  ]),
                ),
              ),
            ),
          if (hasMeta && m.metaOpen) ...[
            if (m.thinking.isNotEmpty)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 4),
                padding: const EdgeInsets.all(10),
                constraints: const BoxConstraints(maxHeight: 260),
                decoration: BoxDecoration(color: T.thinkingBg, borderRadius: BorderRadius.circular(T.rInner)),
                child: SingleChildScrollView(
                  child: SelectableText(m.thinking, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant, height: 1.4)),
                ),
              ),
            for (final t in m.tools) _toolCard(context, t),
          ],
          if (m.text.isNotEmpty || (!m.streaming && m.stopNote.isNotEmpty) || m.streaming)
            GestureDetector(
              onLongPress: () => m.text.isNotEmpty ? copyText(context, m.text) : null,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(color: cs.surfaceContainerHighest, borderRadius: BorderRadius.circular(T.rBubble), border: Border.all(color: cs.outlineVariant, width: 0.5)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  if (m.text.isNotEmpty)
                    MarkdownBody(
                      data: m.text,
                      selectable: true,
                      onTapLink: (_, href, __) => openLink(context, href),
                      builders: {'pre': CodeBlockBuilder()},
                      styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
                        p: const TextStyle(fontSize: 15, height: 1.4),
                        a: TextStyle(color: cs.primary, decoration: TextDecoration.underline, decorationColor: cs.primary.withValues(alpha: 0.5)),
                        code: TextStyle(fontSize: 13, color: cs.primary, backgroundColor: cs.surfaceContainerLow),
                        codeblockPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        codeblockDecoration: BoxDecoration(color: cs.surfaceContainerLow, borderRadius: BorderRadius.circular(T.rCode)),
                        blockquoteDecoration: BoxDecoration(border: Border(left: BorderSide(color: cs.outlineVariant, width: 3))),
                        listBullet: const TextStyle(fontSize: 15, height: 1.4),
                        tableHead: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                        tableBody: const TextStyle(fontSize: 13),
                      ),
                    ),
                  if (m.text.isEmpty && m.streaming)
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                      const SizedBox(width: 8),
                      Text(m.thinking.isNotEmpty || m.tools.isNotEmpty ? '处理中…' : '…', style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13)),
                    ]),
                  if (m.stopNote.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text('⚠ ${m.stopNote}', style: const TextStyle(fontSize: 12, color: T.warn)),
                    ),
                  if (!m.streaming && m.ts != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: Text(fmtTs(m.ts), style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant.withValues(alpha: 0.7))),
                      ),
                    ),
                ]),
              ),
            ),
        ]),
      ),
    );
  }

  Widget _toolCard(BuildContext context, ToolItem t) {
    final cs = Theme.of(context).colorScheme;
    final label = t.title.isNotEmpty ? t.title : (t.name.isNotEmpty ? t.name : t.id);
    final subtitle = t.title.isNotEmpty && t.name.isNotEmpty && !t.title.startsWith(t.name) ? t.name : (t.preview.isNotEmpty ? t.preview : '');
    Widget trailing;
    if (t.running) {
      trailing = const SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2));
    } else if (t.isError) {
      trailing = Icon(Icons.close, size: 16, color: cs.error);
    } else {
      trailing = const Icon(Icons.check, size: 16, color: T.ok);
    }
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width - 24),
        decoration: BoxDecoration(
          color: cs.surfaceContainerLow,
          borderRadius: BorderRadius.circular(T.rCard),
          border: Border.all(color: cs.outlineVariant, width: 0.5),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(T.rCard),
          onTap: () => c.toggleTool(t),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(Icons.build_circle_outlined, size: 16, color: t.isError ? cs.error : cs.tertiary),
                const SizedBox(width: 8),
                Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500))),
                Icon(t.open ? Icons.expand_less : Icons.expand_more, size: 16, color: cs.onSurfaceVariant),
                const SizedBox(width: 6),
                trailing,
              ]),
              if (subtitle.isNotEmpty && t.open)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(subtitle, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant), maxLines: 3, overflow: TextOverflow.ellipsis),
                ),
              if (t.result.isNotEmpty && t.open)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(top: 6),
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(color: T.codeBg, borderRadius: BorderRadius.circular(T.rCode)),
                  child: SelectableText(
                    t.result,
                    style: TextStyle(fontSize: 11, height: 1.35, color: t.isError ? cs.error : cs.onSurfaceVariant, fontFamily: 'monospace'),
                  ),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}
