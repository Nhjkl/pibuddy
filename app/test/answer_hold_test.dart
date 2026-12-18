import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';

import 'support/fake_server.dart';

void main() {
  tearDown(resetTestEnv);
  // 两轮运行:中间轮有字,末轮尚未出字(答案气泡应留用中间轮)
  ChatController buildItems() {
    final c = ChatController();
    addTearDown(c.dispose);
    c.items.add(UserMsg('run')..ts = 1000);
    final mid = AssistantMsg()
      ..text = '中间回复'
      ..streaming = false
      ..ts = 2000;
    final last = AssistantMsg()..ts = 3000;
    c.items.addAll([mid, last]);
    return c;
  }

  // 与真机一致:ChatScreen 在 controller 通知时 setState 重建,测试用 ListenableBuilder 等价替代
  Widget host(ChatController c) => MaterialApp(
    home: Scaffold(
      body: ListenableBuilder(
        listenable: c,
        builder: (_, _) => TranscriptView(c),
      ),
    ),
  );

  AssistantMsg lastOf(ChatController c) => c.items.last as AssistantMsg;

  testWidgets('详细模式留用:末轮没出字,气泡显示最近一条有字的轮,折叠条照常', (tester) async {
    final c = buildItems();
    lastOf(c)
      ..thinking = 'y'
      ..thinkSegs = 1
      ..thinkOpen = true
      ..streaming = true;
    await tester.pumpWidget(host(c));
    await tester.pump();

    expect(find.text('中间回复'), findsOneWidget); // 留用:末轮还没出字
    expect(find.byIcon(Icons.expand_more), findsOneWidget); // 折叠条存在
  });

  testWidgets('末轮出字即替换:首个 delta 到达后气泡换成末轮(覆盖结构签名缓存)', (tester) async {
    final c = buildItems();
    lastOf(c).streaming = true;
    await tester.pumpWidget(host(c));
    await tester.pump();
    expect(find.text('中间回复'), findsOneWidget);

    lastOf(c).text = '最终答案';
    c.refresh();
    await tester.pump();

    expect(find.text('中间回复'), findsNothing); // 末轮从无字到有字必须重分块换展示轮
    expect(find.text('最终答案'), findsOneWidget);
  });

  testWidgets('中止后留用:正文留用,停止说明接在正文后面', (tester) async {
    final c = buildItems();
    lastOf(c)
      ..streaming = false
      ..stopNote = '已中止';
    await tester.pumpWidget(host(c));
    await tester.pump();

    expect(find.text('中间回复'), findsOneWidget);
    expect(find.text('已中止'), findsOneWidget);
  });

  testWidgets('简洁模式留用带呼吸点,没有折叠条', (tester) async {
    final c = buildItems()..settings.compact = true;
    lastOf(c)
      ..thinking = 'y'
      ..thinkSegs = 1
      ..streaming = true;
    await tester.pumpWidget(host(c));
    await tester.pump();

    expect(find.text('中间回复'), findsOneWidget);
    // 留用中的"还在跑"信号:文末呼吸点
    expect(
      find.byWidgetPredicate((w) => w.runtimeType.toString() == '_CompactDots'),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.expand_more), findsNothing); // 简洁模式没有折叠条
  });

  testWidgets('展开时间轴不重复铺:答案气泡展示轮的文本行在时间轴里跳过', (tester) async {
    final c = buildItems();
    (c.items.first as UserMsg).runOpen = true;
    (c.items[1] as AssistantMsg).textOpen = true; // 时间轴正文行展开,才能断言重复铺
    lastOf(c)
      ..thinking = 'y'
      ..thinkSegs = 1
      ..streaming = true;
    await tester.pumpWidget(host(c));
    await tester.pump();

    // live:时间轴不跳行 → 时间轴正文行 + 气泡各一处
    expect(find.text('中间回复'), findsNWidgets(2));

    lastOf(c).streaming = false; // 收敛(无字无说明):气泡留用中间轮,时间轴跳过该行
    c.refresh();
    await tester.pump();

    expect(find.text('中间回复'), findsOneWidget);
  });
}
