import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/skill_prompts.dart';

// P1「代劳」提示词:位置随范围变、名字校验与 Agent Skills 规范一致、没有 onPrefill 时退化为对话框

void main() {
  test('skillDirFor:项目 → <cwd>/.pi/skills,否则 ~/.pi/agent/skills', () {
    expect(skillDirFor(scope: 'project', cwd: '/w/p'), '/w/p/.pi/skills');
    expect(skillDirFor(scope: 'user', cwd: '/w/p'), '~/.pi/agent/skills');
  });

  test('kSkillNameRe:小写字母/数字/连字符,字母或数字开头,≤64', () {
    final re = RegExp(kSkillNameRe);
    expect(re.hasMatch('pdf-tools'), isTrue);
    expect(re.hasMatch('a1'), isTrue);
    expect(re.hasMatch('Bad Name'), isFalse);
    expect(re.hasMatch('-lead'), isFalse);
    expect(re.hasMatch('x' * 64), isTrue);
    expect(re.hasMatch('x' * 65), isFalse);
  });

  test('skillCreatePrompt:带名称/用途/位置和 frontmatter 硬约束', () {
    final p = skillCreatePrompt(
      name: 'pdf-tools',
      purpose: '处理 PDF',
      scope: 'project',
      cwd: '/w/p',
    );
    expect(p, contains('名称:pdf-tools'));
    expect(p, contains('用途:处理 PDF'));
    expect(p, contains('/w/p/.pi/skills/pdf-tools/SKILL.md'));
    expect(p, contains('description'));
  });

  test('skillEditPrompt / skillFixPrompt:带路径与原话', () {
    final e = skillEditPrompt(name: 'a', path: '/x/SKILL.md', request: '先备份');
    expect(e, contains('「a」(/x/SKILL.md)'));
    expect(e, contains('先备份'));
    final f = skillFixPrompt('skills/b/SKILL.md: missing description');
    expect(f, contains('skills/b/SKILL.md: missing description'));
  });

  testWidgets('handoffPrompt:有 onPrefill → 预填并回到首页;没有 → 可复制的对话框', (t) async {
    final got = <String>[];
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) => TextButton(
            onPressed: () => handoffPrompt(ctx, got.add, 'P1'),
            child: const Text('go'),
          ),
        ),
      ),
    );
    await t.tap(find.text('go'));
    await t.pumpAndSettle();
    expect(got, ['P1']);
    expect(find.byType(AlertDialog), findsNothing);

    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) => TextButton(
            onPressed: () => handoffPrompt(ctx, null, 'P2'),
            child: const Text('go'),
          ),
        ),
      ),
    );
    await t.tap(find.text('go'));
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('P2'), findsOneWidget);
  });
}
