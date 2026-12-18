import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/skill_prompts.dart';

import 'support/fake_server.dart';

// skill 修复提示词与 handoff:诊断原话进提示词;没有 onPrefill 时退化为可复制的对话框

void main() {
  tearDown(resetTestEnv);
  test('skillFixPrompt:带诊断原话与 frontmatter 硬约束', () {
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
