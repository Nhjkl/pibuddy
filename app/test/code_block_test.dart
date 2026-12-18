import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/main.dart';
import 'package:pibuddy_app/widgets/code_block.dart';
import 'package:pibuddy_app/widgets/syntax.dart';
import 'package:flutter_markdown/flutter_markdown.dart';

import 'support/fake_server.dart';

void main() {
  tearDown(resetTestEnv);
  testWidgets('markdown ```dart 代码块:顶部显示语言标签', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark),
        home: Scaffold(
          body: MarkdownBody(
            data: '```dart\nvoid main() {\n  print("hi");\n}\n```',
            builders: {'pre': CodeBlockBuilder()},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('dart'), findsOneWidget);
  });

  testWidgets('无语言代码块:不显示标签条,保留浮动复制按钮', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark),
        home: const Scaffold(body: CodeBlockView('echo hello')),
      ),
    );
    await tester.pump();
    // 无语言标签条:Row 里只有代码内容,顶部无 code 图标标签
    expect(find.byIcon(Icons.code_rounded), findsNothing);
    expect(find.byTooltip('复制'), findsOneWidget);
    expect(find.byTooltip('全屏查看'), findsOneWidget);
  });

  testWidgets('复制态切换两次 rebuild,语法高亮不重算(build 级缓存)', (tester) async {
    const code = 'void main() {\n  print("hi");\n}\n';
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark),
        home: const Scaffold(body: CodeBlockView(code, language: 'dart')),
      ),
    );
    await tester.pump();
    final afterFirstBuild = codeSpanCalls;
    expect(afterFirstBuild, greaterThan(0), reason: '首次构建应解析一次高亮');

    // 复制按钮两次 setState(勾号出现 → 计时器归位):输入未变,两次都直接复用
    await tester.tap(find.byTooltip('复制'));
    await tester.pump();
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1300));
    expect(codeSpanCalls, afterFirstBuild, reason: '复制态两次 setState 均不应重跑语法解析');
  });
}
