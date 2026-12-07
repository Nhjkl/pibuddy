import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/ask_card.dart';
import 'package:pibuddy_app/widgets/input_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';

// 输入框只在用户点击时聚焦(去掉自动聚焦,页面不再乱跳):
// 1) 主输入框被弹层/对话框盖住期间禁焦,路由 pop 后框架不会把焦点(软键盘)还回来——
//    之前关掉任意弹层,键盘都会自己弹出、消息列表跟着重排;
// 2) 决策卡展开「自定义回答」不再 autofocus,点进框才弹键盘。

void main() {
  testWidgets('主输入框:点击才聚焦,关掉弹层后不自动回焦', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = ChatController();
    addTearDown(c.dispose);
    c.thinkLevels = ['minimal', 'low'];
    c.curThink = 'low';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              const Spacer(),
              Builder(
                builder: (context) => TextButton(
                  onPressed: () => showModalBottomSheet<void>(
                    context: context,
                    builder: (_) => const SizedBox(height: 120),
                  ),
                  child: const Text('开弹层'),
                ),
              ),
              InputBar(c),
            ],
          ),
        ),
      ),
    );
    final field = find.byType(TextField);
    final node = tester.widget<TextField>(field).focusNode!;
    // 启动时不自动聚焦
    expect(node.hasFocus, isFalse);
    // 点击才聚焦
    await tester.tap(field);
    await tester.pump();
    expect(node.hasFocus, isTrue);
    // 开弹层:焦点离开输入框,弹层期间不可聚焦
    await tester.tap(find.text('开弹层'));
    await tester.pumpAndSettle();
    expect(node.hasFocus, isFalse);
    expect(node.canRequestFocus, isFalse);
    // 关掉弹层:焦点不回输入框(键盘不会自己弹出)
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    expect(node.hasFocus, isFalse);
    expect(node.canRequestFocus, isTrue);
    // 再点一下照常聚焦
    await tester.tap(field);
    await tester.pump();
    expect(node.hasFocus, isTrue);
  });

  testWidgets('决策卡:展开「自定义回答」不自动聚焦,点进框才聚焦', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = ChatController();
    addTearDown(c.dispose);
    c.pendingReq = UiRequest.fromJson({
      'id': 'r1',
      'kind': 'ask',
      'title': '部署到哪个环境?',
      'message': '背景说明',
      'options': ['staging', 'production'],
      'allowCustom': true,
    });
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: AskCard(c))));
    await tester.tap(find.text('自定义回答'));
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.autofocus, isFalse);
    expect(field.focusNode!.hasFocus, isFalse);
    await tester.tap(find.byType(TextField));
    await tester.pump();
    expect(field.focusNode!.hasFocus, isTrue);
  });
}
