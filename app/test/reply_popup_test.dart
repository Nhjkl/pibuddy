import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';
import 'package:pibuddy_app/widgets/reply_popup.dart';

void main() {
  // 一轮带思考的收敛运行(a1 有 meta 才出折叠条);锚点几何手动对齐视口:
  // 条顶在视口 y=200(泡向上放得下),贴底滚动位置 0。
  // popup 只管答案轮(tools 空)落定且滚离贴底;旁白(带工具)归弹幕
  Future<(ChatController, UserMsg, AssistantMsg)> harness(
    WidgetTester tester,
    ScrollController scroll, {
    bool stick = true,
  }) async {
    final c = ChatController();
    addTearDown(c.dispose);
    addTearDown(scroll.dispose);
    final u = UserMsg('run');
    final a1 = AssistantMsg()
      ..text = '答案正文'
      ..thinking = 'abc'
      ..thinkSegs = 1
      ..streaming = false;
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
              // 同 ChatScreen:监听通知重建列表
              ListenableBuilder(
                listenable: c,
                builder: (_, _) => TranscriptView(c, scroll: scroll, stick: stick),
              ),
              ReplyPopup(c, scroll, stick: stick),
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

  testWidgets('答案轮落定、用户滚离贴底:💬 图标上方浮出气泡', (tester) async {
    final scroll = ScrollController();
    final (c, u, a1) = await harness(tester, scroll, stick: false);

    flash(c, u, a1);
    await tester.pumpAndSettle();

    // 条下答案气泡 + 锚定泡各有一份文本;泡文本必须在 follower 里
    expect(find.byType(CompositedTransformFollower), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(CompositedTransformFollower),
        matching: find.text('答案正文'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('条贴视口顶(短会话):顶上放不下泡翻到图标下方,不放弃弹', (tester) async {
    final scroll = ScrollController();
    final (c, u, a1) = await harness(tester, scroll, stick: false);
    // 短会话贴底:条紧贴用户气泡,离视口顶只有几十 px(旧实现被 >120 门槛拦掉)
    c.strips[u]!.top = 60;
    c.strips[u]!.height = 40;

    flash(c, u, a1);
    await tester.pumpAndSettle();

    expect(find.byType(CompositedTransformFollower), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(CompositedTransformFollower),
        matching: find.text('答案正文'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('条在视口下沿外(用户滚远):不弹', (tester) async {
    final scroll = ScrollController();
    final (c, u, a1) = await harness(tester, scroll, stick: false);
    c.strips[u]!.top = 5000;
    c.strips[u]!.height = 40;

    flash(c, u, a1);
    await tester.pumpAndSettle();

    expect(find.byType(CompositedTransformFollower), findsNothing);
  });

  testWidgets('旁白轮(带工具):不弹锚定泡,归弹幕', (tester) async {
    final scroll = ScrollController();
    final (c, u, _) = await harness(tester, scroll, stick: false);
    final a2 = AssistantMsg()
      ..text = '旁白叙述'
      ..streaming = false
      ..tools.add(ToolItem(id: 't1', name: 'bash')..running = false);
    c.items.add(a2);

    flash(c, u, a2);
    await tester.pumpAndSettle();

    expect(find.byType(CompositedTransformFollower), findsNothing);
  });

  testWidgets('点气泡:展开时间轴并收泡;时间轴开着后续 flash 不再弹', (tester) async {
    final scroll = ScrollController();
    final (c, u, a1) = await harness(tester, scroll, stick: false);

    flash(c, u, a1);
    await tester.pumpAndSettle();
    expect(u.runOpen, false);

    await tester.tap(
      find.descendant(
        of: find.byType(CompositedTransformFollower),
        matching: find.text('答案正文'),
      ),
    );
    await tester.pumpAndSettle();
    expect(u.runOpen, true);
    expect(find.byType(CompositedTransformFollower), findsNothing); // 泡已收

    // 时间轴开着:后续 flash 不弹
    c.replyFlashSeq++;
    c.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.byType(CompositedTransformFollower), findsNothing);
  });

  testWidgets('时间轴已开:内容本就可见,不弹', (tester) async {
    final scroll = ScrollController();
    final (c, u, a1) = await harness(tester, scroll, stick: false);
    u.runOpen = true;
    c.notifyListeners();
    await tester.pumpAndSettle();
    flash(c, u, a1);
    await tester.pumpAndSettle();
    expect(find.byType(CompositedTransformFollower), findsNothing);
  });

  testWidgets('末轮正文落定:贴底不弹(答案气泡在视口);条滚出视口也不弹', (tester) async {
    final scroll = ScrollController();
    final (c, u, a1) = await harness(tester, scroll, stick: true);

    // 模拟 assistant 事件对末轮的 flash(仍是末轮):贴底+末轮 → 不弹
    flash(c, u, a1);
    await tester.pumpAndSettle();
    expect(find.byType(CompositedTransformFollower), findsNothing);

    // 条滚出视口(几何失效)→ 同样的 flash 也不弹
    scroll.jumpTo(600);
    await tester.pumpAndSettle();
    c.replyFlashSeq++;
    c.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.byType(CompositedTransformFollower), findsNothing);
  });
}
