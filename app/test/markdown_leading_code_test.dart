import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/main.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';
import 'package:pibuddy_app/widgets/code_block.dart';

import 'support/fake_server.dart';

/// 回归:flutter_markdown 的 inline 栈 bug —— 消息以代码块开头时,
/// visitText 返回 null 导致 _inlines 未清理,build 末尾 assert 炸成 ErrorWidget。
/// CodeBlockBuilder.visitText 返回 SizedBox.shrink() 规避。
void main() {
  tearDown(resetTestEnv);
  testWidgets('以代码块开头的消息:正常渲染,不出 ErrorWidget', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.items.add(UserMsg('q'));
    c.items.add(
      AssistantMsg()
        ..streaming = false
        ..text = '```dart\nvoid main() {}\n```',
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark),
        home: Scaffold(body: TranscriptView(c)),
      ),
    );
    await tester.pump();
    expect(find.byType(ErrorWidget), findsNothing);
    expect(find.byType(CodeBlockView), findsOneWidget);
    expect(find.text('dart'), findsOneWidget); // 语言标签
  });

  testWidgets('段落+代码块混合:正常渲染', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.items.add(UserMsg('q'));
    c.items.add(
      AssistantMsg()
        ..streaming = false
        ..text = '前面文字\n\n```python\nprint(1)\n```\n\n后面文字',
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark),
        home: Scaffold(body: TranscriptView(c)),
      ),
    );
    await tester.pump();
    expect(find.byType(ErrorWidget), findsNothing);
    expect(find.byType(CodeBlockView), findsOneWidget);
    expect(find.text('python'), findsOneWidget);
  });
}
