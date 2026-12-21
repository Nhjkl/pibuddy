import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';
import 'package:pibuddy_app/widgets/code_block.dart'; // CodeBlockView(独立库,bubbles.dart 未 re-export)
import 'package:pibuddy_app/widgets/remote_image.dart';

import 'support/fake_server.dart';

void main() {
  setUp(initTestEnv);
  tearDown(resetTestEnv);

  // 行即入口:单轮单工具,行本身就是要测的对象(docs/plans/tool-row-entry.md §4.2)
  ChatController buildItems(ToolItem tool) {
    final c = ChatController();
    addTearDown(c.dispose);
    final u = UserMsg('run')
      ..ts = 1000
      ..runOpen = true;
    c.items.add(u);
    c.items.add(
      AssistantMsg()
        ..streaming = false
        ..ts = 2000
        ..tools.add(tool),
    );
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

  Future<void> tapRow(WidgetTester tester, String label) async {
    await tester.tap(
      find.ancestor(of: find.text(label), matching: find.byType(InkWell)).first,
    );
    await tester.pumpAndSettle();
  }

  testWidgets('行头带目标:title 非空显「bash · <title>」;title==工具名只显工具名', (
    tester,
  ) async {
    final c = buildItems(
      ToolItem(id: 'b1', name: 'bash', title: 'git diff app.dart')
        ..running = false
        ..preview = 'git diff app.dart',
    );
    await pump(tester, c);
    expect(find.text('bash · git diff app.dart'), findsOneWidget);

    // title 恰好等于工具名(subagent 等返回 tc.name)→ 只显工具名,不显「bash · bash」
    final c2 = buildItems(
      ToolItem(id: 'b2', name: 'bash', title: 'bash')..running = false,
    );
    await pump(tester, c2);
    expect(find.text('bash'), findsOneWidget);
    expect(find.text('bash · bash'), findsNothing);
  });

  testWidgets('title 空时退到 preview 首行;JSON preview 不退', (tester) async {
    final c = buildItems(
      ToolItem(id: 'b1', name: 'bash', preview: 'ls -la\n--color')
        ..running = false,
    );
    await pump(tester, c);
    expect(find.text('bash · ls -la'), findsOneWidget);

    // JSON 参数难读,不回退:只有工具名
    final c2 = buildItems(
      ToolItem(id: 'r1', name: 'read', preview: '{"path":"a.dart"}')
        ..running = false,
    );
    await pump(tester, c2);
    expect(find.text('read'), findsOneWidget);
    expect(find.textContaining(' · '), findsNothing);
  });

  testWidgets('title 以「工具名: 」开头时去重', (tester) async {
    final c = buildItems(
      ToolItem(id: 'r1', name: 'read', title: 'read: lib/a.dart')
        ..running = false,
    );
    await pump(tester, c);
    expect(find.text('read · lib/a.dart'), findsOneWidget);
    expect(find.text('read · read: lib/a.dart'), findsNothing);
  });

  testWidgets('点行开底单,行内没有代码块、缩略图和「查看详情」', (tester) async {
    final t = ToolItem(id: 's1', name: 'bash', preview: 'ls')
      ..running = false
      ..result = 'a\nb'
      ..imgs = 1;
    final c = buildItems(t);
    await pump(tester, c);
    expect(find.byType(CodeBlockView), findsNothing);
    expect(find.byType(RemoteImage), findsNothing);
    expect(find.text('查看详情'), findsNothing);

    await tapRow(tester, 'bash · ls');
    expect(find.byType(BottomSheet), findsOneWidget);
  });

  testWidgets('规模提示:≥2 行显「N 行」;单行/空串无提示', (tester) async {
    final c = buildItems(
      ToolItem(id: 'b1', name: 'bash')
        ..running = false
        ..result = 'a\nb\nc\n',
    );
    await pump(tester, c);
    expect(find.text('3 行'), findsOneWidget);

    // 单行短结果无提示
    final c2 = buildItems(
      ToolItem(id: 'b2', name: 'bash')
        ..running = false
        ..result = 'x',
    );
    await pump(tester, c2);
    expect(find.text('1 行'), findsNothing);

    // 全空白结果:按去掉末尾空行后的行数计(中间空行算行)→ 0 行不显
    final c3 = buildItems(
      ToolItem(id: 'b3', name: 'bash')
        ..running = false
        ..result = '\n\n',
    );
    await pump(tester, c3);
    expect(find.textContaining('行'), findsNothing);
  });

  testWidgets('规模提示:单行超 200 字显字数,≥1000 显 k', (tester) async {
    final c = buildItems(
      ToolItem(id: 'b1', name: 'bash')
        ..running = false
        ..result = 'x' * 1500,
    );
    await pump(tester, c);
    expect(find.text('1.5k 字'), findsOneWidget);

    final c2 = buildItems(
      ToolItem(id: 'b2', name: 'bash')
        ..running = false
        ..result = 'y' * 300,
    );
    await pump(tester, c2);
    expect(find.text('300 字'), findsOneWidget);
  });

  testWidgets('在跑:无规模提示,点行仍开底单;跑完后提示出现', (tester) async {
    final t = ToolItem(id: 'b1', name: 'bash', preview: 'sleep');
    final c = buildItems(t);
    // 在跑的工具带常驻转圈,不能 pumpAndSettle(永不静止)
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
    await tester.pump();
    expect(find.textContaining(' 行'), findsNothing);

    await tester.tap(
      find
          .ancestor(
            of: find.text('bash · sleep'),
            matching: find.byType(InkWell),
          )
          .first,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(BottomSheet), findsOneWidget);

    // 底单开着时工具跑完:listenable 刷新,行尾提示出现
    t.running = false;
    t.result = 'a\nb';
    c.refresh();
    await tester.pumpAndSettle();
    expect(find.text('2 行'), findsOneWidget);
  });

  testWidgets('出错:整行红字 + ✕,不自动开底单', (tester) async {
    final c = buildItems(
      ToolItem(id: 'f1', name: 'bash', title: 'x')
        ..running = false
        ..isError = true
        ..result = 'boom',
    );
    await pump(tester, c);
    expect(find.byType(BottomSheet), findsNothing);

    final ctx = tester.element(
      find
          .ancestor(of: find.text('bash · x'), matching: find.byType(Material))
          .first,
    );
    final style = tester.widget<Text>(find.text('bash · x')).style;
    expect(style!.color, Theme.of(ctx).colorScheme.error);
    expect(find.byIcon(Icons.close), findsOneWidget);
  });

  testWidgets('无 title/preview/result/imgs:不可点、无箭头', (tester) async {
    final c = buildItems(ToolItem(id: 'e', name: 'bash')..running = false);
    await pump(tester, c);
    // 箭头断言限定在工具行内(轮次条上的「查看过程 ›」也是 chevron_right,别误伤)
    final row = find
        .ancestor(of: find.text('bash'), matching: find.byType(InkWell))
        .first;
    expect(
      find.descendant(of: row, matching: find.byIcon(Icons.chevron_right)),
      findsNothing,
    );
    expect(
      find.descendant(of: row, matching: find.byIcon(Icons.expand_more)),
      findsNothing,
    );

    await tapRow(tester, 'bash');
    expect(find.byType(BottomSheet), findsNothing);
  });

  testWidgets('图片徽标只要 imgs>0 就显', (tester) async {
    final c = buildItems(
      ToolItem(id: 'i1', name: 'screenshot')
        ..running = false
        ..imgs = 2,
    );
    await pump(tester, c);
    // 断言限定行内:展开态轮次条也带图片 chip,全局会数到两个 photo_outlined
    final row = find
        .ancestor(of: find.text('screenshot'), matching: find.byType(InkWell))
        .first;
    expect(
      find.descendant(of: row, matching: find.byIcon(Icons.photo_outlined)),
      findsOneWidget,
    );
    expect(find.text('2'), findsOneWidget); // chip 计数格式是 ×2,不撞行徽标
  });
}
