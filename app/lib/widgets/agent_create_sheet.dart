part of 'agent_manage_page.dart';

/// 模型下拉项:/api/models 的 id + 展示名(name 为空回退 id)
class AgentModelOpt {
  final String id;
  final String label;
  const AgentModelOpt({required this.id, required this.label});
}

/// AI 极简创建底单:一句话描述 + 可选模型/思考,其余字段(name/tools/body 等)由服务端
/// 一次性零工具小会话生成并直接落盘。生成可能要几十秒:提交后按钮转圈禁用;
/// 成功关底单(管理页已用响应刷新),失败 SnackBar 留在原地改描述重试。
Future<void> showAgentCreateSheet(
  BuildContext context, {
  required String scope,
  required List<AgentModelOpt> models,
  required Future<String?> Function(String prompt, String model, String thinking) onGenerate,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  builder: (ctx) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
    child: _AgentCreateSheet(scope: scope, models: models, onGenerate: onGenerate),
  ),
);

class _AgentCreateSheet extends StatefulWidget {
  final String scope;
  final List<AgentModelOpt> models;
  final Future<String?> Function(String prompt, String model, String thinking) onGenerate;
  const _AgentCreateSheet({required this.scope, required this.models, required this.onGenerate});

  @override
  State<_AgentCreateSheet> createState() => _AgentCreateSheetState();
}

class _AgentCreateSheetState extends State<_AgentCreateSheet> {
  final _prompt = TextEditingController();
  String _model = ''; // ''=继承父会话
  String _thinking = ''; // ''=继承
  bool _busy = false;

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
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(T.rInner), borderSide: BorderSide.none),
    );
  }

  Future<void> _go() async {
    if (_busy || _prompt.text.trim().isEmpty) return;
    setState(() => _busy = true);
    String? err;
    try {
      err = await widget.onGenerate(_prompt.text.trim(), _model, _thinking);
    } catch (e) {
      err = '$e';
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (err == null) {
      Navigator.pop(context);
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('生成失败:$err')));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final canGo = !_busy && _prompt.text.trim().isNotEmpty;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.9),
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
                        style: TextStyle(fontSize: T.fsTitle, fontWeight: FontWeight.w700, color: cs.onSurface),
                      ),
                      const Spacer(),
                      Text(
                        widget.scope == 'project' ? '创建到:本项目' : '创建到:全局',
                        style: TextStyle(fontSize: T.fsMicro, color: cs.onSurfaceVariant),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _prompt,
                    enabled: !_busy,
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
                        DropdownMenuItem(value: m.id, child: Text(m.label, overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: _busy ? null : (v) => setState(() => _model = v ?? ''),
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
                      onSelectionChanged: _busy ? null : (set) => setState(() => _thinking = set.first),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '名称、描述、工具与正文由 AI 生成,创建后可在行内「编辑」微调。',
                    style: TextStyle(fontSize: T.fsMicro, color: cs.onSurfaceVariant),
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
                onPressed: canGo ? _go : null,
                icon: _busy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.auto_awesome_rounded, size: 18),
                label: Text(_busy ? '生成中,可能要几十秒…' : 'AI 生成并创建'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
