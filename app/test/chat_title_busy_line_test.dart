// 顶栏标题的“正在…”行读流式增量(最近流式轮的 tools running/thinkOpen/text),
// 而页面结构签名刻意不含这些值:标题必须自订阅 controller 才能跟着刷新。
// 走真实 ChatScreen 路径;notifyListeners 经 dynamic 调用(与现有测试一致)。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/store.dart';
import 'package:pibuddy_app/util.dart';
import 'package:pibuddy_app/widgets/chat_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_server.dart';

// 只认顶栏标题这一行:正文时间轴的同名文案(如思考折叠条)不掺和
Finder _title(String s) =>
    find.descendant(of: find.byType(AppBar), matching: find.text(s));

Future<void> _pumpApp(WidgetTester t) async {
  // defToken 现为空串:不种配置会弹设置页盖住聊天页
  // 用 setMockInitialValues 保留 flutter_test 的 HTTP 400 mock:启动链探测
  // 请求拿 ApiException 干净收敛,不挂真 socket 等 10s 超时(pending timer)。
  SharedPreferences.setMockInitialValues({
    K.serverUrl: 'http://127.0.0.1:9',
    K.token: 'test-token',
    K.cwd: '/tmp',
  });
  await t.pumpWidget(const MaterialApp(home: ChatScreen()));
  await t.pump(); // _boot microtask
}

void main() {
  setUp(resetTestEnv);
  tearDown(resetTestEnv);
  testWidgets('流式期间顶栏“正在…”行跟随增量刷新(标题自订阅)', (t) async {
    await _pumpApp(t);
    final c = (t.state(find.byType(ChatScreen)) as dynamic).c;

    // 垫一条用户消息:items 非空后,②③④ 全是纯流式增量,不触发整页签名变化
    c.items.add(UserMsg('问', ts: 1700000000000));

    // ① 忙碌开始、尚无流式轮:准备中…
    c.busy = true;
    c.notifyListeners();
    await t.pump();
    expect(_title('准备中…'), findsOneWidget);

    // ② 流式轮进入思考(签名不含此增量):思考中…
    final turn = AssistantMsg()
      ..streaming = true
      ..thinkOpen = true
      ..ts = DateTime.now().millisecondsSinceEpoch;
    c.items.add(turn);
    c.notifyListeners();
    await t.pump();
    expect(_title('思考中…'), findsOneWidget);

    // ③ 思考收束、工具开跑:工具名 · 目标,“思考中…”消失
    turn.thinkOpen = false;
    final tool = ToolItem(id: 't1', name: 'bash', title: 'ls')..running = true;
    turn.tools.add(tool);
    c.notifyListeners();
    await t.pump();
    expect(_title('${prettyTool('bash')} · ls'), findsOneWidget);
    expect(_title('思考中…'), findsNothing);

    // ④ 工具收尾、文本开涨:回答中…
    tool.running = false;
    turn.text = '你好';
    c.notifyListeners();
    await t.pump();
    expect(_title('回答中…'), findsOneWidget);

    // ⑤ 忙碌结束:整行消失
    c.busy = false;
    c.notifyListeners();
    await t.pump();
    expect(_title('回答中…'), findsNothing);

    await t.pumpWidget(const SizedBox());
  });

  testWidgets('子代理工具(盲窗占位 children 非空)显「子代理 · agent」,不出英文工具名', (t) async {
    await _pumpApp(t);
    final c = (t.state(find.byType(ChatScreen)) as dynamic).c;
    c.items.add(UserMsg('问', ts: 1700000000000));
    c.busy = true;
    final turn = AssistantMsg()
      ..streaming = true
      ..ts = DateTime.now().millisecondsSinceEpoch;
    final tool = ToolItem(id: 's1', name: 'subagent', title: 'reviewer');
    tool.children.add(
      ChildRun(
        runId: '~pending/s1',
        agent: 'reviewer',
        task: '',
        status: 'preparing',
      ),
    );
    turn.tools.add(tool);
    c.items.add(turn);
    c.notifyListeners();
    await t.pump();
    expect(_title('子代理 · reviewer'), findsOneWidget);
    expect(_title('subagent · reviewer'), findsNothing);

    await t.pumpWidget(const SizedBox());
  });
}
