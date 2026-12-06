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
              // 真实页面由 ChatScreen 监听 c 重建 InputBar;这里自己监听
              ListenableBuilder(
                listenable: c,
                builder: (_, __) => InputBar(c),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    return c;
  }

  /// 长按答案正文:SelectionArea 选中一个词并弹出工具条。
  /// 不用 pumpAndSettle:任务进行中时输入区有常驻动画,永远 settle 不完
  Future<void> openToolbar(WidgetTester tester) async {
    await tester.longPress(find.textContaining('找到问题了'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('长按答案正文:弹出选区工具条(复制选中/引用/复制全文/再问一次)', (
    tester,
  ) async {
    await pumpChat(tester);
    await openToolbar(tester);
    expect(find.text('复制选中'), findsOneWidget);
    expect(find.text('引用'), findsOneWidget);
    expect(find.text('复制全文'), findsOneWidget);
    expect(find.text('再问一次'), findsOneWidget);
  });

  testWidgets('答案工具条·引用:选区进输入框 chip 区', (tester) async {
    final c = await pumpChat(tester);
    await openToolbar(tester);
    await tester.tap(find.text('引用'));
    await tester.pumpAndSettle();
    expect(c.pendingQuotes.length, 1);
    expect(c.pendingQuotes.single.source, 'assistant');
    expect(c.pendingQuotes.single.text, isNotEmpty);
    // chip 出现在输入框上方
    expect(find.byIcon(Icons.format_quote_rounded), findsOneWidget);
    expect(find.textContaining('已加入输入框'), findsOneWidget);
  });

  testWidgets('答案工具条·再问一次:把原提问放回输入框', (tester) async {
    final c = await pumpChat(tester);
    await openToolbar(tester);
    await tester.tap(find.text('再问一次'));
    await tester.pumpAndSettle();
    expect(c.input.text, '帮我看看登录页');
  });

  testWidgets('答案工具条·再问一次:任务进行中不动输入框', (tester) async {
    final c = await pumpChat(tester, busy: true);
    await openToolbar(tester);
    await tester.tap(find.text('再问一次'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(c.input.text, isEmpty);
    expect(find.textContaining('任务进行中'), findsOneWidget);
  });

  testWidgets('流式中的答案不套选区(没有工具条)', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.items.add(
      AssistantMsg()
        ..streaming = true
        ..text = '正在输出中',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(children: [Expanded(child: TranscriptView(c))]),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(SelectionArea), findsNothing);
  });
}
