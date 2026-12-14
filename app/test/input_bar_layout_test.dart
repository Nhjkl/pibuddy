import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/util.dart';
import 'package:pibuddy_app/widgets/input_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';

// C1/A10:输入卡紧凑化 — 思考档并入模型芯片("思:"前缀);
// 手机上回车换行(不发消息),发送交给径向发送按钮。
// C-v2:工作区 + 历史合并成树,入口是输入卡顶部路径条;底行只留模型/图片/发送。

void main() {
  testWidgets('顶部路径条是工作区/历史唯一入口:底行不再有历史芯片', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = ChatController();
    addTearDown(c.dispose);
    c.settings.cwd = '/home/u/proj-a';
    c.serverHome = '/home/u';
    c.thinkLevels = ['minimal', 'high'];
    c.curThink = 'low';
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: InputBar(c))));
    expect(find.byKey(const ValueKey('path-bar')), findsOneWidget);
    // 路径折 ~、monospace 小字,右侧「切换」
    expect(find.text('~/proj-a'), findsOneWidget);
    expect(find.text('切换'), findsOneWidget);
    // 历史芯片已去掉(入口上移到路径条)
    expect(find.text('历史'), findsNothing);
    // 路径条在模型芯片上方、独立成行
    final bar = tester.getCenter(find.byKey(const ValueKey('path-bar')));
    final model = tester.getCenter(find.textContaining('思:低'));
    expect(bar.dy, lessThan(model.dy));
  });

  testWidgets('临时会话时路径条显示 ⚡ 标记而不是文件夹', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = ChatController();
    addTearDown(c.dispose);
    c.temp = true;
    c.thinkLevels = ['minimal', 'high'];
    c.curThink = 'low';
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: InputBar(c))));
    final bar = find.byKey(const ValueKey('path-bar'));
    expect(bar, findsOneWidget);
    expect(
      find.descendant(of: bar, matching: find.byIcon(Icons.bolt_rounded)),
      findsOneWidget,
    );
  });

  testWidgets('上下文用量:顶边条常显 + 路径条右端百分比,点百分比直开明细', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final c = ChatController();
    addTearDown(c.dispose);
    c.curModel = 'kimi/kimi-k2';
    c.modelCw['kimi/kimi-k2'] = 200000;
    c.thinkLevels = ['minimal', 'high'];
    c.curThink = 'low';
    // 50% (100k / 200k):条常显(淡色),路径条右端百分比常驻
    c.items.add(
      AssistantMsg()
        ..streaming = false
        ..usage = {'input': 90000, 'cacheRead': 8000, 'cacheWrite': 0, 'output': 2000},
    );
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(listenable: c, builder: (_, _) => InputBar(c)),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('ctx-bar')), findsOneWidget);
    expect(find.text('50%'), findsOneWidget);
    // 百分比在路径条内、「切换」左侧
    final pct = tester.getCenter(find.byKey(const ValueKey('ctx-pct')));
    final sw = tester.getCenter(find.text('切换'));
    expect(pct.dy, sw.dy);
    expect(pct.dx, lessThan(sw.dx));

    // 65% (130k / 200k):数字跟着变
    (c.items.single as AssistantMsg).usage = {
      'input': 80000,
      'cacheRead': 40000,
      'cacheWrite': 8000,
      'output': 2000,
    };
    c.refresh();
    await tester.pump();
    expect(find.text('65%'), findsOneWidget);

    // 点百分比 → 直开用量明细(7 行明细不变)
    addTearDown(() => LayerGuard.end('ctxSheet'));
    await tester.tap(find.byKey(const ValueKey('ctx-pct')));
    await tester.pumpAndSettle();
    expect(find.textContaining('上下文窗口'), findsOneWidget);
    expect(find.text('其中缓存命中'), findsOneWidget);
    expect(find.text('总计'), findsOneWidget);
  });

  testWidgets('无 usage 快照或窗口未知时用量条与百分比整块隐藏', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = ChatController();
    addTearDown(c.dispose);
    c.thinkLevels = ['minimal', 'high'];
    c.curThink = 'low';
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: InputBar(c))));
    expect(find.byKey(const ValueKey('ctx-bar')), findsNothing);
    expect(find.textContaining('%'), findsNothing);
    // 有快照但当前模型窗口未知 → 同样隐藏
    c.items.add(
      AssistantMsg()
        ..streaming = false
        ..usage = {'input': 1000, 'cacheRead': 0, 'cacheWrite': 0, 'output': 0},
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('ctx-bar')), findsNothing);
  });

  test('shortHome / compactPath:折 ~ 与长路径截尾', () {
    expect(shortHome('/home/u/a/b', '/home/u'), '~/a/b');
    expect(shortHome('/home/u', '/home/u'), '~');
    expect(shortHome('/opt/x', '/home/u'), '/opt/x');
    expect(compactPath('~/a/b'), '~/a/b');
    final long = compactPath('~/dev/mobile/flutter/apps/demo/very-long-name');
    expect(long, startsWith('…'));
    expect(long, endsWith('/very-long-name'));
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
