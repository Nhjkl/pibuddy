// _TranscriptViewState 气泡构建:助手气泡、markdown 样式、打字机/呼吸点占位、折叠条与思考/回复行
part of 'bubbles.dart';

extension on _TranscriptViewState {
  /// 答案气泡的 markdown 样式(每次 build 重建 sheet 很便宜;markdown 解析由 _MemoMarkdown 挡)
  MarkdownStyleSheet _answerSheet(BuildContext context, ColorScheme cs) =>
      _mdSheet(context, cs, fontSize: T.fsRead, codeSize: 13).copyWith(
        // 标题层级:MarkdownSheet.fromTheme 的 h1-h6 全是正文样式,没有层级感;逐级补上
        h1: TextStyle(
          fontSize: 22,
          height: 1.3,
          fontWeight: FontWeight.w700,
          color: cs.onSurface,
        ),
        h1Padding: const EdgeInsets.only(top: 20, bottom: 8),
        h2: TextStyle(
          fontSize: 19,
          height: 1.3,
          fontWeight: FontWeight.w600,
          color: cs.onSurface,
        ),
        h2Padding: const EdgeInsets.only(top: 18, bottom: 6),
        h3: TextStyle(
          fontSize: 16.5,
          height: 1.3,
          fontWeight: FontWeight.w600,
          color: cs.onSurface,
        ),
        h3Padding: const EdgeInsets.only(top: 14, bottom: 4),
        h4: TextStyle(
          fontSize: 14.5,
          height: 1.3,
          fontWeight: FontWeight.w700,
          color: cs.onSurface,
        ),
        h4Padding: const EdgeInsets.only(top: 10, bottom: 2),
        h5: TextStyle(
          fontSize: 13.5,
          height: 1.3,
          fontWeight: FontWeight.w700,
          color: cs.onSurfaceVariant,
        ),
        h5Padding: const EdgeInsets.only(top: 8, bottom: 2),
        h6: TextStyle(
          fontSize: 12.5,
          height: 1.3,
          fontWeight: FontWeight.w700,
          color: cs.onSurfaceVariant,
        ),
        h6Padding: const EdgeInsets.only(top: 8, bottom: 2),
        tableHead: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.bold,
          color: cs.onSurface,
        ),
        tableBody: TextStyle(fontSize: 13, height: 1.4, color: cs.onSurface),
      );

  /// 答案气泡壳:宽度上限 + 表面分层(深色高一级表面,浅色纯白卡浮底)
  Container _answerBubble({
    EdgeInsetsGeometry? padding,
    required Widget child,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      constraints: BoxConstraints(
        maxWidth: MediaQuery.of(context).size.width - 24,
      ),
      padding: padding,
      decoration: BoxDecoration(
        color: cs.brightness == Brightness.dark
            ? cs.surfaceContainerHigh
            : cs.surfaceContainerLowest,
        borderRadius: botRadius,
        boxShadow: cs.brightness == Brightness.dark ? null : cardLift,
      ),
      child: child,
    );
  }

  /// 简洁模式空档占位:与答案气泡同款卡片,内装呼吸三点
  Widget _compactDotsBubble(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: _answerBubble(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: const _CompactDots(),
    ),
  );

  /// One assistant turn:只有答案气泡——过程(思考/工具)全部归折叠条,这里不出胶囊。
  /// held=留用(末轮还没出字,气泡先显示这条早先的轮),简洁模式没有折叠条,卡内文末
  /// 补呼吸点表示还在跑,详细模式由折叠条的活动 chip 负责;note=留用时末轮的停止
  /// 说明,接在正文后。
  Widget _assistantTurn(
    BuildContext context,
    AssistantMsg m, {
    bool held = false,
    String note = '',
  }) {
    final cs = Theme.of(context).colorScheme;
    final compact = c.settings.compact;
    // 留用时中止/出错说明落在末轮,正文却是这条早先的轮:把说明接在正文后
    final stopNote = m.stopNote.isNotEmpty ? m.stopNote : note;
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width - 24,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 详细模式:还没字不冒空卡(活动由折叠条/时间轴负责);
            // 简洁模式:没字也要出卡装呼吸点
            if (m.text.isNotEmpty ||
                (!m.streaming && m.stopNote.isNotEmpty) ||
                (m.streaming && compact))
              _SelectableAnswer(
                c: c,
                m: m,
                // 流式中不套选区:每帧重建 + 不该引用半截答案;空卡(呼吸点 /
                // 只有中止说明)同样透传
                enabled: m.text.isNotEmpty && !m.streaming,
                child: _answerBubble(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (m.text.isNotEmpty)
                        Typewriter(
                          text: m.text,
                          streaming: m.streaming,
                          onGrow: _stickToBottom,
                          builder: (shown) => _MemoMarkdown(
                            data: shown,
                            sheet: _answerSheet(context, cs),
                            onTapLink: (href) => _openLink(context, href),
                          ),
                        ),
                      // 流式占位:尚未出字 → 三点呼吸(与简洁模式同一套);
                      // 已出字 → 文末跟随呼吸光标,读起来像"正在打字"
                      if (m.text.isEmpty && m.streaming) const _CompactDots(),
                      if (m.text.isNotEmpty && m.streaming)
                        const Padding(
                          padding: EdgeInsets.only(top: 6),
                          child: _Caret(),
                        ),
                      // 留用中的"还在跑"信号:简洁模式没有折叠条,文末补呼吸点
                      // (held 为真时末轮 streaming 且无字,note 必空,互斥)
                      if (held && compact)
                        const Padding(
                          padding: EdgeInsets.only(top: 6),
                          child: _CompactDots(),
                        ),
                      if (stopNote.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(top: 1.5),
                                child: Icon(
                                  Icons.info_outline,
                                  size: 14,
                                  color: context.palette.warn,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  stopNote,
                                  style: TextStyle(
                                    fontSize: T.fsLabel,
                                    height: 1.4,
                                    fontWeight: FontWeight.w500,
                                    color: context.palette.warn,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (!m.streaming && m.ts != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: Text(fmtTs(m.ts), style: _micro(cs)),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 思考行:标题可点开全文
  Widget _tlThinking(BuildContext context, AssistantMsg m, {Widget? tag}) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _foldBar(
          context,
          label: m.streaming
              ? '思考中…'
              : '思考${m.thinkSegs > 1 ? ' ×${m.thinkSegs}段' : ''} · ${fmtTok(m.thinking.length)}字',
          open: m.metaOpen,
          color: p.thinking,
          onToggle: () => c.toggleMeta(m),
          tag: tag,
        ),
        if (m.metaOpen)
          _foldBody(
            color: p.thinkingBg,
            child: SelectableText(
              m.thinking,
              style: TextStyle(
                fontSize: T.fsLabel,
                height: T.lhRead,
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }

  /// 文本轮:可点开“回复 · N字”标签(与思考行同样式),展开后 markdown 渲染,长按复制
  Widget _tlText(BuildContext context, AssistantMsg m, {Widget? tag}) {
    final cs = Theme.of(context).colorScheme;
    return GestureDetector(
      onLongPress: () => copyText(context, m.text),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _foldBar(
            context,
            label: m.streaming ? '回复中…' : '回复 · ${fmtTok(m.text.length)}字',
            open: m.textOpen,
            color: cs.tertiary,
            onToggle: () => c.toggleText(m),
            tag: tag,
          ),
          if (m.textOpen)
            // 与思考行同款气泡:淡色底+圆角包裹,超高内滚
            _foldBody(
              color: cs.tertiary.withValues(alpha: 0.10),
              child: _MemoMarkdown(
                data: m.text,
                sheet: _tlSheet(context, cs),
                onTapLink: (href) => _openLink(context, href),
              ),
            ),
        ],
      ),
    );
  }

  /// 插话的回答行:节点/行头区别于普通回复行(✋ 前手节点、「插话的回答」标签);
  /// 折叠态与正文同 _tlText(tertiary 淡底 markdown)
  Widget _tlSteerAnswer(BuildContext context, AssistantMsg m, {Widget? tag}) {
    final cs = Theme.of(context).colorScheme;
    return GestureDetector(
      onLongPress: () => copyText(context, m.text),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _foldBar(
            context,
            label: '插话的回答',
            open: m.textOpen,
            color: cs.primary,
            onToggle: () => c.toggleText(m),
            tag: tag,
          ),
          if (m.textOpen)
            _foldBody(
              color: cs.tertiary.withValues(alpha: 0.10),
              child: _MemoMarkdown(
                data: m.text,
                sheet: _tlSheet(context, cs),
                onTapLink: (href) => _openLink(context, href),
              ),
            ),
        ],
      ),
    );
  }
}
