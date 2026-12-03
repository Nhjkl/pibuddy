import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';

void main() {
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

  testWidgets('简洁模式:折叠条/思考/工具/中间轮文本全部隐藏,末轮出动画', (tester) async {
    final c = buildItems()..settings.compact = true;
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    await tester.pump();

    expect(find.text('中间轮文本'), findsNothing); // 中间轮文本不出现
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
    expect(find.text('中间轮文本'), findsNothing); // 默认折叠:正文不出现
    await tester.tap(find.text('回复 · 5字'));
    await tester.pump();
    expect(find.text('中间轮文本'), findsOneWidget); // 点开后正文出现
    expect(u.runOpen, true);
  });
}
