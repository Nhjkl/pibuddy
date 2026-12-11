import 'package:flutter/material.dart';

import '../skill_prompts.dart';
import '../tokens.dart';

/// 「新建 skill」:只收 名称 + 一句话用途 + 生效范围,拼成提示词交给会话里的 AI 去写
/// SKILL.md(App 不做编辑器)。返回值 = 提示词;取消返回 null。
class SkillCreateSheet extends StatefulWidget {
  final String cwd;
  final bool trusted; // 项目未受信时「本项目」不可选:Pi 不会加载未受信目录里的 skill
  final List<String> existing; // 已有名字,重名直接拦
  const SkillCreateSheet({
    super.key,
    required this.cwd,
    required this.trusted,
    required this.existing,
  });

  @override
  State<SkillCreateSheet> createState() => _SkillCreateSheetState();
}

class _SkillCreateSheetState extends State<SkillCreateSheet> {
  final _name = TextEditingController();
  final _purpose = TextEditingController();
  String _scope = 'user';

  @override
  void dispose() {
    _name.dispose();
    _purpose.dispose();
    super.dispose();
  }

  String get _n => _name.text.trim();
  String get _p => _purpose.text.trim();

  /// 名称错误;null = 合法
  String? get _nameError {
    final n = _n;
    if (n.isEmpty) return null;
    if (!RegExp(kSkillNameRe).hasMatch(n)) return '只能用小写字母、数字、连字符,且以字母或数字开头,≤64 位';
    if (widget.existing.contains(n)) return '已经有同名的 skill';
    return null;
  }

  bool get _valid => _n.isNotEmpty && _nameError == null && _p.isNotEmpty;

  void _submit() {
    if (!_valid) return;
    Navigator.pop(
      context,
      skillCreatePrompt(name: _n, purpose: _p, scope: _scope, cwd: widget.cwd),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      // 输入法弹出时跟着顶上去
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('新建 skill', style: TextStyle(fontSize: T.fsTitle, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text(
              '由当前会话的 AI 按规范写 SKILL.md;写完在列表里下拉刷新即可看到。',
              style: TextStyle(fontSize: T.fsBody, color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _name,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: '名称',
                hintText: '小写字母 / 数字 / 连字符,如 pdf-tools',
                errorText: _nameError,
                errorMaxLines: 2,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _purpose,
              minLines: 2,
              maxLines: 4,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: '一句话用途',
                hintText: '什么时候该用它、能做什么;会成为 SKILL.md 的 description',
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 16),
            SegmentedButton<String>(
              segments: [
                const ButtonSegment(value: 'user', label: Text('全局')),
                ButtonSegment(
                  value: 'project',
                  label: const Text('本项目'),
                  enabled: widget.trusted,
                ),
              ],
              selected: {_scope},
              showSelectedIcon: false,
              onSelectionChanged: (set) => setState(() => _scope = set.first),
            ),
            const SizedBox(height: 6),
            Text(
              _scope == 'project'
                  ? '写入 ${widget.cwd}/.pi/skills,只在这个工作区可用'
                  : '写入 ~/.pi/agent/skills,所有项目可用',
              style: TextStyle(fontSize: T.fsMicro, color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
            if (!widget.trusted) ...[
              const SizedBox(height: 4),
              Text(
                '本项目尚未信任,Pi 不会加载这里的 skill;先在 Skill 管理页点「信任本项目」',
                style: TextStyle(fontSize: T.fsMicro, color: p.dangerText),
              ),
            ],
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: _valid ? _submit : null,
              icon: const Icon(Icons.arrow_forward_rounded, size: 18),
              label: const Text('交给 AI 创建'),
            ),
          ],
        ),
      ),
    );
  }
}

/// 弹出新建表单;返回提示词(用户取消为 null)
Future<String?> showSkillCreateSheet(
  BuildContext context, {
  required String cwd,
  required bool trusted,
  required List<String> existing,
}) => showModalBottomSheet<String>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  builder: (_) => SkillCreateSheet(cwd: cwd, trusted: trusted, existing: existing),
);
