// 「运行卡」的纯渲染段:状态行 / 步骤 chip / 日志区 / 产物 chip / 底部按钮条。
// 每秒重建的 Timer 留在 script_run_sheet.dart 的 _RunSheetState;这里只收值与回调。
part of 'script_button.dart';

/// 状态行:运行中=状态+实时耗时;结束后附步骤/产物数,一眼看到结果概要。
/// 右侧:运行中且在线=「停止」,否则「关闭」
class _RunSheetHeader extends StatelessWidget {
  final ScriptRun r;
  final int skewMs; // 本机与服务端钟差:startedAt 是服务端时间戳
  final VoidCallback? onStop; // null = 不在运行或离线,换成「关闭」
  final VoidCallback onClose;
  const _RunSheetHeader({
    required this.r,
    required this.skewMs,
    required this.onStop,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final running = r.running;
    final elapsed = running
        ? DateTime.now().millisecondsSinceEpoch - r.startedAt + skewMs
        : r.ms;
    final color = running
        ? p.accent
        : r.ok
        ? p.success
        : r.state == 'aborted'
        ? p.thinking
        : p.danger;
    final statusText = running
        ? '${stateLabel(r)} · ${_fmtMs(elapsed < 0 ? 0 : elapsed)}'
        : [
            stateLabel(r),
            _fmtMs(r.ms),
            if (r.steps.isNotEmpty) '${r.steps.length} 步',
            if (r.outputs.isNotEmpty) '${r.outputs.length} 产物',
          ].join(' · ');
    return Padding(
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
          if (onStop != null)
            TextButton.icon(
              onPressed: onStop,
              icon: const Icon(Icons.stop_rounded, size: 16),
              label: const Text('停止'),
            )
          else
            TextButton(onPressed: onClose, child: const Text('关闭')),
        ],
      ),
    );
  }
}

/// 步骤 chip 横排(服务端按 ## 标题切步)
class _RunSheetSteps extends StatelessWidget {
  final List<String> steps;
  const _RunSheetSteps({required this.steps});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return SizedBox(
      height: 30,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        children: [
          for (final st in steps)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Chip(
                label: Text(st, style: TextStyle(fontSize: T.fsMicroDecor)),
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                backgroundColor: p.fillSubtle,
                side: BorderSide.none,
              ),
            ),
        ],
      ),
    );
  }
}

/// 日志区:运行中 reverse 列表自动贴底(空时占位「等待输出…」);结束后换成按步骤折叠的 _StepLogs
class _RunSheetLog extends StatelessWidget {
  final ScriptRun r;
  final bool running;
  const _RunSheetLog({required this.r, required this.running});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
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
                style: TextStyle(fontSize: T.fsMicro, color: p.thinking),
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
    );
  }
}

/// 产物 chip:点按走系统浏览器下载(服务端按 @output 白名单放行)
class _RunSheetOutputs extends StatelessWidget {
  final List<RunOutput> outputs;
  final ValueChanged<RunOutput> onDownload;
  const _RunSheetOutputs({required this.outputs, required this.onDownload});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
        children: [
          for (final o in outputs) ...[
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
              onPressed: () => onDownload(o),
            ),
            const SizedBox(width: 6),
          ],
        ],
      ),
    );
  }
}

/// 底部按钮条,按运行状态条件出现:重连 / 打开端口 / 交给 AI(失败)/ 告诉 AI(then 提示词)/
/// 日志路径 / 复制尾部;「交给 AI」「告诉 AI」先关面板再填输入框并发送
class _RunSheetActions extends StatelessWidget {
  final ChatController c;
  final ScriptRun r;
  final Api? api;
  final PbScript? script; // 「告诉 AI」要它的 then 提示词
  final VoidCallback onClose;
  const _RunSheetActions({
    required this.c,
    required this.r,
    required this.api,
    required this.script,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final api = this.api;
    final running = r.running;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 2, 8, 4),
        child: Wrap(
          alignment: WrapAlignment.end,
          spacing: 4,
          children: [
            if (running && r.detached && api != null)
              TextButton.icon(
                onPressed: () => c.scripts.attach(api, r),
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
                  onClose();
                  _prefill(c, scriptFailPrompt(c, r));
                  c.send();
                },
                icon: const Icon(Icons.auto_awesome_outlined, size: 16),
                label: const Text('交给 AI'),
              ),
            if (!running && r.ok && (script?.then.isNotEmpty ?? false))
              TextButton.icon(
                onPressed: () {
                  onClose();
                  c.input.text = script!.then;
                  c.send();
                },
                icon: const Icon(Icons.chat_bubble_outline_rounded, size: 16),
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
                onPressed: () =>
                    Clipboard.setData(ClipboardData(text: _tailLines(r, 50))),
                icon: const Icon(Icons.plagiarism_outlined, size: 16),
                label: const Text('复制尾部 50 行'),
              ),
          ],
        ),
      ),
    );
  }
}
