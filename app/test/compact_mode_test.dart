import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';

import 'support/fake_server.dart';

void main() {
  tearDown(resetTestEnv);
  // 两轮运行:中间轮(思考+工具+文本)+ 末轮(思考+工具,流式中无文本)
  ChatController buildItems() {
    final c = ChatController();
    addTearDown(c.dispose);
    c.items.add(UserMsg('run')..ts = 1000);
    final mid = AssistantMsg()
      ..thinking = 'x' * 25
      ..thinkSegs = 1
      ..streaming = false
      ..ts = 9000
      ..text = '中间轮文本';
    mid.tools.add(
      ToolItem(id: 'b1', name: 'bash', title: 'ls')..running = false,
    );
    final last = AssistantMsg()
      ..thinking = 'y' * 25
      ..thinkSegs = 1
      ..streaming =
          true // 还在跑:简洁模式下应只有跳动动画
      ..ts = 17000;
    last.tools.add(ToolItem(id: 'b2', name: 'bash', title: 'pwd'));
    c.items.addAll([mid, last]);
    return c;
  }

  bool isCompactDots(Widget w) => w.runtimeType.toString() == '_CompactDots';

  testWidgets('简洁模式:折叠条/思考/工具隐藏,中间轮文本留用,末轮出动画', (tester) async {
    final c = buildItems()..settings.compact = true;
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    await tester.pump();

    // 留用:末轮出字前答案气泡继续显示中间回复,文末附呼吸点表示还在跑
    expect(find.text('中间轮文本'), findsOneWidget);
    expect(find.text('最终回答标记'), findsNothing);
    expect(find.byIcon(Icons.psychology_alt), findsNothing); // 思考节点
    expect(find.byIcon(Icons.expand_more), findsNothing); // 元信息胶囊
    expect(find.byIcon(Icons.build_circle_outlined), findsNothing); // 工具节点
    expect(find.byWidgetPredicate(isCompactDots), findsOneWidget); // 流式中只有跳动动画
  });

  testWidgets('非简洁模式:折叠条与时间轴照常渲染', (tester) async {
    final c = buildItems();
    final u = c.items.first as UserMsg..runOpen = true;
    // 与真机一致:ChatScreen 在 controller 通知时 setState 重建,测试用 ListenableBuilder 等价替代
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

    expect(
      find.byIcon(Icons.expand_more),
      findsWidgets,
    ); // 折叠条(含 act chips 的展开箭头)
    expect(
      find.byIcon(Icons.psychology_alt),
      findsWidgets,
    ); // 思考节点(含 act chips)
    expect(find.byIcon(Icons.terminal), findsWidgets); // bash 工具节点
    expect(find.text('回复 · 5字'), findsOneWidget); // 中间轮文本行只出标签(与思考行同样式)
    // 留用:默认就有答案气泡显示中间轮(live 中时间轴也铺该行但默认折叠,只见一处)
    expect(find.text('中间轮文本'), findsOneWidget);
    await tester.tap(find.text('回复 · 5字'));
    await tester.pump();
    expect(find.text('中间轮文本'), findsNWidgets(2)); // 点开后:时间轴正文 + 气泡
    expect(u.runOpen, true);
  });

  testWidgets('简洁模式:轮内插话仍出右侧气泡,不出时间轴插话行', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.settings.compact = true;
    c.items.add(UserMsg('run')..ts = 1000);
    c.items.add(
      AssistantMsg()
        ..thinking = 'x' * 25
        ..thinkSegs = 1
        ..streaming = false
        ..ts = 3000
        ..text = '第一段回复',
    );
    c.items.add(
      UserMsg('进度?')
        ..ts = 5000
        ..steered = true
        ..echoed = true,
    );
    c.items.add(
      AssistantMsg()
        ..thinking = 'y' * 25
        ..thinkSegs = 1
        ..streaming = false
        ..ts = 7000
        ..text = '插话的答复内容',
    );
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    await tester.pump();

    expect(find.text('进度?'), findsOneWidget); // 气泡文案仍在
    expect(find.text('插话'), findsNothing);
    expect(find.text('插话的回答'), findsNothing);
  });
}
