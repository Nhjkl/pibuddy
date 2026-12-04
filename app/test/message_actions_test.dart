import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';
import 'package:pibuddy_app/widgets/input_bar.dart';

void main() {
  /// 造一条已完成的问答轮:用户问 + AI 答
  Future<ChatController> pumpChat(
    WidgetTester tester, {
    bool busy = false,
  }) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.items.add(UserMsg('帮我看看登录页'));
    c.items.add(
      AssistantMsg()
        ..streaming = false
        ..text = '找到问题了,validator 缺失。',
    );
    c.busy = busy;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              Expanded(child: TranscriptView(c)),
              InputBar(c),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    return c;
  }

  Future<void> openActions(WidgetTester tester) async {
    final target = find.textContaining('找到问题了');
    expect(target, findsOneWidget);
    final g = find.byWidgetPredicate(
      (w) => w is GestureDetector && w.onLongPress != null,
    );
    final el = g.at(1).evaluate().first;
    final rb = el.renderObject as RenderBox;
    final center = rb.localToGlobal(rb.size.center(Offset.zero));
    await tester.longPressAt(center);
    await tester.pumpAndSettle();
  }

  testWidgets('长按答案气泡:弹出操作菜单(复制全文/重新生成)', (tester) async {
    await pumpChat(tester);
    await openActions(tester);
    expect(find.text('复制全文'), findsOneWidget);
    expect(find.text('重新生成'), findsOneWidget);
  });

  testWidgets('答案菜单·重新生成:把原提问放回输入框', (tester) async {
    final c = await pumpChat(tester);
    await openActions(tester);
    await tester.tap(find.text('重新生成'));
    await tester.pumpAndSettle();
    expect(c.input.text, '帮我看看登录页');
  });

  testWidgets('busy 时输入卡顶部出现渐变进度线,空闲时没有', (tester) async {
    final c = await pumpChat(tester, busy: true);
    bool hasLine() => tester
        .widgetList(
          find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == '_BusyProgressLine',
          ),
        )
        .isNotEmpty;
    expect(hasLine(), true, reason: 'busy 时应显示进度线');
    // 空闲:用新 controller 重建整个树(InputBar 不监听 controller,靠父级 setState 重建)
    c.busy = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              Expanded(child: TranscriptView(c)),
              InputBar(c),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    expect(hasLine(), false, reason: '空闲时不应显示进度线');
  });
}
