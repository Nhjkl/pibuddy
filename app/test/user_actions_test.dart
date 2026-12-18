import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';

import 'support/fake_server.dart';

// A1:用户气泡长按 → 自带上下文菜单(复制全文/编辑重发/全选),
// 不再被 SelectableText 的系统英文菜单抢走;编辑重发把全文放回输入框。

void main() {
  tearDown(resetTestEnv);
  Future<ChatController> pumpChat(WidgetTester tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.items.add(UserMsg('帮我看看登录页'));
    c.items.add(
      AssistantMsg()
        ..streaming = false
        ..text = '找到问题了,validator 缺失。',
    );
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    await tester.pump();
    return c;
  }

  Future<void> longPressUser(WidgetTester tester) async {
    final target = find.text('帮我看看登录页');
    await tester.longPress(target);
    await tester.pumpAndSettle();
  }

  testWidgets('长按用户气泡:出现中文菜单(复制全文/编辑重发),无英文 Copy', (tester) async {
    await pumpChat(tester);
    await longPressUser(tester);
    expect(find.text('复制全文'), findsOneWidget);
    expect(find.text('编辑重发'), findsOneWidget);
    expect(find.text('全选'), findsOneWidget);
    expect(find.text('Copy'), findsNothing);
  });

  testWidgets('菜单·编辑重发:全文放回输入框,菜单关闭', (tester) async {
    final c = await pumpChat(tester);
    await longPressUser(tester);
    await tester.tap(find.text('编辑重发'));
    await tester.pumpAndSettle();
    expect(c.input.text, '帮我看看登录页');
    expect(find.text('编辑重发'), findsNothing);
  });

  testWidgets('菜单·复制全文:工具条收起 + 出现已复制提示', (tester) async {
    await pumpChat(tester);
    await longPressUser(tester);
    await tester.tap(find.text('复制全文'));
    await tester.pumpAndSettle();
    expect(find.text('已复制全文'), findsOneWidget);
    expect(find.text('复制全文'), findsNothing);
  });
}
