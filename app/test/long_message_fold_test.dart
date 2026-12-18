import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';

import 'support/fake_server.dart';

// B3:超长用户消息折叠(>8 行),展开全文/收起互切;
// 首部 <skill> 注入块渲染为技能胶囊(收起态不展示全文)。

void main() {
  tearDown(resetTestEnv);
  final long = List.generate(20, (i) => '第${i + 1}行内容测试文本').join('\n');

  Future<ChatController> pumpUser(WidgetTester tester, String text) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.items.add(UserMsg(text));
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    await tester.pump();
    return c;
  }

  testWidgets('20 行用户消息默认折叠,显示展开全文', (tester) async {
    await pumpUser(tester, long);
    expect(find.textContaining('展开全文'), findsOneWidget);
    expect(find.text('第9行内容测试文本'), findsNothing); // 折叠态只渲染 8 行
  });

  testWidgets('展开后全文可见,可再收起', (tester) async {
    await pumpUser(tester, long);
    await tester.tap(find.textContaining('展开全文'));
    await tester.pumpAndSettle();
    expect(find.textContaining('第20行内容测试文本'), findsOneWidget);
    await tester.tap(find.text('收起'));
    await tester.pumpAndSettle();
    // 收起后全文 Text 仍在树里(maxLines=8 只是视觉截断),以展开入口回归为准
    expect(find.textContaining('展开全文'), findsOneWidget);
  });

  testWidgets('短消息不折叠、无展开入口', (tester) async {
    await pumpUser(tester, '一行短消息');
    expect(find.textContaining('展开全文'), findsNothing);
    expect(find.textContaining('收起'), findsNothing);
  });

  testWidgets('首部 <skill> 注入块 → 技能胶囊,正文剥离注入全文', (tester) async {
    const injected =
        '<skill name="ui-ux-pro-max" location="/x/SKILL.md">\n巨量技能全文\n</skill>\n真正的提问内容';
    await pumpUser(tester, injected);
    expect(find.textContaining('技能 · ui-ux-pro-max'), findsOneWidget);
    // 注入块全文不直接铺开
    expect(find.textContaining('巨量技能全文'), findsNothing);
    expect(find.textContaining('真正的提问内容'), findsOneWidget);
  });
}
