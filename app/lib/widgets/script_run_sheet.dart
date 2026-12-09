// 「运行卡」底部面板:某一次运行的状态行 + 步骤/日志/产物,运行中可停止。
// 各渲染段(状态行/步骤/日志/产物/按钮条)在 script_run_sheet_parts.dart。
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
    final api = widget.c.api;
    final script = widget.c.scripts.byId(r.scriptId);
    void close() => Navigator.pop(context);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        children: [
          _RunSheetHeader(
            r: r,
            skewMs: widget.c.serverSkewMs,
            onStop: running && api != null
                ? () => widget.c.scripts.stop(api, r.id)
                : null,
            onClose: close,
          ),
          if (r.steps.isNotEmpty) _RunSheetSteps(steps: r.steps),
          Expanded(
            child: _RunSheetLog(r: r, running: running),
          ),
          if (r.outputs.isNotEmpty)
            _RunSheetOutputs(
              outputs: r.outputs,
              onDownload: (o) => _downloadOutput(context, api, r.cwd, o),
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
          _RunSheetActions(
            c: widget.c,
            r: r,
            api: api,
            script: script,
            onClose: close,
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
