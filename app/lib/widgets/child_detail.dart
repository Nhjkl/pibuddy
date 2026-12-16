// 子代理详情页:任务原文卡 / 结果卡 / 过程轨线,只读不追问(锁定决策)。
// 在跑时 2s 轮询详情接口;并行运行时顶部 chips 切换。长内容折叠成一行,点开看全文
part of 'bubbles.dart';

class ChildDetailPage extends StatefulWidget {
  final ChatController c;
  final ToolItem tool;
  const ChildDetailPage({super.key, required this.c, required this.tool});

  @override
  State<ChildDetailPage> createState() => _ChildDetailPageState();
}

class _ChildDetailPageState extends State<ChildDetailPage> {
  int _sel = 0; // 并行时选中的运行下标
  Map<String, dynamic>? _snap; // 服务端 runSnapshot / 历史记录
  bool _fetching = false;
  int _failStreak = 0; // 连续拉取失败计数,到 5 停轮询(服务重启/会话被删后别空打到 pop)
  Timer? _poll;
  final Set<int> _open = {}; // 轨线里展开的长文本行

  ToolItem get _tool => widget.tool;
  ChatController get _c => widget.c;
  ChildRun get _run =>
      _tool.children[_sel.clamp(0, _tool.children.length - 1)];

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _fetch() async {
    final sid = _c.sessionId;
    if (sid == null || _tool.children.isEmpty || _fetching) return;
    _fetching = true;
    final want = _run.runId;
    try {
      final snap = await _c.api!.childDetail(sid, want);
      // 请求在途时可能已切到别的并行 run(_pick),旧响应不得覆盖新页签
      if (!mounted || _run.runId != want) return;
      _failStreak = 0;
      setState(() => _snap = snap);
      if ((snap['status'] ?? '') == 'running') {
        _poll ??= Timer.periodic(const Duration(seconds: 2), (_) => _fetch());
      } else {
        _poll?.cancel();
        _poll = null;
      }
    } catch (_) {
      // 详情拉不到就退回工具行已有状态(服务端重启/历史会话都可能出现),不弹错
      if (++_failStreak >= 5) {
        _poll?.cancel();
        _poll = null;
      }
    } finally {
      _fetching = false;
    }
  }

  Future<void> _abort() async {
    final sid = _c.sessionId;
    if (sid == null || _tool.children.isEmpty) return;
    try {
      await _c.api!.abortChild(sid, _run.runId);
    } catch (_) {}
    _fetch();
  }

  void _pick(int i) {
    if (i == _sel) return;
    setState(() {
      _sel = i;
      _snap = null;
      _open.clear();
    });
    // 放行一次新请求:旧请求无法取消,但其响应会被 _fetch 里的 want 校验丢弃
    _fetching = false;
    _fetch();
  }

  String _statusLabel(String s) => switch (s) {
    'running' => '运行中',
    'completed' => '已完成',
    'failed' => '失败',
    _ => '已中止',
  };

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final status = (_snap?['status'] ?? _run.status) as String;
    final statusColor = switch (status) {
      'running' => cs.primary,
      'completed' => p.success,
      'failed' => cs.error,
      _ => cs.onSurfaceVariant,
    };
    final events =
        ((_snap?['events'] ?? const []) as List)
            .whereType<Map<String, dynamic>>()
            .toList();
    final result = (_snap?['result'] ?? '') as String;
    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.groups, size: 18, color: p.violet),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                _run.agent,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: T.fsBody),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              _statusLabel(status),
              style: TextStyle(
                fontSize: T.fsMicro,
                fontWeight: FontWeight.w600,
                color: statusColor,
              ),
            ),
          ],
        ),
        actions: [
          if (status == 'running')
            IconButton(
              icon: const Icon(Icons.stop_circle_outlined),
              tooltip: '中止子代理',
              onPressed: _abort,
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
        children: [
          // 任务原文卡(引用卡样式;只读)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '任务',
                  style: TextStyle(
                    fontSize: T.fsMicro,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 4),
                SelectableText(
                  _run.task,
                  style: TextStyle(
                    fontSize: T.fsLabel,
                    height: 1.45,
                    color: cs.onSurface,
                  ),
                ),
              ],
            ),
          ),
          // 并行运行的切换 chips
          if (_tool.children.length > 1)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (var i = 0; i < _tool.children.length; i++)
                    _runChip(i, cs, p),
                ],
              ),
            ),
          _sectionHeader('结果'),
          if (result.isEmpty && status == 'running')
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '运行中…',
                    style: TextStyle(
                      fontSize: T.fsLabel,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            )
          else if (result.isNotEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(10),
              ),
              child: MarkdownBody(
                data: result,
                styleSheet: MarkdownStyleSheet.fromTheme(
                  Theme.of(context),
                ).copyWith(
                  p: TextStyle(
                    fontSize: T.fsLabel,
                    height: 1.45,
                    color: cs.onSurface,
                  ),
                  h1: TextStyle(
                    fontSize: T.fsBody,
                    height: 1.4,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface,
                  ),
                  h2: TextStyle(
                    fontSize: T.fsBody,
                    height: 1.4,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface,
                  ),
                  code: TextStyle(
                    fontSize: T.fsMicro,
                    height: 1.4,
                    color: cs.onSurface,
                  ),
                ),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                '没有产出文本',
                style: TextStyle(
                  fontSize: T.fsLabel,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ),
          _sectionHeader('过程 · ${events.length}'),
          if (events.isEmpty && status == 'running')
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                '等待事件…',
                style: TextStyle(
                  fontSize: T.fsLabel,
                  color: cs.onSurfaceVariant,
                ),
              ),
            )
          else
            for (var i = 0; i < events.length; i++) _eventRow(events[i], i, cs),
        ],
      ),
    );
  }

  Widget _runChip(int i, ColorScheme cs, Palette p) {
    final r = _tool.children[i];
    final selected = i == _sel;
    final color = switch (r.status) {
      'running' => cs.primary,
      'completed' => p.success,
      'failed' => cs.error,
      _ => cs.onSurfaceVariant,
    };
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: () => _pick(i),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected
              ? p.violet.withValues(alpha: 0.16)
              : cs.surfaceContainerHighest.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected ? p.violet : Colors.transparent,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.groups, size: 13, color: color),
            const SizedBox(width: 4),
            Text(
              '${r.agent} · ${_statusLabel(r.status)}',
              style: TextStyle(
                fontSize: T.fsMicro,
                fontWeight: FontWeight.w500,
                color: selected ? cs.onSurface : cs.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionHeader(String text) {
    return Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 4),
      child: Text(
        text,
        style: TextStyle(
          fontSize: T.fsMicro,
          fontWeight: FontWeight.w600,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  /// 轨线行:tool → 图标+标题+耗时(+失败叉);reply/think → 一行摘要,点开看全文
  Widget _eventRow(Map<String, dynamic> e, int i, ColorScheme cs) {
    final kind = (e['kind'] ?? '') as String;
    if (kind == 'tool') {
      final title = ((e['title'] ?? e['name'] ?? '') as String).trim();
      final err = e['isError'] == true;
      final dur = (e['durMs'] as num?)?.toInt();
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: [
            Icon(
              toolIcon(prettyTool(title)),
              size: 14,
              color: err ? cs.error : cs.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: T.fsLabel,
                  height: 1.3,
                  color: err ? cs.error : cs.onSurface,
                ),
              ),
            ),
            if (dur != null)
              Text(
                fmtDur(dur),
                style: TextStyle(
                  fontSize: T.fsMicro,
                  height: 1.2,
                  color: cs.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            if (err) ...[
              const SizedBox(width: 6),
              Icon(Icons.close, size: 14, color: cs.error),
            ],
          ],
        ),
      );
    }
    // 回复/思考:折叠成一行(锁定决策:长内容不撑页面),点开看全文
    final text = (e['text'] ?? '') as String;
    final label = kind == 'reply' ? '回复' : '思考';
    final openNow = _open.contains(i);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () =>
            setState(() => openNow ? _open.remove(i) : _open.add(i)),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    kind == 'reply'
                        ? Icons.chat_bubble_outline
                        : Icons.psychology_alt,
                    size: 14,
                    color: cs.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '$label · ${text.length}字',
                      style: TextStyle(
                        fontSize: T.fsLabel,
                        height: 1.3,
                        color: cs.onSurface,
                      ),
                    ),
                  ),
                  Icon(
                    openNow ? Icons.expand_less : Icons.expand_more,
                    size: 15,
                    color: cs.onSurfaceVariant,
                  ),
                ],
              ),
              if (openNow)
                Padding(
                  padding: const EdgeInsets.only(top: 4, left: 22),
                  child: SelectableText(
                    text,
                    style: TextStyle(
                      fontSize: T.fsLabel,
                      height: 1.45,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
