part of 'agent_manage_page.dart';

/// 模型下拉项:/api/models 的 id + 展示名(name 为空回退 id)
class AgentModelOpt {
  final String id;
  final String label;
  const AgentModelOpt({required this.id, required this.label});
}

/// AI 极简创建底单:一句话描述 + 可选模型/思考 → 组装成提示词回传给上层。
/// 上层新开临时会话并直接发送(生成过程在会话里全程可见,AI 自己写文件),
/// 本底单只负责拼提示词,不调任何接口。
Future<String?> showAgentCreateSheet(
  BuildContext context, {
  required String scope,
  required String targetDir,
  required List<AgentModelOpt> models,
}) => showModalBottomSheet<String>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  builder: (ctx) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
    child: _AgentCreateSheet(
      scope: scope,
      targetDir: targetDir,
      models: models,
    ),
  ),
);

class _AgentCreateSheet extends StatefulWidget {
  final String scope;
  final String targetDir;
  final List<AgentModelOpt> models;
  const _AgentCreateSheet({
    required this.scope,
    required this.targetDir,
    required this.models,
  });

  @override
  State<_AgentCreateSheet> createState() => _AgentCreateSheetState();
}

class _AgentCreateSheetState extends State<_AgentCreateSheet> {
  final _prompt = TextEditingController();
  String _model = ''; // ''=继承父会话
  String _thinking = ''; // ''=继承

  @override
  void dispose() {
    _prompt.dispose();
    super.dispose();
  }

  InputDecoration _deco(BuildContext context, String label, {String? hint}) {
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

  // 目标目录/模型/思考都写死进提示词;会话里的 AI 只负责起名、写正文并落盘
  String _composedPrompt() {
    final desc = _prompt.text.trim();
    final model = _model.isEmpty ? '省略 model 行(继承父会话)' : 'model: $_model';
    final think = _thinking.isEmpty
        ? '省略 thinking 行(继承默认)'
        : 'thinking: $_thinking';
    return '请帮我创建一个 Pi 子代理定义文件,写到 ${widget.targetDir} 目录,文件名为 <name>.md。\n\n'
        '需求描述:\n$desc\n\n'
        '文件格式:YAML frontmatter + 正文。frontmatter 字段:\n'
        '- name: 小写字母/数字/-/_,字母或数字开头,不超过 32 字符,体现职责\n'
        '- description: 一句中文,说明它负责什么、什么时候该委派给它(不超过 500 字)\n'
        '- tools: 从 read,grep,find,ls,bash,write,edit 里按需选;纯调研/审查类给 read,grep,find,ls\n'
        '- readonly: 纯调研/审查/规划类加 readonly: true\n'
        '- $model;$think;enabled: true\n\n'
        '正文是子代理的 system prompt,500~2000 字中文:写清角色目标、工作步骤、输出格式、边界禁止事项。\n\n'
        '创建成功后回复一行「已创建 <name>」即可,不要创建其他文件。';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final canGo = _prompt.text.trim().isNotEmpty;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.9,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        'AI 创建子代理',
                        style: TextStyle(
                          fontSize: T.fsTitle,
                          fontWeight: FontWeight.w700,
                          color: cs.onSurface,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        widget.scope == 'project' ? '创建到:本项目' : '创建到:全局',
                        style: TextStyle(
                          fontSize: T.fsMicro,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _prompt,
                    minLines: 3,
                    maxLines: 5,
                    maxLength: 2000,
                    autofocus: true,
                    onChanged: (_) => setState(() {}),
                    decoration: _deco(
                      context,
                      '它负责什么',
                      hint: '例:审查我的代码改动,只读分析,输出问题清单',
                    ),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: _model,
                    decoration: _deco(context, '模型', hint: '留空 = 继承父会话'),
                    items: [
                      const DropdownMenuItem(value: '', child: Text('继承父会话')),
                      for (final m in widget.models)
                        DropdownMenuItem(
                          value: m.id,
                          child: Text(m.label, overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: (v) => setState(() => _model = v ?? ''),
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
                  const SizedBox(height: 8),
                  Text(
                    '提交后新开一个临时会话,AI 在里面生成并写入定义文件,全过程可见;写完可在行内「编辑」微调。',
                    style: TextStyle(
                      fontSize: T.fsMicro,
                      color: cs.onSurfaceVariant,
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
              child: FilledButton.icon(
                onPressed: canGo
                    ? () => Navigator.pop(context, _composedPrompt())
                    : null,
                icon: const Icon(Icons.auto_awesome_rounded, size: 18),
                label: const Text('AI 生成并创建'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
