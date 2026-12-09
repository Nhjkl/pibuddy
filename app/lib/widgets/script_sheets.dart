// 四个底部面板:管理 / 参数表单 / 产物历史 / 运行卡,以及只被它们用到的 helper。
part of 'script_button.dart';

class _ManageSheet extends StatefulWidget {
  final ChatController c;

  /// 打开管理页时的页面 context:二级菜单必须挂在页面上——
  /// 弹层自己的 context 随 pop 卸载,二级菜单里读 MediaQuery 直接崩
  /// (「带参数运行」「最近一次运行」曾因此必崩,review 2026-12-08 #1)
  final BuildContext pageContext;
  const _ManageSheet({required this.c, required this.pageContext});
  @override
  State<_ManageSheet> createState() => _ManageSheetState();
}

class _ManageSheetState extends State<_ManageSheet> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final sc = widget.c.scripts;
    final all = sc.scripts;
    final q = _q.trim().toLowerCase();
    final list = q.isEmpty
        ? all
        : all
              .where(
                (s) => '${s.title} ${s.desc} ${s.group} ${s.file}'
                    .toLowerCase()
                    .contains(q),
              )
              .toList();
    // 分组:按 @group 首次出现顺序,未分组的归「其它」;整体只有一组时省组头
    final order = <String>[];
    final byGroup = <String, List<PbScript>>{};
    for (final s in list) {
      final g = s.group.isEmpty ? '其它' : s.group;
      if (!byGroup.containsKey(g)) {
        byGroup[g] = [];
        order.add(g);
      }
      byGroup[g]!.add(s);
    }
    final showHeaders =
        order.length > 1 || (order.length == 1 && order.first != '其它');
    // 双列卡宽:屏宽 - 左右 16×2 - 列间 8
    final cardW = (MediaQuery.sizeOf(context).width - 32 - 8) / 2;
    return SafeArea(
      child: ConstrainedBox(
        // 按钮多时限高滚动,防 Column 溢出
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.72,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '管理按钮',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                        Text(
                          all.isEmpty
                              ? '还没有任何按钮'
                              : '${all.length} 个 · 改 / 删交给 AI',
                          style: TextStyle(
                            fontSize: T.fsMicro,
                            color: p.thinking,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (all.isNotEmpty)
                    IconButton(
                      tooltip: '重新扫描',
                      icon: const Icon(Icons.refresh_rounded, size: 20),
                      onPressed: () => sc.refresh(
                        widget.c.api,
                        widget.c.cwdPath,
                        force: true,
                      ),
                    ),
                ],
              ),
            ),
            if (all.length >= 8)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                child: TextField(
                  onChanged: (v) => setState(() => _q = v),
                  style: const TextStyle(fontSize: T.fsBody),
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: const Icon(Icons.search_rounded, size: 18),
                    hintText: '搜索按钮…',
                    hintStyle: TextStyle(
                      fontSize: T.fsMicro,
                      color: p.thinking,
                    ),
                    filled: true,
                    fillColor: p.codeBg,
                    contentPadding: const EdgeInsets.symmetric(vertical: 10),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(T.rInner),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
            if (all.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
                child: Column(
                  children: [
                    Icon(Icons.widgets_outlined, size: 32, color: p.thinking),
                    const SizedBox(height: 8),
                    Text(
                      '本项目还没有快捷按钮',
                      style: const TextStyle(fontSize: T.fsBody),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.tonalIcon(
                      onPressed: sc.generatePrompt.isEmpty
                          ? null
                          : () {
                              Navigator.pop(context);
                              widget.c.input.text = sc.generatePrompt;
                              widget.c.send();
                            },
                      icon: const Icon(Icons.auto_awesome_rounded, size: 16),
                      label: const Text('让 AI 按规范生成'),
                    ),
                  ],
                ),
              )
            else
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.only(bottom: 8),
                  children: [
                    for (final g in order) ...[
                      if (showHeaders)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
                          child: Text(
                            g,
                            style: TextStyle(
                              fontSize: T.fsMicro,
                              fontWeight: FontWeight.w700,
                              color: p.thinking,
                            ),
                          ),
                        ),
                      // 双列卡片:一屏看得下更多按钮(原型拍板 b);组头下方空 4 再排
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final s in byGroup[g]!) _card(s, cardW),
                          ],
                        ),
                      ),
                    ],
                    if (list.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          '没有匹配「$_q」的按钮',
                          style: TextStyle(
                            fontSize: T.fsMicro,
                            color: p.thinking,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 双列管理卡(原型 manage-sheet b):类型图标+标题 / 标签行 / 底部状态+行内快捷钮。
  /// 点卡体进操作菜单(带参数跑、改、删、最近一次、复制路径),行内钮直达高频动作。
  Widget _card(PbScript s, double w) {
    final p = context.palette;
    final sc = widget.c.scripts;
    final running = sc.runningOf(s);
    final last = sc.lastRunOf(s);
    final iconColor = s.isOpen ? p.tool : (s.isSend ? p.thinking : p.accent);
    void closeThen(void Function(BuildContext page) go) {
      Navigator.pop(context);
      final page = widget.pageContext; // 二级页挂页面 context,弹层即将卸载
      if (!page.mounted) return;
      go(page);
    }

    Widget act(IconData i, String sem, Color c, VoidCallback on) => Semantics(
      button: true,
      label: sem,
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: on,
        child: SizedBox(
          width: 30,
          height: 30,
          child: Icon(i, size: 15, color: c),
        ),
      ),
    );

    return SizedBox(
      width: w,
      child: Material(
        color: p.fillSubtle,
        borderRadius: BorderRadius.circular(T.rCard),
        child: InkWell(
          borderRadius: BorderRadius.circular(T.rCard),
          onTap: () => closeThen((page) => showScriptMenu(page, widget.c, s)),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(_iconFor(s), size: 16, color: iconColor),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        s.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: T.fsLabel,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(spacing: 4, runSpacing: 4, children: _tags(s)),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(child: _status(running, last)),
                    act(
                      Icons.play_arrow_rounded,
                      '运行 ${s.title}',
                      iconColor,
                      () => closeThen((page) => tapScript(page, widget.c, s)),
                    ),
                    act(
                      Icons.edit_outlined,
                      '修改按钮 ${s.title}',
                      p.tool,
                      () => closeThen(
                        (_) => _prefill(
                          widget.c,
                          '请修改项目快捷按钮「${s.title}」(脚本 ${s.file}):',
                        ),
                      ),
                    ),
                    act(
                      Icons.delete_outline_rounded,
                      '删除按钮 ${s.title}',
                      p.danger,
                      () => closeThen(
                        (_) => _prefill(
                          widget.c,
                          '请删除项目快捷按钮「${s.title}」及脚本文件 ${s.file}。',
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 标签行:类型 / 需确认(信息性,用 fsMicro 警示色)/ 参数数 / 产物数
  List<Widget> _tags(PbScript s) {
    final p = context.palette;
    Widget tag(String t, {Color? c, Color? bc, bool info = false}) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: bc ?? p.hairline),
      ),
      child: Text(
        t,
        style: TextStyle(
          fontSize: info ? T.fsMicro : T.fsMicroDecor,
          color: c ?? p.microInk,
        ),
      ),
    );
    return [
      tag(
        s.isRun
            ? '运行'
            : s.isSend
            ? '发送'
            : '打开',
      ),
      if (s.confirm.isNotEmpty)
        tag('需确认', c: p.warn, bc: p.warn.withValues(alpha: .4), info: true),
      if (s.params.isNotEmpty) tag('${s.params.length} 参数'),
      if (s.outputs.isNotEmpty) tag('产物 ${s.outputs.length}'),
    ];
  }

  /// 卡底状态:运行中小圆点(拍板:不描边不耗时)/ 上次结果+相对时间 / —
  Widget _status(ScriptRun? running, ScriptRun? last) {
    final p = context.palette;
    if (running != null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: p.accent, shape: BoxShape.circle),
          ),
          const SizedBox(width: 5),
          Text(
            '运行中',
            style: TextStyle(fontSize: T.fsMicro, color: p.accent),
          ),
        ],
      );
    }
    if (last != null) {
      final ok = last.ok;
      final icon = ok
          ? Icons.check_rounded
          : last.state == 'aborted'
          ? Icons.stop_circle_outlined
          : Icons.error_outline_rounded;
      final c = ok
          ? p.success
          : (last.state == 'aborted' ? p.thinking : p.danger);
      final t = last.endedAt > 0 ? last.endedAt : last.startedAt;
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: c),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              _ago(t, widget.c.serverSkewMs),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: T.fsMicro, color: c),
            ),
          ),
        ],
      );
    }
    return Text(
      '—',
      style: TextStyle(fontSize: T.fsMicro, color: p.microInk),
    );
  }
}

class _ParamSheet extends StatefulWidget {
  final PbScript s;
  final List<String>? last;
  const _ParamSheet({required this.s, this.last});
  @override
  State<_ParamSheet> createState() => _ParamSheetState();
}

class _ParamSheetState extends State<_ParamSheet> {
  late List<TextEditingController> _ctl;
  late List<String?> _picked;

  @override
  void initState() {
    super.initState();
    final last = widget.last;
    String lastOf(int i, String fallback) {
      if (last == null || i >= last.length || last[i].trim().isEmpty) {
        return fallback;
      }
      return last[i].trim();
    }

    _ctl = [
      for (var i = 0; i < widget.s.params.length; i++)
        TextEditingController(
          text: widget.s.params[i].choices.isEmpty
              ? lastOf(i, widget.s.params[i].defaultValue)
              : '',
        ),
    ];
    _picked = [
      for (var i = 0; i < widget.s.params.length; i++)
        widget.s.params[i].choices.contains(lastOf(i, ''))
            ? lastOf(i, '')
            : widget.s.params[i].choices.contains(
                widget.s.params[i].defaultValue,
              )
            ? widget.s.params[i].defaultValue
            : null,
    ];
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
      padding: EdgeInsets.fromLTRB(
        16,
        0,
        16,
        MediaQuery.viewInsetsOf(context).bottom + 16,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(_iconFor(s), size: 16, color: p.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  s.title,
                  style: TextStyle(
                    fontSize: T.fsBody,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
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
                args.add(
                  prm.choices.isEmpty
                      ? _ctl[i].text.trim()
                      // 与渲染一致(:624 选中态)和 skippable 同款 fallback:choices 无默认时提交第一项而不是空串
                      : (_picked[i] ??
                            (prm.choices.contains(prm.defaultValue)
                                ? prm.defaultValue
                                : prm.choices.first)),
                );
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
          Text(
            label,
            style: TextStyle(fontSize: T.fsLabel, fontWeight: FontWeight.w600),
          ),
          if (prm.desc.isNotEmpty)
            Text(
              prm.desc,
              style: TextStyle(fontSize: T.fsMicro, color: p.thinking),
            ),
          const SizedBox(height: 6),
          SegmentedButton<String>(
            segments: [
              for (final ch in prm.choices)
                ButtonSegment(value: ch, label: Text(ch)),
            ],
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
        helperText: [
          prm.desc,
          if (prm.hasDefault)
            '默认:${prm.defaultValue.isEmpty ? '(空)' : prm.defaultValue}',
        ].where((x) => x.isNotEmpty).join(' · '),
        helperMaxLines: 2,
        isDense: true,
      ),
    );
  }
}

String _fmtMs(int ms) => fmtMs(ms);

String _fmtSize(int n) => n >= 1048576
    ? '${(n / 1048576).toStringAsFixed(1)}M'
    : n >= 1024
    ? '${(n / 1024).toStringAsFixed(0)}K'
    : '${n}B';

String _tailLines(ScriptRun r, int n) =>
    (r.lines.length <= n ? r.lines : r.lines.sublist(r.lines.length - n))
        .map((l) => l.line)
        .join('\n');

String _recStateLabel(String s) {
  switch (s) {
    case 'running':
      return '运行中';
    case 'done':
      return '完成';
    case 'failed':
      return '失败';
    case 'aborted':
      return '已停止';
    case 'timeout':
      return '超时';
    default:
      return s;
  }
}

/// 相对时间;服务端毫秒时间戳,加钟差再算(与浮条/管理页同源)
String _ago(int serverMs, int skewMs) {
  final d = DateTime.now().millisecondsSinceEpoch + skewMs - serverMs;
  if (d < 60e3) {
    return '刚刚';
  }
  if (d < 3600e3) {
    return '${(d / 60e3).floor()} 分钟前';
  }
  if (d < 86400e3) {
    return '${(d / 3600e3).floor()} 小时前';
  }
  return '${(d / 86400e3).floor()} 天前';
}

/// 产物下载:白名单路由 + token,交给系统浏览器(runtime 卡/产物面板两处共用)
Future<void> _downloadOutput(
  BuildContext context,
  Api? api,
  String cwd,
  RunOutput o,
) async {
  if (api == null) return;
  final u = api.uri('/api/scripts/file', {
    'cwd': cwd,
    'path': o.path,
    'token': api.s.token,
  });
  await launchUrl(u, mode: LaunchMode.externalApplication);
}

class _OutputsSheet extends StatefulWidget {
  final ChatController c;
  const _OutputsSheet({required this.c});
  @override
  State<_OutputsSheet> createState() => _OutputsSheetState();
}

class _OutputsSheetState extends State<_OutputsSheet> {
  late final Future<List<OutputRec>> _future;

  @override
  void initState() {
    super.initState();
    final api = widget.c.api;
    final cwd = widget.c.cwdPath;
    _future = api == null
        ? Future.error(StateError('还没连接服务'))
        : fetchOutputs(api, cwd);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final skew = widget.c.serverSkewMs;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(T.sp4, T.sp2, T.sp4, T.sp4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.only(bottom: T.sp2),
              child: Text(
                '产物下载',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            FutureBuilder<List<OutputRec>>(
              future: _future,
              builder: (ctx, snap) {
                if (snap.connectionState != ConnectionState.done) {
                  return const SizedBox(
                    height: 120,
                    child: Center(child: CircularProgressIndicator()),
                  );
                }
                if (snap.hasError) {
                  return SizedBox(
                    height: 120,
                    child: Center(
                      child: Text(
                        '加载失败,下拉重试或稍后再看',
                        style: TextStyle(
                          color: p.thinking,
                          fontSize: T.fsLabel,
                        ),
                      ),
                    ),
                  );
                }
                final recs = snap.data ?? const <OutputRec>[];
                if (recs.isEmpty) {
                  return SizedBox(
                    height: 120,
                    child: Center(
                      child: Text(
                        '还没有产物记录\n跑带 @output 的按钮后会出现在这里',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: p.thinking,
                          fontSize: T.fsLabel,
                        ),
                      ),
                    ),
                  );
                }
                return Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final rec in recs) ...[
                        Padding(
                          padding: const EdgeInsets.only(
                            top: T.sp2,
                            bottom: T.sp1,
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  rec.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: T.fsLabel,
                                  ),
                                ),
                              ),
                              Text(
                                '${_ago(rec.startedAt, skew)} · ${_recStateLabel(rec.state)}',
                                style: TextStyle(
                                  color: p.thinking,
                                  fontSize: T.fsMicro,
                                ),
                              ),
                            ],
                          ),
                        ),
                        for (final o in rec.outputs)
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              Icons.insert_drive_file_outlined,
                              size: 20,
                              color: o.fresh ? p.success : p.thinking,
                            ),
                            title: Text(
                              '${o.name} · ${_fmtSize(o.size)}',
                              style: const TextStyle(fontSize: T.fsLabel),
                            ),
                            subtitle: o.rel.contains('/')
                                ? Text(
                                    o.rel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: T.fsMicro,
                                      fontFamily: 'monospace',
                                    ),
                                  )
                                : null,
                            trailing: o.exists
                                ? Icon(
                                    Icons.download_rounded,
                                    size: 20,
                                    color: p.accent,
                                  )
                                : Text(
                                    '已不在',
                                    style: TextStyle(
                                      color: p.thinking,
                                      fontSize: T.fsMicro,
                                    ),
                                  ),
                            onTap: o.exists
                                ? () => _downloadOutput(
                                    context,
                                    widget.c.api,
                                    rec.cwd,
                                    o,
                                  )
                                : null,
                          ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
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
