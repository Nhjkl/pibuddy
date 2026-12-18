import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';

import 'support/fake_server.dart';

void main() {
  tearDown(resetTestEnv);
  Future<void> pumpItems(WidgetTester tester, List<ChatItem> items) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.items.addAll(items);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    await tester.pump();
  }

  testWidgets('同一天的多轮对话:只有一条"今天"分隔', (tester) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await pumpItems(tester, [
      UserMsg('第一问', ts: now),
      AssistantMsg()..text = '答1',
      UserMsg('第二问', ts: now),
      AssistantMsg()..text = '答2',
    ]);
    expect(find.text('今天'), findsOneWidget);
  });

  testWidgets('跨天对话:插入"昨天"+"今天"两条分隔', (tester) async {
    final now = DateTime.now();
    final yesterday = now
        .subtract(const Duration(days: 1))
        .millisecondsSinceEpoch;
    await pumpItems(tester, [
      UserMsg('昨天的问题', ts: yesterday),
      AssistantMsg()..text = '昨天的回答',
      UserMsg('今天的问题', ts: now.millisecondsSinceEpoch),
      AssistantMsg()..text = '今天的回答',
    ]);
    expect(find.text('昨天'), findsOneWidget);
    expect(find.text('今天'), findsOneWidget);
  });

  testWidgets('无时间戳的消息:不插入日期分隔', (tester) async {
    await pumpItems(tester, [UserMsg('q'), AssistantMsg()..text = 'a']);
    expect(find.text('今天'), findsNothing);
    expect(find.text('昨天'), findsNothing);
  });
}
