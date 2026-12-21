import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';

import 'support/fake_server.dart';

void main() {
  setUp(initTestEnv);
  tearDown(resetTestEnv);

  // 照 run_filter_test 的 buildItems / pump 写法:单轮单工具,runOpen 直接置开
  ChatController buildItems(ToolItem tool) {
    final c = ChatController();
    addTearDown(c.dispose);
    final u = UserMsg('run')..ts = 1000..runOpen = true;
    c.items.add(u);
    final a = AssistantMsg()
      ..streaming = false
      ..ts = 2000;
    a.tools.add(tool);
    c.items.add(a);
    return c;
  }

  Future<void> pump(WidgetTester tester, ChatController c) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: c,
            builder: (_, _) => TranscriptView(c),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  // 点工具行行头(整条开合的 InkWell 是行头文本最近的祖先)
  Future<void> tapToolHead(WidgetTester tester, String head) async {
    await tester.tap(
      find
          .ancestor(
            of: find.textContaining(head),
            matching: find.byType(InkWell),
          )
          .first,
    );
    await tester.pumpAndSettle();
  }

  testWidgets('工具行展开后出现「查看详情」,点开底单显示命令与输出', (tester) async {
    final t = ToolItem(id: 'b1', name: 'bash', title: '列目录')
      ..running = false
      ..preview = 'ls -la'
      ..result = 'ok';
    final c = buildItems(t);
    await pump(tester, c);
    expect(find.text('查看详情'), findsNothing); // 收起态没有入口

    await tapToolHead(tester, 'bash · 列目录');
    expect(t.open, true);
    expect(find.text('查看详情'), findsOneWidget);

    await tester.tap(find.text('查看详情'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text('命令'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text('输出'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.textContaining('ls -la'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('无命令无结果无图:展开后不出现入口', (tester) async {
    final t = ToolItem(id: 'e1', name: '', title: '')..running = false;
    final c = buildItems(t); // 行头文本 = prettyTool('e1') = 'e1'
    await pump(tester, c);
    await tapToolHead(tester, 'e1');
    expect(t.open, true);
    expect(find.text('查看详情'), findsNothing);
  });

  testWidgets('出错工具自动展开时入口也在', (tester) async {
    final t = ToolItem(id: 'f1', name: 'rg', title: '搜')
      ..running = false
      ..isError = true
      ..result = 'boom'
      ..open = true; // 出错自动展开在展示层做;这里手动置开等价
    final c = buildItems(t);
    await pump(tester, c);
    expect(find.text('rg · 搜'), findsOneWidget);
    expect(find.text('查看详情'), findsOneWidget);
  });
}
