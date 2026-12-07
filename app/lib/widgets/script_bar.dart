import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../chat_controller.dart';
import '../scripts.dart';
import '../tokens.dart';

/// 输入框上方的项目快捷按钮条(.agents/scripts 规范)。
/// 空态:单 chip「让 AI 生成」;非空:横向按钮条 + 「+」(补齐/自定义/刷新);
/// 点运行类按钮 → 参数表单 → 确认 → 运行卡(步骤/日志/产物/停止);长按 → 改/删/看日志(交给 AI)。
class ScriptBar extends StatelessWidget {
  final ChatController c;
  const ScriptBar(this.c, {super.key});

  @override
  Widget build(BuildContext context) {
    final sc = c.scripts;
    if (c.api == null) return const SizedBox.shrink();
    if (sc.scripts.isEmpty) {
      // 首拉中不闪;拉失败给重试
      if (sc.loading && sc.error == null) return const SizedBox.shrink();
      return _EmptyChip(c: c);
    }
    return SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 2, 12, 2),
        children: [
          for (final s in sc.scripts) ...[
            _ScriptChip(c: c, s: s),
            const SizedBox(width: 6),
          ],
          _AddChip(c: c),
        ],
      ),
    );
  }
}

/// 与输入卡 chip 同一套视觉(淡底胶囊 + ink),矮一档以省纵向空间
class _Pill extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String label;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final String? tooltip;
  final Widget? trailing;
  const _Pill({
    required this.icon,
    required this.iconColor,
    required this.label,
    this.onTap,
    this.onLongPress,
    this.tooltip,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final cs = Theme.of(context).colorScheme;
    final r = BorderRadius.circular(T.rChip);
    final w = Material(
      color: p.fillSubtle,
      borderRadius: r,
      child: InkWell(
        borderRadius: r,
        onTap: onTap,
        onLongPress: onLongPress,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 36),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 14, color: onTap == null ? p.thinking.withValues(alpha: .5) : iconColor),
                const SizedBox(width: 6),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: T.fsLabel, height: 1.2, fontWeight: FontWeight.w600, color: cs.onSurface),
                ),
                if (trailing != null) ...[const SizedBox(width: 4), trailing!],
              ],
            ),
          ),
        ),
      ),
    );
    return tooltip == null ? w : Tooltip(message: tooltip!, child: w);
  }
}

class _EmptyChip extends StatelessWidget {
  final ChatController c;
  const _EmptyChip({required this.c});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final busy = c.busy;
    final err = c.scripts.error;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      child: Align(
        alignment: Alignment.centerLeft,
        child: _Pill(
          icon: Icons.bolt_rounded,
          iconColor: p.accent,
          label: err != null ? '快捷按钮拉取失败 · 点击重试' : '这个项目还没有快捷按钮 · 让 AI 生成',
          tooltip: busy ? 'AI 正在运行,稍后再试' : err ?? '按 project-scripts 规范让 AI 为当前项目生成 dev/test/build 等按钮',
          onTap: busy
              ? null
              : () {
                  if (err != null) {
                    c.scripts.refresh(c.api, c.cwdPath, force: true);
                  } else {
                    c.generateScripts();
                  }
                },
        ),
      ),
    );
  }
}

IconData _iconFor(PbScript s) {
  if (s.isOpen) return Icons.open_in_new_rounded;
  if (s.isSend) return Icons.auto_awesome_outlined;
  return s.long ? Icons.bolt_rounded : Icons.play_arrow_rounded;
}

class _ScriptChip extends StatelessWidget {
  final ChatController c;
  final PbScript s;
  const _ScriptChip({required this.c, required this.s});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final sc = c.scripts;
    final run = sc.runningOf(s) ?? sc.lastRunOf(s);
    final running = run?.running ?? false;
    Widget? trailing;
    if (running) {
      trailing = SizedBox(
        width: 12,
        height: 12,
        child: CircularProgressIndicator(strokeWidth: 2, color: p.accent),
      );
    } else if (run != null) {
      trailing = Icon(run.ok ? Icons.check_rounded : Icons.close_rounded, size: 13, color: run.ok ? p.success : p.danger);
    }
    final tip = [
      s.desc,
      if (s.long && s.port > 0) '长驻 · 端口 ${s.port}',
      if (s.confirm.isNotEmpty) '需确认',
      if (s.params.isNotEmpty) '参数:${s.params.map((x) => x.name).join('/')}',
      if (s.outputs.isNotEmpty) '产物:${s.outputs.join(', ')}',
      '长按:改/删/看日志',
    ].where((x) => x.isNotEmpty).join('\n');
    return _Pill(
      icon: _iconFor(s),
      iconColor: s.isOpen ? p.tool : s.isSend ? p.thinking : p.accent,
      label: s.title,
      tooltip: tip,
      trailing: trailing,
      onTap: () => tapScript(context, c, s),
      onLongPress: () => showScriptMenu(context, c, s),
    );
  }
}

class _AddChip extends StatelessWidget {
  final ChatController c;
  const _AddChip({required this.c});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return _Pill(
      icon: Icons.add_rounded,
      iconColor: p.thinking,
      label: '按钮',
      tooltip: '补齐缺失 / 自定义 / 刷新',
      onTap: () => showAddMenu(context, c),
    );
  }
}

/// 点按钮的唯一入口:运行中 → 看运行卡;需参数 → 表单;需确认 → 对话框;然后启动并打开运行卡
Future<void> tapScript(BuildContext context, ChatController c, PbScript s) async {
  final api = c.api;
  if (api == null) return;
  final sc = c.scripts;
  final running = sc.runningOf(s);
  if (running != null) return showScriptRunSheet(context, c, running.id);

  if (s.isOpen) {
    final uri = Uri.tryParse(s.open);
    if (uri != null) await launchUrl(uri, mode: LaunchMode.externalApplication);
    return;
  }
  if (s.isSend) {
    if (s.prompt.isEmpty) return;
    c.input.text = s.prompt;
    await c.send();
    return;
  }

  var args = <String>[];
  if (s.params.isNotEmpty) {
    args = await showParamSheet(context, s) ?? <String>[];
    if (args.isEmpty) return;
  }
  if (s.confirm.isNotEmpty) {
    if (!context.mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认执行'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(s.confirm),
            const SizedBox(height: 8),
            Text(s.file, style: TextStyle(fontSize: T.fsMicro, color: ctx.palette.thinking)),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text('执行「${s.title}」')),
        ],
      ),
    );
    if (ok != true) return;
  }
  try {
    final run = await sc.start(api, c.cwdPath, s, args, confirmed: true);
    if (context.mounted) await showScriptRunSheet(context, c, run.id);
  } on ScriptException catch (e) {
    if (!context.mounted) return;
    if (e.runId != null) return showScriptRunSheet(context, c, e.runId!);
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(e.message)));
  }
}

/// 参数表单:按声明顺序;choices → 分段选择,否则文本框(helper = 说明 · 默认)
Future<List<String>?> showParamSheet(BuildContext context, PbScript s) {
  return showModalBottomSheet<List<String>>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .7),
    builder: (_) => _ParamSheet(s: s),
  );
}

class _ParamSheet extends StatefulWidget {
  final PbScript s;
  const _ParamSheet({required this.s});
  @override
  State<_ParamSheet> createState() => _ParamSheetState();
}

class _ParamSheetState extends State<_ParamSheet> {
  late List<TextEditingController> _ctl;
  late List<String?> _picked;

  @override
  void initState() {
    super.initState();
    _ctl = [for (final p in widget.s.params) TextEditingController(text: p.choices.isEmpty ? p.defaultValue : '')];
    _picked = [for (final p in widget.s.params) p.choices.contains(p.defaultValue) ? p.defaultValue : null];
  }

  @override
  void dispose() {
    for (final t in _ctl) {
      t.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final s = widget.s;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(16, 0, 16, MediaQuery.viewInsetsOf(context).bottom + 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Icon(_iconFor(s), size: 16, color: p.accent),
            const SizedBox(width: 8),
            Expanded(child: Text(s.title, style: TextStyle(fontSize: T.fsBody, fontWeight: FontWeight.w700))),
          ]),
          const SizedBox(height: 12),
          for (var i = 0; i < s.params.length; i++) ...[
            if (i > 0) const SizedBox(height: 12),
            _field(context, s.params[i], i),
          ],
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: () {
              final args = <String>[];
              for (var i = 0; i < s.params.length; i++) {
                final prm = s.params[i];
                args.add(prm.choices.isEmpty ? _ctl[i].text.trim() : (_picked[i] ?? prm.defaultValue));
              }
              Navigator.pop(context, args);
            },
            icon: const Icon(Icons.play_arrow_rounded, size: 18),
            label: Text(s.confirm.isNotEmpty ? '下一步' : '运行'),
          ),
        ],
      ),
    );
  }

  Widget _field(BuildContext context, PbParam prm, int i) {
    final p = context.palette;
    final label = '${prm.name}${prm.required ? ' *' : ''}';
    if (prm.choices.isNotEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: T.fsLabel, fontWeight: FontWeight.w600)),
          if (prm.desc.isNotEmpty) Text(prm.desc, style: TextStyle(fontSize: T.fsMicro, color: p.thinking)),
          const SizedBox(height: 6),
          SegmentedButton<String>(
            segments: [for (final ch in prm.choices) ButtonSegment(value: ch, label: Text(ch))],
            selected: {_picked[i] ?? prm.choices.first},
            showSelectedIcon: false,
            onSelectionChanged: (set) => setState(() => _picked[i] = set.first),
          ),
        ],
      );
    }
    return TextField(
      controller: _ctl[i],
      decoration: InputDecoration(
        labelText: label,
        helperText: [prm.desc, if (prm.defaultValue.isNotEmpty) '默认:${prm.defaultValue}'].where((x) => x.isNotEmpty).join(' · '),
        helperMaxLines: 2,
        isDense: true,
      ),
    );
  }
}

/// 「+」:补齐缺失(发给 AI,附现有清单)/ 自定义一个(预填让用户补说明)/ 刷新
Future<void> showAddMenu(BuildContext context, ChatController c) async {
  final p = context.palette;
  final sc = c.scripts;
  await showModalBottomSheet(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: Icon(Icons.auto_awesome_outlined, color: p.thinking),
            title: const Text('让 AI 补齐缺失的按钮'),
            subtitle: const Text('重新扫描项目,只补不删'),
            onTap: () {
              Navigator.pop(ctx);
              if (c.busy) {
                ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('AI 正在运行,稍后再试')));
                return;
              }
              c.generateScripts(regenerate: true);
            },
          ),
          ListTile(
            leading: Icon(Icons.edit_outlined, color: p.tool),
            title: const Text('自定义一个按钮'),
            subtitle: const Text('告诉 AI 要什么,它按规范写脚本'),
            onTap: () {
              Navigator.pop(ctx);
              _prefill(c, '加一个项目按钮:');
            },
          ),
          ListTile(
            leading: Icon(Icons.refresh_rounded, color: p.thinking),
            title: const Text('刷新'),
            subtitle: Text(sc.dir.isEmpty ? '扫描 .agents/scripts' : sc.dir, maxLines: 1, overflow: TextOverflow.ellipsis),
            onTap: () {
              Navigator.pop(ctx);
              sc.refresh(c.api, c.cwdPath, force: true);
            },
          ),
        ],
      ),
    ),
  );
}

void _prefill(ChatController c, String text) {
  c.input.text = text;
  c.input.selection = TextSelection.collapsed(offset: c.input.text.length);
}

/// 长按按钮:改 / 删 / 看最近日志 / 复制路径(改与删都是把要求交给 AI,脚本由 AI 维护)
Future<void> showScriptMenu(BuildContext context, ChatController c, PbScript s) async {
  final p = context.palette;
  final last = c.scripts.runningOf(s) ?? c.scripts.lastRunOf(s);
  await showModalBottomSheet(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            title: Text(s.title, style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(s.file, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: T.fsMicro, fontFamily: 'monospace')),
          ),
          if (s.isRun)
            ListTile(
              leading: Icon(Icons.edit_outlined, color: p.tool),
              title: const Text('改这个按钮'),
              subtitle: const Text('告诉 AI 要改什么'),
              onTap: () {
                Navigator.pop(ctx);
                _prefill(c, '请修改项目快捷按钮「${s.title}」(脚本 ${s.file}):');
              },
            ),
          ListTile(
            leading: Icon(Icons.delete_outline_rounded, color: p.danger),
            title: const Text('删掉这个按钮'),
            onTap: () {
              Navigator.pop(ctx);
              _prefill(c, '请删除项目快捷按钮「${s.title}」及脚本文件 ${s.file}。');
            },
          ),
          if (last != null)
            ListTile(
              leading: Icon(Icons.receipt_long_outlined, color: p.thinking),
              title: Text(last.running ? '查看运行' : '最近一次运行'),
              subtitle: Text(last.running ? '运行中' : '${stateLabel(last)} · ${last.logFile}', maxLines: 1, overflow: TextOverflow.ellipsis),
              onTap: () {
                Navigator.pop(ctx);
                showScriptRunSheet(context, c, last.id);
              },
            ),
          ListTile(
            leading: Icon(Icons.copy_rounded, color: p.thinking),
            title: const Text('复制脚本路径'),
            onTap: () {
              Navigator.pop(ctx);
              Clipboard.setData(ClipboardData(text: s.file));
            },
          ),
        ],
      ),
    ),
  );
}

String stateLabel(ScriptRun r) {
  switch (r.state) {
    case 'running':
      return '运行中';
    case 'done':
      return '完成';
    case 'failed':
      return '失败${r.code != null ? '(${r.code})' : ''}';
    case 'aborted':
      return '已停止';
    case 'timeout':
      return '超时';
  }
  return r.state;
}

String _fmtMs(int ms) {
  final s = ms ~/ 1000;
  if (s < 60) return '${s}s';
  final m = s ~/ 60;
  return m >= 60 ? '${m ~/ 60}h${m % 60}m' : '${m}m${s % 60}s';
}

String _fmtSize(int n) => n >= 1048576 ? '${(n / 1048576).toStringAsFixed(1)}M' : n >= 1024 ? '${(n / 1024).toStringAsFixed(0)}K' : '${n}B';

/// 运行卡:状态 + 计时 / 步骤 chip / 日志(reverse 列表自动贴底)/ 产物 / 停止·重连·交给 AI
Future<void> showScriptRunSheet(BuildContext context, ChatController c, String runId) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .78),
    builder: (_) => ListenableBuilder(listenable: c, builder: (_, _) => _RunSheet(c: c, runId: runId)),
  );
}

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
    final elapsed = running ? DateTime.now().millisecondsSinceEpoch - r.startedAt + widget.c.serverSkewMs : r.ms;
    final color = running ? p.accent : r.ok ? p.success : r.state == 'aborted' ? p.thinking : p.danger;
    final api = widget.c.api;
    final script = widget.c.scripts.byId(r.scriptId);
    final lastLine = r.lines.isEmpty ? '' : r.lines.last.line;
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
                      Text(r.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: T.fsBody, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 2),
                      Row(children: [
                        if (running) ...[
                          SizedBox(width: 10, height: 10, child: CircularProgressIndicator(strokeWidth: 1.5, color: color)),
                          const SizedBox(width: 6),
                        ],
                        Text('${stateLabel(r)} · ${_fmtMs(elapsed < 0 ? 0 : elapsed)}', style: TextStyle(fontSize: T.fsMicro, color: color)),
                        if (running && r.detached) Text(' · 连接断开,自动重连中', style: TextStyle(fontSize: T.fsMicroDecor, color: p.thinking)),
                        if (r.dropped > 0) Text(' · 省略 ${r.dropped} 行', style: TextStyle(fontSize: T.fsMicroDecor, color: p.thinking)),
                      ]),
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
                  TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭')),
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
                        label: Text(st, style: TextStyle(fontSize: T.fsMicroDecor)),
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
              decoration: BoxDecoration(color: p.codeBg, borderRadius: BorderRadius.circular(T.rInner)),
              child: r.lines.isEmpty && running
                  ? Center(child: Text('等待输出…', style: TextStyle(fontSize: T.fsMicro, color: p.thinking)))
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
                      avatar: Icon(Icons.attach_file_rounded, size: 14, color: o.fresh ? p.success : p.thinking),
                      label: Text('${o.name} · ${_fmtSize(o.size)}', style: TextStyle(fontSize: T.fsMicro)),
                      visualDensity: VisualDensity.compact,
                      onPressed: () => _download(context, r, o),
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
                child: Text(r.error, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: T.fsMicro, color: p.danger)),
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
                      onPressed: kIsWeb ? () => launchUrl(Uri.parse('http://${Uri.parse(api.s.serverUrl).host}:${r.port}')) : null,
                      icon: const Icon(Icons.open_in_browser_rounded, size: 16),
                      label: Text(kIsWeb ? '打开 :${r.port}' : '端口 ${r.port}'),
                    ),
                  if (!running && !r.ok && r.state != 'aborted')
                    TextButton.icon(
                      onPressed: () {
                        Navigator.pop(context);
                        _prefill(
                          widget.c,
                          '按钮「${r.title}」运行失败(${stateLabel(r)}),完整日志在 ${r.logFile}${script == null ? '' : ',脚本 ${script.file}'},最后一行输出:\n$lastLine\n请分析原因并修复脚本。',
                        );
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
                      icon: const Icon(Icons.chat_bubble_outline_rounded, size: 16),
                      label: const Text('告诉 AI'),
                    ),
                  if (r.logFile.isNotEmpty)
                    TextButton.icon(
                      onPressed: () => Clipboard.setData(ClipboardData(text: r.logFile)),
                      icon: const Icon(Icons.copy_rounded, size: 16),
                      label: const Text('日志路径'),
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
  Future<void> _download(BuildContext context, ScriptRun r, RunOutput o) async {
    final api = widget.c.api;
    if (api == null) return;
    final u = api.uri('/api/scripts/file', {'cwd': r.cwd, 'path': o.path, 'token': api.s.token});
    await launchUrl(u, mode: LaunchMode.externalApplication);
  }
}
