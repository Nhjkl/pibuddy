import 'package:flutter/material.dart';

import '../chat_controller.dart';
import '../tokens.dart';

/// 远程确认卡片:服务端把扩展/MCP 的 ui.confirm/select/input 桥过来,
/// 卡片内嵌在输入栏上方(与 skill 面板同缘)。三种 kind 复用一张卡:
/// - confirm: 摘要 + [拒绝][允许]
/// - select:  摘要 + 候选项胶囊(点选即应答)
/// - input:   摘要 + 单行输入 + [取消][发送]
/// 应答全部乐观摘卡(失败靠服务端 5 分钟兜底收敛,不弹回打扰)。
class UiRequestCard extends StatefulWidget {
  final ChatController c;
  const UiRequestCard(this.c, {super.key});

  @override
  State<UiRequestCard> createState() => _UiRequestCardState();
}

class _UiRequestCardState extends State<UiRequestCard> {
  final _inputCtrl = TextEditingController();

  @override
  void didUpdateWidget(UiRequestCard old) {
    super.didUpdateWidget(old);
    // 换了请求就清输入框:input 类请求的草稿不跨请求保留
    final id = widget.c.pendingUi?.id;
    if (id != old.c.pendingUi?.id) _inputCtrl.clear();
  }

  @override
  void dispose() {
    _inputCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.c.pendingUi;
    if (r == null) return const SizedBox.shrink();
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      child: Material(
        color: cs.brightness == Brightness.dark
            ? cs.surfaceContainerLow.withValues(alpha: 0.96)
            : cs.surfaceContainerLowest,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(T.rCard),
          side: BorderSide(color: p.hairline),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.gpp_maybe_outlined, size: 16, color: p.warn),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      r.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: T.fsBody,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
              if (r.message.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    r.message,
                    style: TextStyle(
                      fontSize: T.fsLabel,
                      height: 1.4,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
              if (r.kind == 'select')
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final opt in r.options) _opt(context, r, opt),
                    ],
                  ),
                ),
              if (r.kind == 'input') ...[
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: TextField(
                    controller: _inputCtrl,
                    minLines: 1,
                    maxLines: 3,
                    style: TextStyle(fontSize: T.fsBody, height: 1.4),
                    decoration: InputDecoration(
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 10,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(T.rChip),
                        borderSide: BorderSide(color: p.hairline),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(T.rChip),
                        borderSide: BorderSide(color: p.hairline),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(T.rChip),
                        borderSide: BorderSide(color: p.accent),
                      ),
                      hintStyle: TextStyle(fontSize: T.fsLabel),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: _pill(
                        context,
                        '取消',
                        onTap: () => widget.c.respondUi(r, cancelled: true),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _pill(
                        context,
                        '发送',
                        bg: p.accent,
                        fg: p.accent.computeLuminance() > 0.5
                            ? Colors.black
                            : Colors.white,
                        onTap: () =>
                            widget.c.respondUi(r, value: _inputCtrl.text),
                      ),
                    ),
                  ],
                ),
              ],
              if (r.kind == 'confirm')
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: _pill(
                          context,
                          '拒绝',
                          fg: p.danger,
                          side: BorderSide(color: p.hairline),
                          onTap: () => widget.c.respondUi(r, confirmed: false),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _pill(
                          context,
                          '允许',
                          bg: p.accent,
                          fg: p.accent.computeLuminance() > 0.5
                              ? Colors.black
                              : Colors.white,
                          onTap: () => widget.c.respondUi(r, confirmed: true),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _opt(BuildContext context, UiRequest r, String opt) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    return Material(
      color: p.fillSubtle,
      shape: StadiumBorder(side: BorderSide(color: p.hairline)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => widget.c.respondUi(r, value: opt),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Text(
            opt,
            style: TextStyle(fontSize: T.fsLabel, color: cs.onSurface),
          ),
        ),
      ),
    );
  }

  Widget _pill(
    BuildContext context,
    String label, {
    required VoidCallback onTap,
    Color? bg,
    Color? fg,
    BorderSide? side,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: bg ?? Colors.transparent,
      shape: StadiumBorder(side: side ?? BorderSide.none),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          height: 38,
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              fontSize: T.fsBody,
              fontWeight: FontWeight.w600,
              color: fg ?? cs.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}
