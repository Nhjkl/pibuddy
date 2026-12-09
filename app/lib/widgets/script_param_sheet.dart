// 「参数表单」底部面板:点带参按钮后先填参数/选项(预填上次用的值),确认才运行。
part of 'script_button.dart';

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
