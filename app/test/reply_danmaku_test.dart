import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/reply_danmaku.dart';

void main() {
  // 旁白弹幕:带工具轮次落定 → 左下冒泡上飘半程淡出;答案轮不冒
  Future<(ChatController, UserMsg, AssistantMsg)> harness(
    WidgetTester tester, {
    bool withTool = true,
  }) async {
    final c = ChatController();
    addTearDown(c.dispose);
    final u = UserMsg('run');
    final a1 = AssistantMsg()
      ..text = '中间轮叙述'
      ..thinking = 'abc'
      ..thinkSegs = 1
      ..streaming = false;
    if (withTool) a1.tools.add(ToolItem(id: 't1', name: 'bash'));
    c.items
      ..add(u)
      ..add(a1);
    final anchor = c.strips[u] ??= RunStripAnchor();
    anchor.top = 200;
    anchor.height = 40;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              ListenableBuilder(
                listenable: c,
                builder: (_, _) => const SizedBox.shrink(),
              ),
              ReplyDanmaku(c, ScrollController()),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (c, u, a1);
  }

  // 模拟 assistant 事件的 flash
  void flash(ChatController c, UserMsg u, AssistantMsg a) {
    c.replyFlashUser = u;
    c.replyFlashTurn = a;
    c.replyFlashSeq++;
    c.notifyListeners();
  }

  testWidgets('旁白落定:左下冒泡上飘', (tester) async {
    final (c, u, a1) = await harness(tester);

    flash(c, u, a1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('中间轮叙述'), findsOneWidget);
  });

  testWidgets('答案轮(无工具)不冒弹幕', (tester) async {
    final (c, u, a1) = await harness(tester, withTool: false);

    flash(c, u, a1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('中间轮叙述'), findsNothing);
  });

  testWidgets('时间轴开着:正文本就可见,不冒', (tester) async {
    final (c, u, a1) = await harness(tester);
    u.runOpen = true;

    flash(c, u, a1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('中间轮叙述'), findsNothing);
  });

  testWidgets('半程后自动消散(~5s)', (tester) async {
    final (c, u, a1) = await harness(tester);

    flash(c, u, a1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('中间轮叙述'), findsOneWidget);

    // 飞完全程(5.2s)+ 一帧收尾
    await tester.pump(const Duration(seconds: 5, milliseconds: 400));
    await tester.pump();
    expect(find.text('中间轮叙述'), findsNothing);
  });

  testWidgets('点弹幕:展开该轮时间轴', (tester) async {
    final (c, u, a1) = await harness(tester);

    flash(c, u, a1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.text('中间轮叙述'));
    await tester.pumpAndSettle();
    expect(u.runOpen, true);
    expect(find.text('中间轮叙述'), findsNothing); // 弹幕已收场
  });

  testWidgets('同轮已在飞:不重复冒泡', (tester) async {
    final (c, u, a1) = await harness(tester);

    flash(c, u, a1);
    flash(c, u, a1); // 双 flash 同帧
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('中间轮叙述'), findsOneWidget);
  });
}
