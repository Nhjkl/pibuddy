import 'package:flutter/material.dart';

/// P1「代劳」:新建 / 修改 / 修复 skill 都不在 App 里做编辑器,而是拼好提示词交给
/// 会话里的 AI(project-scripts 同款先例:管理页只负责收集意图和预填)。
/// 提示词里把 Agent Skills 规范的硬约束写死,免得 AI 建出加载不了的 SKILL.md。

/// Agent Skills 规范:小写字母 / 数字 / 连字符,≤64 位,数字开头也允许
const kSkillNameRe = r'^[a-z0-9][a-z0-9-]{0,63}$';

String skillDirFor({required String scope, required String cwd}) =>
    scope == 'project' ? '$cwd/.pi/skills' : '~/.pi/agent/skills';

String skillCreatePrompt({
  required String name,
  required String purpose,
  required String scope,
  required String cwd,
}) {
  final dir = skillDirFor(scope: scope, cwd: cwd);
  return '请新建一个 Pi skill:\n'
      '- 名称:$name\n'
      '- 用途:$purpose\n'
      '- 位置:$dir/$name/SKILL.md\n'
      '要求:\n'
      '1. SKILL.md 的 frontmatter 必填 name(与目录名一致)和 description'
      '(一句话,写清「什么时候该用它」,让模型能据此判断是否加载),可选 license / compatibility / metadata。\n'
      '2. 正文写给模型看的操作步骤、判断规则和约束,不写变更史;需要脚本或参考资料就放同目录 scripts/、references/。\n'
      '3. 写完后 ls 该目录确认,并复述一遍 description。';
}

String skillEditPrompt({
  required String name,
  required String path,
  required String request,
}) =>
    '请修改 Pi skill「$name」($path):$request\n'
    '要求:保持 frontmatter 规范(name 小写字母/数字/连字符,description 必填且一句话说明用途),'
    '只改需要改的部分;改完复述新的 description。';

String skillFixPrompt(String diagnostic) =>
    'Pi 加载 skill 时报错:$diagnostic\n'
    '请打开对应的 SKILL.md 检查:frontmatter 必须有 name 和 description'
    '(name 小写字母/数字/连字符,description 必填且不超过 1024 字符),YAML 不能有语法错误;'
    '同名 skill 只保留先发现的一个。修好后把 description 复述一遍。';

/// 预填到聊天输入框并回到会话页;没有控制器(比如从别处打开)时退化为可复制的对话框
void handoffPrompt(
  BuildContext context,
  void Function(String prompt)? onPrefill,
  String prompt,
) {
  if (onPrefill != null) {
    onPrefill(prompt);
    Navigator.of(context).popUntil((r) => r.isFirst);
    return;
  }
  showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('提示词'),
      content: SelectableText(prompt),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('关闭'),
        ),
      ],
    ),
  );
}
