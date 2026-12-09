// 「运行卡」底部面板:某一次运行的状态行 + 步骤/日志/产物,运行中可停止。
part of 'script_button.dart';

class _RunSheet extends StatefulWidget {
  final ChatController c;
  final String runId;
  const _RunSheet({required this.c, required this.runId});
  @override
  State<_RunSheet> createState() => _RunSheetState();
}

class _RunSheetState extends State<_RunSheet> {
  Timer? _tick;

  ScriptRun? get run => widget.c.scripts[widget.runId];

  // 运行中每秒重建计时;结束停表(幂等,build 里调用)
  void _arm() {
    final running = run?.running == true;
    if (running && _tick == null) {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else if (!running && _tick != null) {
      _tick!.cancel();
      _tick = null;
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final r = run;
    if (r == null) {
      return const SizedBox(height: 120, child: Center(child: Text('运行记录已清理')));
    }
    _arm();
    final running = r.running;
    final elapsed = running
        ? DateTime.now().millisecondsSinceEpoch -
              r.startedAt +
              widget.c.serverSkewMs
        : r.ms;
    final color = running
        ? p.accent
        : r.ok
        ? p.success
        : r.state == 'aborted'
        ? p.thinking
        : p.danger;
    final api = widget.c.api;
    final script = widget.c.scripts.byId(r.scriptId);
    // 状态行:运行中=状态+实时耗时;结束后附步骤/产物数,一眼看到结果概要
    final statusText = running
        ? '${stateLabel(r)} · ${_fmtMs(elapsed < 0 ? 0 : elapsed)}'
        : [
            stateLabel(r),
            _fmtMs(r.ms),
            if (r.steps.isNotEmpty) '${r.steps.length} 步',
            if (r.outputs.isNotEmpty) '${r.outputs.length} 产物',
          ].join(' · ');
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        r.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: T.fsBody,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          if (running) ...[
                            SizedBox(
                              width: 10,
                              height: 10,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.5,
                                color: color,
                              ),
                            ),
                            const SizedBox(width: 6),
                          ],
                          Text(
                            statusText,
                            style: TextStyle(fontSize: T.fsMicro, color: color),
                          ),
                          if (running && r.detached)
                            Text(
                              ' · 连接断开,自动重连中',
                              style: TextStyle(
                                fontSize: T.fsMicroDecor,
                                color: p.thinking,
                              ),
                            ),
                          if (r.dropped > 0)
                            Text(
                              ' · 省略 ${r.dropped} 行',
                              style: TextStyle(
                                fontSize: T.fsMicroDecor,
                                color: p.thinking,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (running && api != null)
                  TextButton.icon(
                    onPressed: () => widget.c.scripts.stop(api, r.id),
                    icon: const Icon(Icons.stop_rounded, size: 16),
                    label: const Text('停止'),
                  )
                else
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('关闭'),
                  ),
              ],
            ),
          ),
          if (r.steps.isNotEmpty)
            SizedBox(
              height: 30,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  for (final st in r.steps)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Chip(
                        label: Text(
                          st,
                          style: TextStyle(fontSize: T.fsMicroDecor),
                        ),
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        backgroundColor: p.fillSubtle,
                        side: BorderSide.none,
                      ),
                    ),
                ],
              ),
            ),
          Expanded(
            child: Container(
              margin: const EdgeInsets.fromLTRB(12, 4, 12, 0),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: p.codeBg,
                borderRadius: BorderRadius.circular(T.rInner),
              ),
              child: r.lines.isEmpty && running
                  ? Center(
                      child: Text(
                        '等待输出…',
                        style: TextStyle(
                          fontSize: T.fsMicro,
                          color: p.thinking,
                        ),
                      ),
                    )
                  : !running
                  ? _StepLogs(r: r) // 结束后按 ## 步骤折叠,默认只展开最后一步
                  : ListView.builder(
                      reverse: true,
                      itemCount: r.lines.length,
                      itemBuilder: (_, i) {
                        final l = r.lines[r.lines.length - 1 - i];
                        return SelectableText(
                          l.line,
                          style: TextStyle(
                            fontSize: T.fsMicro,
                            height: 1.35,
                            fontFamily: 'monospace',
                            color: l.s == 'err' ? p.danger : p.tool,
                          ),
                        );
                      },
                    ),
            ),
          ),
          if (r.outputs.isNotEmpty)
            SizedBox(
              height: 40,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                children: [
                  for (final o in r.outputs) ...[
                    ActionChip(
                      avatar: Icon(
                        Icons.attach_file_rounded,
                        size: 14,
                        color: o.fresh ? p.success : p.thinking,
                      ),
                      label: Text(
                        '${o.name} · ${_fmtSize(o.size)}',
                        style: TextStyle(fontSize: T.fsMicro),
                      ),
                      visualDensity: VisualDensity.compact,
                      onPressed: () =>
                          _downloadOutput(context, widget.c.api, r.cwd, o),
                    ),
                    const SizedBox(width: 6),
                  ],
                ],
              ),
            ),
          if (!running && r.error.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  r.error,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: T.fsMicro, color: p.danger),
                ),
              ),
            ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 2, 8, 4),
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 4,
                children: [
                  if (running && r.detached && api != null)
                    TextButton.icon(
                      onPressed: () => widget.c.scripts.attach(api, r),
                      icon: const Icon(Icons.refresh_rounded, size: 16),
                      label: const Text('重连'),
                    ),
                  if (running && r.long && r.port > 0 && api != null)
                    TextButton.icon(
                      onPressed: kIsWeb
                          ? () => launchUrl(
                              Uri.parse(
                                'http://${Uri.parse(api.s.serverUrl).host}:${r.port}',
                              ),
                            )
                          : null,
                      icon: const Icon(Icons.open_in_browser_rounded, size: 16),
                      label: Text(kIsWeb ? '打开 :${r.port}' : '端口 ${r.port}'),
                    ),
                  if (!running && !r.ok && r.state != 'aborted')
                    TextButton.icon(
                      onPressed: () {
                        Navigator.pop(context);
                        _prefill(widget.c, scriptFailPrompt(widget.c, r));
                        widget.c.send();
                      },
                      icon: const Icon(Icons.auto_awesome_outlined, size: 16),
                      label: const Text('交给 AI'),
                    ),
                  if (!running && r.ok && (script?.then.isNotEmpty ?? false))
                    TextButton.icon(
                      onPressed: () {
                        Navigator.pop(context);
                        widget.c.input.text = script!.then;
                        widget.c.send();
                      },
                      icon: const Icon(
                        Icons.chat_bubble_outline_rounded,
                        size: 16,
                      ),
                      label: const Text('告诉 AI'),
                    ),
                  if (r.logFile.isNotEmpty)
                    TextButton.icon(
                      onPressed: () =>
                          Clipboard.setData(ClipboardData(text: r.logFile)),
                      icon: const Icon(Icons.copy_rounded, size: 16),
                      label: const Text('日志路径'),
                    ),
                  if (r.lines.length > 3)
                    TextButton.icon(
                      onPressed: () => Clipboard.setData(
                        ClipboardData(text: _tailLines(r, 50)),
                      ),
                      icon: const Icon(Icons.plagiarism_outlined, size: 16),
                      label: const Text('复制尾部 50 行'),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // 产物下载:服务端按 @output 白名单放行;web 直接下,Android 走浏览器
}

String _fmtMs(int ms) => fmtMs(ms);

String _tailLines(ScriptRun r, int n) =>
    (r.lines.length <= n ? r.lines : r.lines.sublist(r.lines.length - n))
        .map((l) => l.line)
        .join('\n');
