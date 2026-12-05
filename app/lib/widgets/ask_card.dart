import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../chat_controller.dart';
import '../models.dart';
import '../tokens.dart';

/// 决策卡(ask_user):输入区上方自然长出的单选分岔,不是系统权限弹窗。
/// 层序:决策卡 → 技能联想 → 主输入卡;显隐由 controller.pendingReq 驱动,
/// AnimatedSwitcher(durFast) 按 reqId 换卡做淡入缩放,不闪整卡。
/// 选项=胶囊(Wrap,可换行);自定义=展开输入框(1-1000 字符,空白禁发,返回保留草稿);
/// ✕ 取消无二次确认;普通发送键与决策卡互不干扰(发送≠取消)。
class AskCard extends StatelessWidget {
  final ChatController c;
  const AskCard(this.c, {super.key});

  @override
  Widget build(BuildContext context) {
    final req = c.pendingReq;
    return AnimatedSwitcher(
      duration: T.durFast,
      switchInCurve: T.curve,
      switchOutCurve: T.curve,
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: ScaleTransition(
          scale: Tween(begin: 0.96, end: 1.0).animate(anim),
          child: child,
        ),
      ),
      child: req == null
          // 占位保持宽撑满但零高:卡片出现/消失不顶动输入区布局
          ? const SizedBox(key: ValueKey('noAsk'), width: double.infinity)
          // 以 reqId 为 key:换卡时 State 重建,旧卡草稿不串到新卡
          : _AskCardBody(key: ValueKey('ask-${req.id}'), c: c, req: req),
    );
  }
}

class _AskCardBody extends StatefulWidget {
  final ChatController c;
  final UiRequest req;
  const _AskCardBody({super.key, required this.c, required this.req});

  @override
  State<_AskCardBody> createState() => _AskCardBodyState();
}

class _AskCardBodyState extends State<_AskCardBody> {
  final _custom = TextEditingController();
  final _focus = FocusNode();
  bool _customOpen = false;
  bool _sending = false; // 防双击:断网时连点会叠请求(在线时乐观摘卡自然挡住)

  @override
  void dispose() {
    _custom.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _answer(String value) {
    if (_sending) return;
    _sending = true;
    widget.c.answerUi(value);
  }

  void _cancel() {
    if (_sending) return;
    _sending = true;
    widget.c.cancelUi();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final req = widget.req;
    final canSend = _custom.text.trim().isNotEmpty;
    return Container(
      margin: const EdgeInsets.only(top: 2, bottom: 8),
      constraints: BoxConstraints(
        // 窄屏防顶出视口:内容超高时卡片内部滚动,选项 Wrap 始终可达
        maxHeight: math.min(MediaQuery.sizeOf(context).height * 0.45, 320),
      ),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: cs.brightness == Brightness.dark
            ? cs.surfaceContainerLow.withValues(alpha: 0.96)
            : cs.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(T.rCard),
        border: Border.all(color: p.hairline),
        boxShadow: p.shadowLift,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 标题行:问号图标(品牌色)+ 问题本体 + 取消✕(热区≥40,无二次确认)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(Icons.call_split, size: 16, color: p.accent),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    req.title,
                    style: TextStyle(
                      fontSize: T.fsBody,
                      height: 1.4,
                      fontWeight: FontWeight.w700,
                      color: cs.onSurface,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                SizedBox(
                  width: 40,
                  height: 40,
                  child: IconButton(
                    padding: EdgeInsets.zero,
                    iconSize: 16,
                    tooltip: '取消,不回答(可稍后在对话里补充)',
                    icon: Icon(Icons.close, color: cs.onSurfaceVariant),
                    onPressed: _cancel,
                  ),
                ),
              ],
            ),
            // 背景说明(hint):解释语境,不是第二个问题
            if (req.message != null && req.message!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 2, 0, 0),
                child: Text(
                  req.message!,
                  style: TextStyle(
                    fontSize: T.fsLabel,
                    height: 1.45,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ),
            // 选项:互斥胶囊,Wrap 换行;视觉 38,热区 44
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final opt in req.options) _option(opt, cs),
                ],
              ),
            ),
            // 自定义回答:收起为入口胶囊,展开为输入行;返回选项时草稿保留(State 不销毁)
            AnimatedSwitcher(
              duration: T.durFast,
              switchInCurve: T.curve,
              switchOutCurve: T.curve,
              transitionBuilder: (child, anim) => FadeTransition(
                opacity: anim,
                child: child,
              ),
              child: _customOpen
                  ? Padding(
                      key: const ValueKey('customOpen'),
                      padding: const EdgeInsets.only(top: 10),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _custom,
                              focusNode: _focus,
                              minLines: 1,
                              maxLines: 4,
                              maxLength: 1000,
                              autofocus: true,
                              style: TextStyle(
                                fontSize: T.fsBody,
                                height: 1.4,
                                color: cs.onSurface,
                              ),
                              decoration: InputDecoration(
                                isDense: true,
                                counterText: '',
                                hintText: '输入你自己的答案…',
                                hintStyle: TextStyle(
                                  fontSize: T.fsBody,
                                  color: cs.onSurfaceVariant.withValues(
                                    alpha: 0.6,
                                  ),
                                ),
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 10,
                                ),
                                filled: true,
                                fillColor: p.fillSubtle,
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(T.rCard),
                                  borderSide: BorderSide.none,
                                ),
                              ),
                              onChanged: (_) => setState(() {}),
                              onSubmitted: canSend
                                  ? (_) => _answer(_custom.text.trim())
                                  : null,
                            ),
                          ),
                          const SizedBox(width: 8),
                          // 空白禁发送:按钮禁用态;防双击由 _sending 兜底
                          SizedBox(
                            width: 44,
                            height: 44,
                            child: IconButton(
                              padding: EdgeInsets.zero,
                              icon: Icon(
                                Icons.arrow_upward_rounded,
                                size: 20,
                                color: canSend
                                    ? cs.onPrimary
                                    : cs.onSurfaceVariant.withValues(
                                        alpha: 0.5,
                                      ),
                              ),
                              style: IconButton.styleFrom(
                                backgroundColor: canSend
                                    ? cs.primary
                                    : p.fillSubtle,
                              ),
                              tooltip: '发送自定义回答',
                              onPressed: canSend
                                  ? () => _answer(_custom.text.trim())
                                  : null,
                            ),
                          ),
                        ],
                      ),
                    )
                  : Padding(
                      key: const ValueKey('customClosed'),
                      padding: const EdgeInsets.only(top: 8),
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => setState(() => _customOpen = true),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.edit_outlined,
                                size: 14,
                                color: cs.onSurfaceVariant,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                '自定义回答',
                                style: TextStyle(
                                  fontSize: T.fsLabel,
                                  fontWeight: FontWeight.w600,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  /// 选项胶囊:视觉高 38,外层 SizedBox(44) 保证热区;选中即应答,卡片乐观摘除
  Widget _option(String label, ColorScheme cs) {
    final r = BorderRadius.circular(T.rChip);
    return SizedBox(
      height: 44,
      child: Center(
        child: InkWell(
          borderRadius: r,
          onTap: () => _answer(label),
          child: Container(
            height: 38,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: context.palette.fillSubtle,
              borderRadius: r,
              border: Border.all(color: context.palette.hairline),
            ),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: T.fsBody,
                height: 1.2,
                fontWeight: FontWeight.w600,
                color: cs.onSurface,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
