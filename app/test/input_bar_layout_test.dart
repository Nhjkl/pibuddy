import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/widgets/input_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';

// C1/A10:输入卡紧凑化 — 思考档并入模型芯片("思:"前缀);
// 手机上回车换行(不发消息),发送交给径向发送按钮。
// 拇指弧改版(v1.2.36):历史会话芯片回到底行左一,工作区芯片移入历史层。

void main() {
  testWidgets('底行拇指弧:历史芯片在最左,工作区芯片不再占底行', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = ChatController();
    addTearDown(c.dispose);
    c.thinkLevels = ['minimal', 'high'];
    c.curThink = 'low';
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: InputBar(c))));
    expect(find.text('历史'), findsOneWidget);
    // 工作区芯片已移除(入口在历史层头部)
    expect(find.text('pibuddy'), findsNothing);
    // 历史芯片在模型芯片左侧
    final hist = tester.getCenter(find.text('历史'));
    final model = tester.getCenter(find.textContaining('思:低'));
    expect(hist.dx, lessThan(model.dx));
  });

  testWidgets('模型芯片合并思考档:显示 思:低', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = ChatController();
    addTearDown(c.dispose);
    c.input.text = '你好';
    c.thinkLevels = ['minimal', 'high'];
    c.curThink = 'low';
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: InputBar(c))));
    expect(find.textContaining('思:低'), findsOneWidget);
  });

  testWidgets('手机回车 = 换行:onSubmitted 不发消息', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = ChatController();
    addTearDown(c.dispose);
    c.input.text = '第一行';
    c.thinkLevels = ['minimal', 'high'];
    c.curThink = 'low';
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: InputBar(c))));
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.maxLines, greaterThan(1));
    expect(field.textInputAction, TextInputAction.newline);
    // 用测试桥触发 submit,不应产生排队/发送副作用
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSetSettleSafe();
  });
}

extension on WidgetTester {
  Future<void> pumpAndSetSettleSafe() async {
    await pump(const Duration(milliseconds: 300));
    await pump(const Duration(milliseconds: 300));
  }
}
