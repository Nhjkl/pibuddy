import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';
import 'package:pibuddy_app/widgets/code_block.dart';

import 'support/fake_server.dart';

// 子代理详情页「过程」时间轴:与主聊天同款骨架(面板/节点/竖线/可展开行)。
// 走 FakeApi(widget 测试不开真 socket)。注意 running 页面会起 2s 轮询 Timer,
// 用例结束前必须卸载页面让 dispose 取消,否则 flutter_test 报 Timer still pending;
// running 用例也不能 pumpAndSettle(periodic timer 永不 settle)。

Map<String, dynamic> snapOf({
  String status = 'completed',
  String result = '',
  List<Map<String, dynamic>> events = const [],
  String curTool = '',
  String curTitle = '',
}) => {
  'runId': 'r1',
  'agent': 'scout',
  'task': '侦察目标目录',
  'status': status,
  'steps': 3,
  'elapsedMs': 4200,
  'result': result,
  'curTool': curTool,
  'curTitle': curTitle,
  'events': events,
};

ChildRun runOf(String status) =>
    ChildRun(runId: 'r1', agent: 'scout', task: '侦察目标目录', status: status);

// 挂上详情页并等首轮快照落地(_fetch 的微任务在前两帧内完成)
Future<void> mount(WidgetTester t, ChatController c, ToolItem tool) async {
  await t.pumpWidget(MaterialApp(home: ChildDetailPage(c: c, tool: tool)));
  await t.pump();
  await t.pump();
}

// 卸载页面:dispose 取消轮询 Timer(所有用例结束前必调,统一卸载)
Future<void> unmount(WidgetTester t) async {
  await t.pumpWidget(const SizedBox.shrink());
  await t.pump();
}

void main() {
  initTestEnv();

  testWidgets('已完成 run 的时间轴:节点/行/展开/收起', (t) async {
    final snap = snapOf(
      result: 'ok',
      events: [
        {'kind': 'think', 'text': '先想想'},
        {
          'kind': 'tool', 'name': 'bash', 'title': 'ls',
          'preview': 'ls -la', 'result': 'a.txt', 'isError': false, 'durMs': 1200,
        },
        {
          'kind': 'tool', 'name': 'read', 'title': 'read: x.dart',
          'isError': true, 'durMs': 5, 'result': 'Boom',
        },
        {'kind': 'reply', 'text': '好了'},
      ],
    );
    final c = ChatController()..sessionId = 's1';
    addTearDown(c.dispose);
    final api = FakeApi()..onGet = (_) => snap;
    c.api = api;
    final tool = ToolItem(id: 't1', title: '侦察', name: 'subagent')
      ..running = false;
    tool.children.add(runOf('completed'));
    await mount(t, c, tool);

    // 区头计数与各行的节点/文本
    expect(find.text('过程 · 4'), findsOneWidget);
    expect(find.text('bash · ls'), findsOneWidget);
    expect(find.text('read · read: x.dart'), findsOneWidget);
    expect(find.byIcon(Icons.psychology_alt), findsOneWidget);
    expect(find.byIcon(Icons.chat_bubble_outline), findsOneWidget);
    // 耗时:≥1s 显示,durMs 5 不显示(不出现满屏 0s)
    expect(find.text('1s'), findsOneWidget);
    expect(find.text('0s'), findsNothing);
    // 错误行叉
    expect(find.byIcon(Icons.close), findsOneWidget);

    // 点开 bash 行:命令与结果两个代码块(title 只在全屏页 AppBar,行内按类型断言)
    await t.tap(find.text('bash · ls'));
    await t.pumpAndSettle();
    expect(find.byType(CodeBlockView), findsNWidgets(2));
    // 再点一次收起
    await t.tap(find.text('bash · ls'));
    await t.pumpAndSettle();
    expect(find.byType(CodeBlockView), findsNothing);

    // 错误行(read:有 result)点开只有「read · 结果」块,错误结果红字;可收起
    await t.tap(find.text('read · read: x.dart'));
    await t.pumpAndSettle();
    final readBlocks =
        t.widgetList<CodeBlockView>(find.byType(CodeBlockView)).toList();
    expect(readBlocks, hasLength(1));
    expect(readBlocks.single.color, isNotNull);
    await t.tap(find.text('read · read: x.dart'));
    await t.pumpAndSettle();
    expect(find.byType(CodeBlockView), findsNothing);

    // 回复行展开看 markdown 正文(结果卡是 'ok',不冲突)
    await t.tap(find.text('回复 · 2字'));
    await t.pumpAndSettle();
    expect(find.text('好了'), findsOneWidget);
    // 思考行展开看全文
    await t.tap(find.text('思考 · 3字'));
    await t.pumpAndSettle();
    expect(find.text('先想想'), findsOneWidget);
    await unmount(t);
  });

  testWidgets('在跑 run:事件为空显示等待事件…', (t) async {
    final snap = snapOf(status: 'running', result: '进行中');
    final c = ChatController()..sessionId = 's1';
    addTearDown(c.dispose);
    c.api = FakeApi()..onGet = (_) => snap;
    final tool = ToolItem(id: 't1', title: '侦察', name: 'subagent');
    tool.children.add(runOf('running'));
    await mount(t, c, tool);

    // running 且无事件:header 仍显示(计 0),等待占位不丢
    expect(find.text('过程 · 0'), findsOneWidget);
    expect(find.text('等待事件…'), findsOneWidget);
    await unmount(t);
  });

  testWidgets('在跑 run:有事件时末尾追加正在跑的工具行(转圈)', (t) async {
    final snap = snapOf(
      status: 'running',
      result: '进行中',
      curTool: 'read',
      curTitle: 'read: y.dart',
      events: [
        {'kind': 'tool', 'name': 'ls', 'title': 'ls', 'isError': false},
      ],
    );
    final c = ChatController()..sessionId = 's1';
    addTearDown(c.dispose);
    c.api = FakeApi()..onGet = (_) => snap;
    final tool = ToolItem(id: 't1', title: '侦察', name: 'subagent');
    tool.children.add(runOf('running'));
    await mount(t, c, tool);

    expect(find.text('过程 · 1'), findsOneWidget);
    expect(find.text('read · read: y.dart'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await unmount(t);
  });

  testWidgets('在跑 run:curTool 为空(等接口/思考中)显示运行中…', (t) async {
    final snap = snapOf(
      status: 'running',
      result: '进行中',
      events: [
        {'kind': 'tool', 'name': 'ls', 'title': 'ls', 'isError': false},
      ],
    );
    final c = ChatController()..sessionId = 's1';
    addTearDown(c.dispose);
    c.api = FakeApi()..onGet = (_) => snap;
    final tool = ToolItem(id: 't1', title: '侦察', name: 'subagent');
    tool.children.add(runOf('running'));
    await mount(t, c, tool);

    // 结果卡已设非空 result,'运行中…' 唯一属于在跑行
    expect(find.text('运行中…'), findsOneWidget);
    expect(find.byIcon(Icons.cloud_outlined), findsOneWidget);
    await unmount(t);
  });

  testWidgets('旧格式工具行(无 preview/result)不可展开,新行照常展开', (t) async {
    final snap = snapOf(
      result: 'ok',
      events: [
        {'kind': 'tool', 'name': 'ls', 'title': 'ls'},
        {
          'kind': 'tool', 'name': 'bash', 'title': 'pwd',
          'preview': 'pwd', 'result': '/w', 'isError': false, 'durMs': 30,
        },
      ],
    );
    final c = ChatController()..sessionId = 's1';
    addTearDown(c.dispose);
    c.api = FakeApi()..onGet = (_) => snap;
    final tool = ToolItem(id: 't1', title: '侦察', name: 'subagent')
      ..running = false;
    tool.children.add(runOf('completed'));
    await mount(t, c, tool);

    expect(find.text('过程 · 2'), findsOneWidget);
    // 只有 bash 行有展开箭头;旧行点击不展开
    expect(find.byIcon(Icons.expand_more), findsOneWidget);
    expect(find.byType(CodeBlockView), findsNothing);
    await t.tap(find.text('ls'));
    await t.pumpAndSettle();
    expect(find.byType(CodeBlockView), findsNothing);
    // bash 行展开正常(两条:命令 + 结果)
    await t.tap(find.text('bash · pwd'));
    await t.pumpAndSettle();
    expect(find.byType(CodeBlockView), findsNWidgets(2));
    await unmount(t);
  });

  testWidgets('未知 kind 不占行:header 按实际渲染行计数', (t) async {
    final snap = snapOf(
      result: 'ok',
      events: [
        {'kind': 'tool', 'name': 'ls', 'title': 'ls', 'isError': false},
        {'kind': 'xxx'},
        {'kind': 'reply', 'text': '好了'},
      ],
    );
    final c = ChatController()..sessionId = 's1';
    addTearDown(c.dispose);
    c.api = FakeApi()..onGet = (_) => snap;
    final tool = ToolItem(id: 't1', title: '侦察', name: 'subagent')
      ..running = false;
    tool.children.add(runOf('completed'));
    await mount(t, c, tool);

    // 3 个事件里未知 kind 的 1 个被跳过,header 计 2;未知事件不渲染任何行
    expect(find.text('过程 · 2'), findsOneWidget);
    expect(find.text('ls'), findsOneWidget);
    expect(find.text('回复 · 2字'), findsOneWidget);
    await unmount(t);
  });

  testWidgets('非 running 且无可渲染事件:整个「过程」区不显示', (t) async {
    final snap = snapOf(result: 'ok'); // events 为空,已完成
    final c = ChatController()..sessionId = 's1';
    addTearDown(c.dispose);
    c.api = FakeApi()..onGet = (_) => snap;
    final tool = ToolItem(id: 't1', title: '侦察', name: 'subagent')
      ..running = false;
    tool.children.add(runOf('completed'));
    await mount(t, c, tool);

    // 不再出现「过程 · 0」+ 空白;结果区仍在
    expect(find.textContaining('过程'), findsNothing);
    expect(find.text('结果'), findsOneWidget);
    await unmount(t);
  });

  testWidgets('折叠条字数走 fmtTok:1500 字显示「1.5k字」,长按正文复制', (t) async {
    final snap = snapOf(
      result: 'ok',
      events: [
        {'kind': 'reply', 'text': '好' * 1500},
        {'kind': 'think', 'text': '思' * 3000},
      ],
    );
    final c = ChatController()..sessionId = 's1';
    addTearDown(c.dispose);
    c.api = FakeApi()..onGet = (_) => snap;
    final tool = ToolItem(id: 't1', title: '侦察', name: 'subagent')
      ..running = false;
    tool.children.add(runOf('completed'));
    await mount(t, c, tool);

    // 与主聊天 _tlText/_tlThinking 同格式(4000 字 → 4.0k字)
    expect(find.text('回复 · 1.5k字'), findsOneWidget);
    expect(find.text('思考 · 3.0k字'), findsOneWidget);
    // 展开回复行,长按正文复制(对齐主聊天)
    await t.ensureVisible(find.text('回复 · 1.5k字'));
    await t.tap(find.text('回复 · 1.5k字'));
    await t.pumpAndSettle();
    final body = find.textContaining('好好好');
    expect(body, findsOneWidget);
    // 1500 字段落远高于内滚窗口(260):ensureVisible 滚到段顶后,取段顶下方
    // 视口内一点长按(窗口任意点都命中外层 GestureDetector 的 onLongPress)
    await t.ensureVisible(body);
    await t.pumpAndSettle();
    final r = t.getRect(body);
    final y = (r.top + 12).clamp(8.0, 588.0);
    await t.longPressAt(Offset(r.left + 12, y));
    await t.pumpAndSettle();
    expect(find.text('已复制'), findsOneWidget);
    await unmount(t);
  });
}
