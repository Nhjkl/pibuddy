import 'package:flutter/material.dart';

/// skill「代劳」:skill 加载报错时拼好提示词交给会话里的 AI,不在 App 里做编辑器
/// (project-scripts 同款先例:管理页只负责收集意图和预填)。
/// 提示词里把 Agent Skills 规范的硬约束写死,免得 AI 改出加载不了的 SKILL.md。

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
