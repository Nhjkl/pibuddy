import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';

void main() {
  // 构造一轮带思考+多工具(含失败/多计次)的运行
  ChatController buildItems() {
    final c = ChatController();
    addTearDown(c.dispose);
    final u = UserMsg('run')..ts = 1000;
    c.items.add(u);
    for (var i = 0; i < 2; i++) {
      final a = AssistantMsg()
        ..thinking = 'x' * 25
        ..thinkSegs = 2
        ..streaming = false
        ..ts = 1000 + (i + 1) * 8000;
      a.tools.addAll([
        ToolItem(id: 'b$i', name: 'bash', title: 'ls')..running = false,
        ToolItem(id: 'b${i}e', name: 'bash')..running = false,
        ToolItem(id: 'r$i', name: 'read')..running = false,
        ToolItem(id: 'e$i', name: 'edit')..running = false,
        if (i == 1) ...[
          ToolItem(id: 'f$i', name: 'rg')
            ..running = false
            ..isError = true,
          ToolItem(id: 'w$i', name: 'write')..running = false,
        ],
      ]);
      a.text = i == 0 ? '中间轮文本' : '最终答案';
      c.items.add(a);
    }
    return c;
  }

  testWidgets('折叠条动作 chips:图标代替文字,计数整齐排列', (tester) async {
    final c = buildItems();
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );

    // 头部:轮数+耗时(不再有"中间过程/思考/工具/失败"文字)
    expect(find.text('2轮 · 16s'), findsOneWidget);
    expect(find.textContaining('中间过程'), findsNothing);
    expect(find.textContaining('思考'), findsNothing);
    expect(find.textContaining('失败'), findsNothing);
    expect(find.textContaining('工具'), findsNothing);

    // 思考 chip:图标 + ×2(2msg×2段) + 50字
    expect(find.byIcon(Icons.psychology_alt), findsOneWidget);
    expect(find.text('×2'), findsNWidgets(2)); // 思考×2 与 bash×2
    expect(find.text('50字'), findsOneWidget);

    // 工具 chips:bash(terminal)×2 + read/edit 单次只显图标 + 失败
    expect(find.byIcon(Icons.terminal), findsOneWidget);
    expect(find.byIcon(Icons.description_outlined), findsOneWidget);
    expect(find.byIcon(Icons.edit_outlined), findsOneWidget);
    expect(find.byIcon(Icons.cancel_outlined), findsOneWidget);
    expect(find.text('×1'), findsOneWidget); // 失败恒显计数

    // 4 种以上工具时收进 +N
    expect(find.text('+1'), findsOneWidget);
  });

  testWidgets('单轮 meta chip 同样图标化,流式显示思考中', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.items.add(UserMsg('q'));
    final a = AssistantMsg()
      ..thinking = 'abc'
      ..thinkSegs = 1
      ..streaming = true;
    a.tools.add(ToolItem(id: 'x', name: 'write')..running = true);
    c.items.add(a);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );

    // 有工具后不再"思考中…",按完成态给计数;write → save 图标
    expect(find.text('思考中…'), findsNothing);
    expect(find.byIcon(Icons.save_outlined), findsOneWidget);
    expect(find.byIcon(Icons.psychology_alt), findsOneWidget);
    expect(find.text('3字'), findsOneWidget);
  });

  testWidgets('时间轴工具节点用专属图标', (tester) async {
    final c = buildItems();
    final u = c.items.whereType<UserMsg>().first..runOpen = true;
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    await tester.pumpAndSettle();

    // 展开时间轴:bash 行节点是 terminal 图标,不再是通用 build 圆圈
    expect(find.byIcon(Icons.terminal), findsWidgets);
    expect(find.byIcon(Icons.build_circle_outlined), findsNothing);
    expect(u.runOpen, true);
  });
}
