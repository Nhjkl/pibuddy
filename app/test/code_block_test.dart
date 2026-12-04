import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/main.dart';
import 'package:pibuddy_app/tokens.dart';
import 'package:pibuddy_app/widgets/code_block.dart';
import 'package:flutter_markdown/flutter_markdown.dart';

void main() {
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

  testWidgets('全屏页:行号开关出现,点击后显示行号', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark),
        home: const FullScreenCodePage(title: 'demo', code: 'a\nb\nc'),
      ),
    );
    await tester.pump();
    expect(find.byTooltip('显示行号'), findsOneWidget);
    await tester.tap(find.byTooltip('显示行号'));
    await tester.pump();
    expect(find.text('1'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
  });
}
