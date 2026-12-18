part of 'agent_manage_page.dart';

/// 表单草稿(由编辑底单收集,经 onSave 交给管理页发 POST /api/agent)
class AgentDraft {
  final String name;
  final String description;
  final String scope; // user | project
  final List<String> tools;
  final String model; // ''=继承父会话
  final String thinking; // ''=继承
  final bool readonly;
  final bool enabled;
  final String body;
  const AgentDraft({
    required this.name,
    required this.description,
    required this.scope,
    required this.tools,
    this.model = '',
    this.thinking = '',
    this.readonly = false,
    this.enabled = true,
    this.body = '',
  });
}

const _kAgentToolChips = [
  'read',
  'grep',
  'find',
  'ls',
  'bash',
  'write',
  'edit',
];
final _kAgentNameRe = RegExp(r'^[a-z0-9][a-z0-9_-]{0,31}$');

/// 新建 / 编辑子代理。编辑时名称与作用域锁定(改这两样等于换一个文件,删除重建)。
Future<void> showAgentEditSheet(
  BuildContext context, {
  AgentInfo? initial,
  required String scope,
  required Future<void> Function(AgentDraft, AgentInfo?) onSave,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  builder: (ctx) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
    child: _AgentEditSheet(initial: initial, scope: scope, onSave: onSave),
  ),
);

class _AgentEditSheet extends StatefulWidget {
  final AgentInfo? initial;
  final String scope;
  final Future<void> Function(AgentDraft, AgentInfo?) onSave;
  const _AgentEditSheet({
    this.initial,
    required this.scope,
    required this.onSave,
  });

  @override
  State<_AgentEditSheet> createState() => _AgentEditSheetState();
}

class _AgentEditSheetState extends State<_AgentEditSheet> {
  late final TextEditingController _name = TextEditingController(
    text: widget.initial?.name ?? '',
  );
  late final TextEditingController _desc = TextEditingController(
    text: widget.initial?.description ?? '',
  );
  late final TextEditingController _model = TextEditingController(
    text: widget.initial?.model ?? '',
  );
  late final TextEditingController _body = TextEditingController(
    text: widget.initial?.body ?? '',
  );
  late String _scope = widget.initial?.scope ?? widget.scope;
  late String _thinking = widget.initial?.thinking ?? '';
  late Set<String> _tools = _initialTools();
  late bool _readonly = widget.initial?.readonly ?? false;
  late bool _enabled = widget.initial?.enabled ?? true;
  bool _saving = false;
  final _formKey = GlobalKey<FormState>();

  Set<String> _initialTools() {
    final t = widget.initial?.tools ?? const [];
    if (t.isNotEmpty && !(widget.initial?.readonly ?? false)) return Set.of(t);
    return Set.of(AgentInfo.defaultTools); // 留空 / 只读:四件套
  }

  @override
  void dispose() {
    for (final c in [_name, _desc, _model, _body]) {
      c.dispose();
    }
    super.dispose();
  }

  /// 名称输入即转小写(长度不变,copyWith 保住光标位置)
  void _lowercaseName(String v) {
    final lower = v.toLowerCase();
    if (lower != v) {
      _name.value = _name.value.copyWith(
        text: lower,
        composing: TextRange.empty,
      );
    }
  }

  Future<void> _submit() async {
    if (_saving) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final draft = AgentDraft(
      name: _name.text.trim(),
      description: _desc.text.trim(),
      scope: _scope,
      tools: _readonly ? List.of(AgentInfo.defaultTools) : _tools.toList(),
      model: _model.text.trim(),
      thinking: _thinking,
      readonly: _readonly,
      enabled: _enabled,
      body: _body.text,
    );
    setState(() => _saving = true);
    try {
      await widget.onSave(draft, widget.initial);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('保存失败:${describeAgentError(e)}')));
    }
  }

  InputDecoration _decoration(
    BuildContext context,
    String label, {
    String? hint,
  }) {
    final cs = Theme.of(context).colorScheme;
    return InputDecoration(
      labelText: label,
      hintText: hint,
      filled: true,
      fillColor: cs.surfaceContainerHighest.withValues(alpha: 0.35),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(T.rInner),
        borderSide: BorderSide.none,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final editing = widget.initial != null;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.9,
      ),
      child: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      editing ? '编辑子代理' : '新建子代理',
                      style: TextStyle(
                        fontSize: T.fsTitle,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _name,
                      enabled: !editing,
                      onChanged: _lowercaseName,
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(
                          RegExp('[a-zA-Z0-9_-]'),
                        ),
                      ],
                      decoration: _decoration(
                        context,
                        '名称',
                        hint: '小写字母/数字/连字符,如 doc-review',
                      ),
                      validator: (v) {
                        final s = (v ?? '').trim();
                        if (s.isEmpty) return '起个名字';
                        if (!_kAgentNameRe.hasMatch(s)) {
                          return '只允许小写字母数字开头,长度 ≤32';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 10),
                    TextFormField(
                      controller: _desc,
                      minLines: 2,
                      maxLines: 4,
                      decoration: _decoration(
                        context,
                        '描述',
                        hint: '它擅长什么、什么时候该调用(必填)',
                      ),
                      validator: (v) =>
                          (v ?? '').trim().isEmpty ? '写一句它擅长什么' : null,
                    ),
                    const SizedBox(height: 10),
                    if (!editing) ...[
                      SizedBox(
                        width: double.infinity,
                        child: SegmentedButton<String>(
                          segments: const [
                            ButtonSegment(value: 'user', label: Text('全局')),
                            ButtonSegment(value: 'project', label: Text('本项目')),
                          ],
                          selected: {_scope},
                          showSelectedIcon: false,
                          onSelectionChanged: (set) =>
                              setState(() => _scope = set.first),
                        ),
                      ),
                      const SizedBox(height: 10),
                    ],
                    Wrap(
                      spacing: 6,
                      runSpacing: 0,
                      children: [
                        for (final t in _kAgentToolChips)
                          FilterChip(
                            label: Text(
                              t,
                              style: TextStyle(fontSize: T.fsMicro),
                            ),
                            selected: _readonly || _tools.contains(t),
                            showCheckmark: false,
                            visualDensity: VisualDensity.compact,
                            onSelected: _readonly
                                ? null // 只读固定四件套,其余工具禁选
                                : (on) => setState(
                                    () => on ? _tools.add(t) : _tools.remove(t),
                                  ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: Text(
                        '只读模式',
                        style: TextStyle(
                          fontSize: T.fsLabel,
                          color: cs.onSurface,
                        ),
                      ),
                      subtitle: Text(
                        '只保留 read/grep/find/ls,纯调研场景最安全',
                        style: TextStyle(
                          fontSize: T.fsMicro,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      value: _readonly,
                      onChanged: (v) => setState(() {
                        _readonly = v;
                        if (v) _tools = Set.of(AgentInfo.defaultTools);
                      }),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: Text(
                        '启用',
                        style: TextStyle(
                          fontSize: T.fsLabel,
                          color: cs.onSurface,
                        ),
                      ),
                      subtitle: Text(
                        '禁用后 pi 不会再发现这个子代理',
                        style: TextStyle(
                          fontSize: T.fsMicro,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      value: _enabled,
                      onChanged: (v) => setState(() => _enabled = v),
                    ),
                    const SizedBox(height: 6),
                    TextFormField(
                      controller: _model,
                      decoration: _decoration(
                        context,
                        '模型',
                        hint: '留空 = 继承父会话',
                      ),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: SegmentedButton<String>(
                        segments: const [
                          ButtonSegment(value: '', label: Text('继承')),
                          ButtonSegment(value: 'off', label: Text('关')),
                          ButtonSegment(value: 'low', label: Text('低')),
                          ButtonSegment(value: 'medium', label: Text('中')),
                          ButtonSegment(value: 'high', label: Text('高')),
                        ],
                        selected: {_thinking},
                        showSelectedIcon: false,
                        onSelectionChanged: (set) =>
                            setState(() => _thinking = set.first),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextFormField(
                      controller: _body,
                      minLines: 6,
                      maxLines: 12,
                      decoration: _decoration(
                        context,
                        '正文',
                        hint: '写给子代理的系统提示(Markdown)',
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 12),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: _saving ? null : _submit,
                  child: Text(_saving ? '保存中…' : '保存'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
