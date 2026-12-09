// 用户侧内容渲染:用户消息拆解、答案选区卡、markdown 缓存、长文折叠、技能芯片
part of 'bubbles.dart';

typedef _ParsedUser = ({
  List<Quote> quotes,
  String? skillName,
  String? skillFull,
  String text,
  List<String> imgs,
  List<String> files,
});

/// 用户消息拆解,气泡渲染与会话图集共用同一套解析:引用块(`> [Quoted text · …]`)
/// 拆两段——带技能标签时引用块排在技能注入块之后,所以先拆裸露在开头的,剥掉技能块
/// 后再拆一次;最后逐行提取附件(`[附件] 路径` / 裸图片路径),正文按行重组
/// (保留用户消息里的换行,不把多行输入拍平成一行)
_ParsedUser _parseUser(UserMsg m) {
  final quotes = <Quote>[];
  var sq = splitQuotes(m.text);
  quotes.addAll(sq.quotes);
  var body = sq.text.trim();
  // 开头的 <skill name="…">注入块 → 折成芯片,点开才展开源文
  String? skillName;
  String? skillFull;
  final sm = _skillRe.firstMatch(body);
  if (sm != null) {
    skillName = sm.group(1);
    skillFull = sm.group(0);
    body = body.substring(sm.end).trim();
  }
  sq = splitQuotes(body);
  quotes.addAll(sq.quotes);
  final parsed = parseAttachments(sq.text);
  return (
    quotes: quotes,
    skillName: skillName,
    skillFull: skillFull,
    text: parsed.text.replaceAll(RegExp('\n{3,}'), '\n\n').trim(),
    imgs: parsed.attachments.where(isImagePath).toList(),
    files: parsed.attachments.where((p) => !isImagePath(p)).toList(),
  );
}

/// 完成的答案卡:套 SelectionArea,长按选词 → 工具条(复制选中 / 引用 / 复制全文 /
/// 再问一次):引用只对「选中的那一段」有意义。
/// 流式中不套(每帧重建 + 不该引用半截答案),直接透传。
class _SelectableAnswer extends StatefulWidget {
  final ChatController c;
  final AssistantMsg m;
  final bool enabled;
  final Widget child;
  const _SelectableAnswer({
    required this.c,
    required this.m,
    required this.enabled,
    required this.child,
  });

  @override
  State<_SelectableAnswer> createState() => _SelectableAnswerState();
}

class _SelectableAnswerState extends State<_SelectableAnswer> {
  // 当前选区;工具条弹出时已就位(选区回调先于 showToolbar)。SelectableRegionState
  // 没有公开的取选区文字接口,只能这样自己记
  String _sel = '';

  void _askAgain(BuildContext ctx) {
    final c = widget.c;
    final q = _questionBefore(c, widget.m);
    if (q == null) {
      toast(ctx, '找不到对应的提问', small: true);
      return;
    }
    if (c.busy) {
      toast(ctx, '任务进行中,先终止再重试', small: true);
      return;
    }
    c.restoreToInput(q.text);
    c.send();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    final m = widget.m;
    // 工具条建在 Overlay 里,contextMenuBuilder 给的 context 在 QuoteScope 之外;
    // 用自己的 context 取,别用回调那个
    final quote = QuoteScope.maybeOf(context);
    return SelectionArea(
      onSelectionChanged: (s) => _sel = (s?.plainText ?? '').trim(),
      contextMenuBuilder: (ctx, state) {
        void close() {
          state.hideToolbar();
          state.clearSelection();
        }

        return AdaptiveTextSelectionToolbar.buttonItems(
          anchors: state.contextMenuAnchors,
          buttonItems: [
            ContextMenuButtonItem(
              label: '全选',
              onPressed: () => state.selectAll(SelectionChangedCause.toolbar),
            ),
            if (_sel.isNotEmpty)
              ContextMenuButtonItem(
                label: '复制选中',
                onPressed: () {
                  state.copySelection(SelectionChangedCause.toolbar);
                  toast(ctx, '已复制选中', small: true);
                },
              ),
            if (_sel.isNotEmpty && quote != null)
              ContextMenuButtonItem(
                label: '引用',
                onPressed: () {
                  final t = _sel;
                  close();
                  if (quote(t, 'assistant')) {
                    toast(ctx, '已加入输入框,发送时附在正文前', small: true);
                  }
                },
              ),
            ContextMenuButtonItem(
              label: '复制全文',
              onPressed: () {
                Clipboard.setData(ClipboardData(text: m.text));
                close();
                toast(ctx, '已复制全文', small: true);
              },
            ),
            ContextMenuButtonItem(
              label: '再问一次',
              onPressed: () {
                close();
                _askAgain(ctx);
              },
            ),
          ],
        );
      },
      child: widget.child,
    );
  }
}

/// 已完成轮次的 markdown 缓存:内容不变时复用同一 MarkdownBody 实例。
/// 父级每条 SSE 通知都重建,但返回同一实例时 Flutter 按“相同 widget 短路”直接跳过
/// 整个子树,不再重复解析 markdown;流式中的轮次 data 每次都变,缓存自然失效重建。
/// 按 data + 亮度 + 样式表三重判新旧:切主题 AnimatedTheme 插值中途可能先烘出中间态,
/// 只按亮度判断会漏掉插值期间的第二次刷新;把 sheet 也纳入比较,主题色变化即重建。
class _MemoMarkdown extends StatefulWidget {
  final String data;
  final MarkdownStyleSheet sheet;
  final void Function(String? href)? onTapLink;
  const _MemoMarkdown({
    required this.data,
    required this.sheet,
    this.onTapLink,
  });

  @override
  State<_MemoMarkdown> createState() => _MemoMarkdownState();
}

class _MemoMarkdownState extends State<_MemoMarkdown> {
  String? _data;
  Brightness? _brightness;
  MarkdownStyleSheet? _sheet;
  Widget? _cached;

  @override
  Widget build(BuildContext context) {
    final b = Theme.of(context).brightness;
    if (_cached == null ||
        widget.data != _data ||
        b != _brightness ||
        widget.sheet != _sheet) {
      _data = widget.data;
      _brightness = b;
      _sheet = widget.sheet;
      // 正文样式显式绑到 DefaultTextStyle(主题 bodyMedium 为底、叠上 p 的字号/行高/色),
      // 绕过框架在 AnimatedTheme 插值/零时长下 DefaultTextStyle 更新通知不传播的边界
      // (否则 Text.rich 根样式停在旧主题色)。
      final base = (Theme.of(context).textTheme.bodyMedium ?? const TextStyle())
          .merge(widget.sheet.p ?? const TextStyle());
      _cached = DefaultTextStyle(
        style: base,
        child: MarkdownBody(
          data: widget.data,
          // selectable 会抢占长按弹系统选择菜单;这里关掉,交给外层气泡的长按操作菜单
          // (复制全文 / 重新生成)。需要选词复制的场景用菜单里的“复制全文”。
          selectable: false,
          onTapLink: (_, href, _) => widget.onTapLink?.call(href),
          builders: {'pre': CodeBlockBuilder()},
          styleSheet: widget.sheet,
        ),
      );
    }
    return _cached!;
  }
}

/// 流式出字中的文末光标:细竖条呼吸(900ms),提示"正在写到这里"
class _Caret extends StatefulWidget {
  const _Caret();

  @override
  State<_Caret> createState() => _CaretState();
}

class _CaretState extends State<_Caret> with SingleTickerProviderStateMixin {
  late final AnimationController _ac = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final rm = reduceMotion(context);
    if (rm && _ac.isAnimating) {
      _ac.stop();
    } else if (!rm && !_ac.isAnimating) {
      _ac.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _ac.dispose();
    super.dispose();
  }

  /// 光标胶囊:3×18 主色圆点(shadow 非空时带呼吸光晕)
  Container _cursorDot({List<BoxShadow>? shadow}) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: 3,
      height: 18,
      margin: const EdgeInsets.only(left: 1),
      decoration: BoxDecoration(
        color: cs.primary,
        borderRadius: BorderRadius.circular(2),
        boxShadow: shadow,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    // 无障碍:系统开启“减少动画”时,光标不闪烁只常显
    if (reduceMotion(context)) {
      return _cursorDot();
    }
    return AnimatedBuilder(
      animation: _ac,
      builder: (_, _) {
        final t = Curves.easeInOut.transform(_ac.value);
        return Opacity(
          opacity: 0.25 + 0.75 * t,
          child: _cursorDot(
            shadow: [
              BoxShadow(
                color: cs.primary.withValues(alpha: 0.45 * t),
                blurRadius: 6,
              ),
            ],
          ),
        );
      },
    );
  }
}

// ---------------- 用户气泡长文折叠 / 技能注入芯片 ----------------

/// 超过 8 行的用户消息默认折起,点“展开全文”再看;
/// 折叠高度用 TextPainter 预估(纯展示,不参与布局几何判断,安全)
class _UserFoldText extends StatefulWidget {
  const _UserFoldText(this.text, this.style, {this.onEditResend});

  final String text;
  final TextStyle style;

  /// 长按菜单里的“编辑重发”(放回输入框);由气泡层注入 ChatController
  final VoidCallback? onEditResend;

  @override
  State<_UserFoldText> createState() => _UserFoldTextState();
}

class _UserFoldTextState extends State<_UserFoldText> {
  static const _foldAt = 8;
  bool _expanded = false;

  /// 可选择的正文 + 中文长按菜单(系统默认菜单英文且缺“编辑重发”)
  Widget _selectable() {
    // 每个自定义项都要自己收工具条(hideToolbar),否则菜单挂在原地不关
    void close(EditableTextState editable) => editable.hideToolbar();
    return SelectableText(
      widget.text,
      style: widget.style,
      contextMenuBuilder: (ctx, editable) =>
          AdaptiveTextSelectionToolbar.buttonItems(
            anchors: editable.contextMenuAnchors,
            buttonItems: [
              ContextMenuButtonItem(
                label: '全选',
                onPressed: () =>
                    editable.selectAll(SelectionChangedCause.toolbar),
              ),
              ContextMenuButtonItem(
                label: '复制选中',
                onPressed: () {
                  editable.copySelection(SelectionChangedCause.toolbar);
                  close(editable);
                  toast(ctx, '已复制选中', small: true);
                },
              ),
              ContextMenuButtonItem(
                label: '复制全文',
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: widget.text));
                  close(editable);
                  toast(ctx, '已复制全文', small: true);
                },
              ),
              if (widget.onEditResend != null)
                ContextMenuButtonItem(
                  label: '编辑重发',
                  onPressed: () {
                    close(editable);
                    widget.onEditResend!();
                  },
                ),
            ],
          ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 超长文本(未剥干净的注入等)不做行数预估,直接全量展示,避免卡顿
    final count = widget.text.length < 6000 ? _countLines(context) : 0;
    if (count <= _foldAt || _expanded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _selectable(),
          if (count > _foldAt)
            _foldToggle(context, '收起', Icons.expand_less_rounded),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 折叠态用 Text(SelectableText 不支持 overflow);展开后才可长按选择
        Text(
          widget.text,
          style: widget.style,
          maxLines: _foldAt,
          overflow: TextOverflow.ellipsis,
        ),
        _foldToggle(context, '展开全文 · $count 行', Icons.expand_more_rounded),
      ],
    );
  }

  Widget _foldToggle(BuildContext context, String label, IconData icon) {
    final ink = widget.style.color ?? Theme.of(context).colorScheme.onSurface;
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: () => setState(() => _expanded = !_expanded),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: T.fsLabel,
                fontWeight: FontWeight.w600,
                color: ink.withValues(alpha: 0.85),
              ),
            ),
            Icon(icon, size: 16, color: ink.withValues(alpha: 0.85)),
          ],
        ),
      ),
    );
  }

  int _countLines(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width - 24 - 32; // 减去气泡边距与内边距
    final tp = TextPainter(
      text: TextSpan(text: widget.text, style: widget.style),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: width.clamp(80, 2000));
    final n = tp.computeLineMetrics().length;
    tp.dispose();
    return n;
  }
}

/// 用户消息开头的 `<skill …>` 注入块 → 一颗芯片,点开滚动区里看源文
class _SkillChip extends StatefulWidget {
  const _SkillChip({required this.name, required this.full});

  final String name;
  final String full;

  @override
  State<_SkillChip> createState() => _SkillChipState();
}

class _SkillChipState extends State<_SkillChip> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return gradientChipShell(
      open: _open,
      onToggle: () => setState(() => _open = !_open),
      header: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.bolt_rounded, size: 14, color: T.textOnGradient),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              '技能 · ${widget.name}',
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
      body: SelectableText(
        widget.full,
        style: TextStyle(
          fontSize: T.fsMicroDecor,
          height: 1.45,
          color: T.textOnGradient.withValues(alpha: 0.9),
          fontFamily: cs.brightness == Brightness.dark ? null : 'monospace',
        ),
      ),
    );
  }
}
