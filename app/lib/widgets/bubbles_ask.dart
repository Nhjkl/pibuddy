// _TranscriptViewState 气泡构建:时间轴决策(ask_user)步骤行与选项胶囊
part of 'bubbles.dart';

extension on _TranscriptViewState {
  /// 决策步骤行:问题 + 选项胶囊(选中高亮)/ 自定义回答 / 取消灰态;挂起中转圈。
  /// 问答对本身就短,全部平铺,不做行内折叠,也不响应 toggleTool。
  Widget _tlAsk(BuildContext context, ToolItem t, AskStep a, {Widget? tag}) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final dim = cs.onSurfaceVariant;
    Widget status;
    if (t.running) {
      status = const SizedBox(
        width: 14,
        height: 14,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    } else if (a.cancelled) {
      status = Text(
        '已取消',
        style: TextStyle(fontSize: T.fsMicro, height: 1.3, color: dim),
      );
    } else {
      status = Icon(Icons.check, size: 14, color: p.success);
    }
    // 自动应答:状态位换成「自动」小标,提醒这不是用户亲手选的
    if (!t.running && a.auto && !a.cancelled) {
      status = Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        decoration: BoxDecoration(
          color: p.thinkingBg,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: p.thinking),
        ),
        child: Text(
          '自动',
          style: TextStyle(
            fontSize: T.fsMicro,
            height: 1.2,
            fontWeight: FontWeight.w600,
            color: cs.onSurface,
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  a.question,
                  style: TextStyle(
                    fontSize: T.fsLabel,
                    height: 1.3,
                    fontWeight: FontWeight.w500,
                    color: cs.onSurface,
                  ),
                ),
              ),
              // 轮次胶囊(筛选模式):在状态图标之前,✓ 保持在行尾
              if (tag != null) ...[const SizedBox(width: 6), tag],
              const SizedBox(width: 6),
              status,
            ],
          ),
        ),
        if (a.hint != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 3),
            child: Text(
              a.hint!,
              style: TextStyle(fontSize: T.fsMicro, height: 1.3, color: dim),
            ),
          ),
        if (a.options.isNotEmpty || a.answer != null)
          Padding(
            padding: const EdgeInsets.only(top: 3, bottom: 4),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                // 挂起=线框原色(推荐项高亮);已答未选/取消=灰化;选中=浅底+勾
                for (final o in a.options)
                  _askPill(
                    context,
                    o,
                    state: a.pending
                        ? (a.options.indexOf(o) == a.recommended
                              ? _AskPillState.recommended
                              : _AskPillState.normal)
                        : a.answer == o
                        ? _AskPillState.accent
                        : _AskPillState.muted,
                  ),
                if (a.answer != null && !a.options.contains(a.answer))
                  _askPill(context, a.answer!, state: _AskPillState.accent),
              ],
            ),
          ),
      ],
    );
  }

  /// 选项小胶囊:accent=浅底+勾(选中/自定义答案);recommended=线框高亮(挂起中的推荐项,
  /// 没勾,免得像已选);normal=线框;muted=灰化
  Widget _askPill(
    BuildContext context,
    String label, {
    required _AskPillState state,
  }) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final accent = state == _AskPillState.accent;
    final rec = state == _AskPillState.recommended;
    final muted = state == _AskPillState.muted;
    final strong = accent || rec;
    return Container(
      // 最小高而非定高:长选项(最多 40 字)换行也不会溢出
      constraints: const BoxConstraints(minHeight: 26),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: accent ? p.thinkingBg : null,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: strong ? p.thinking : p.hairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (accent) ...[
            Icon(Icons.check, size: 12, color: p.thinking),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              softWrap: true,
              style: TextStyle(
                fontSize: T.fsMicro,
                height: 1.2,
                fontWeight: strong ? FontWeight.w600 : FontWeight.w400,
                color: muted ? cs.onSurfaceVariant : cs.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
