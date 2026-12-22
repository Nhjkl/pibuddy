import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/child_detail.dart';
import 'package:pibuddy_app/widgets/code_block.dart';
import 'package:pibuddy_app/widgets/radial_menu.dart';

import 'support/fake_server.dart';

// 子代理详情页「过程」时间轴:与主聊天同款骨架(面板/节点/竖线/可展开行)。
// 渲染用例走 FakeApi;插话发送用例走 FakeServer 真 socket(记录请求体/模拟 409)。
// 注意 running 页面会起 2s 轮询 Timer,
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
  await t.pumpWidget(
    MaterialApp(
      home: ChildDetailPage(c: c, tool: tool),
    ),
  );
  await t.pump();
  await t.pump();
}

// 卸载页面:dispose 取消轮询 Timer(所有用例结束前必调,统一卸载)
Future<void> unmount(WidgetTester t) async {
  await t.pumpWidget(const SizedBox.shrink());
  await t.pump();
}

// FakeServer 版挂载:GET children/:runId 回 [snap],POST steer 回 [steerStatus]
//     (成功时把插话写进 snap.events、pending 置为 queued,模拟服务端立即落轨迹,
// 发送后轮询不闪行)。
// 真 socket 的启动/请求/回包都要在 runAsync 窗口里完成,首轮快照也一并落地
Future<({FakeServer server, ChatController c})> bootSrv(
  WidgetTester t,
  Map<String, dynamic> snap, {
  int steerStatus = 200,
}) async {
  final server = await startFakeServer(t);
  late ChatController c;
  // snapOf 的 events 是 const 不可变列表,换成可变副本:POST 成功时要往里追加落盘行
  snap['events'] = [...((snap['events'] ?? const []) as List)];
  await t.runAsync(() async {
    server.routes['GET /api/sessions/s1/children/r1'] = (req, _) =>
        FakeServer.json(req, snap);
    server
        .routes['POST /api/sessions/s1/children/r1/steer'] = (req, body) async {
      if (steerStatus < 400) {
        (snap['events'] as List).add({'kind': 'user', 'text': body['text']});
        snap['pending'] = 1; // 服务端 truth:插话已入队,细节快照带回同值
      }
      await FakeServer.json(req, {
        'ok': true,
        'queued': 1,
      }, status: steerStatus);
    };
    c = ctrlFor(server)..sessionId = 's1';
    final tool = ToolItem(id: 't1', title: '侦察', name: 'subagent')
      ..running = (snap['status'] == 'running');
    tool.children.add(runOf((snap['status'] ?? 'running') as String));
    await t.pumpWidget(
      MaterialApp(
        home: ChildDetailPage(c: c, tool: tool),
      ),
    );
    await t.pump();
    await Future<void>.delayed(const Duration(milliseconds: 120));
    await t.pump();
  });
  addTearDown(c.dispose);
  return (server: server, c: c);
}

void main() {
  tearDown(resetTestEnv);
  initTestEnv();

  testWidgets('已完成 run 的时间轴:节点/行/展开/收起', (t) async {
    final snap = snapOf(
      result: 'ok',
      events: [
        {'kind': 'think', 'text': '先想想'},
        {
          'kind': 'tool',
          'name': 'bash',
          'title': 'ls',
          'preview': 'ls -la',
          'result': 'a.txt',
          'isError': false,
          'durMs': 1200,
        },
        {
          'kind': 'tool',
          'name': 'read',
          'title': 'read: x.dart',
          'isError': true,
          'durMs': 5,
          'result': 'Boom',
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
    final readBlocks = t
        .widgetList<CodeBlockView>(find.byType(CodeBlockView))
        .toList();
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
          'kind': 'tool',
          'name': 'bash',
          'title': 'pwd',
          'preview': 'pwd',
          'result': '/w',
          'isError': false,
          'durMs': 30,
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

    // 「过程」区整区(含 header)不显示;结果区仍在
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

  testWidgets('worktree run:任务卡 header 显示分支标识;无 worktree 不显示', (t) async {
    final c = ChatController()..sessionId = 's1';
    addTearDown(c.dispose);
    c.api = FakeApi()..onGet = (_) => snapOf(result: 'ok');
    final tool = ToolItem(id: 't1', title: '侦察', name: 'subagent')
      ..running = false;
    tool.children.add(
      ChildRun(
        runId: 'r1',
        agent: 'scout',
        task: '侦察目标目录',
        status: 'completed',
        worktree: {
          'name': 'fix-bug',
          'path': '/repo-wt/fix-bug',
          'branch': 'pibuddy/fix-bug',
        },
      ),
    );
    await mount(t, c, tool);

    expect(find.text('pibuddy/fix-bug'), findsOneWidget);
    expect(find.byIcon(Icons.call_split_rounded), findsOneWidget);
    await unmount(t);

    // 回归保护:无 worktree 的 run 与现在完全一致(不渲染分支行)
    final c2 = ChatController()..sessionId = 's1';
    addTearDown(c2.dispose);
    c2.api = FakeApi()..onGet = (_) => snapOf(result: 'ok');
    final tool2 = ToolItem(id: 't1', title: '侦察', name: 'subagent')
      ..running = false;
    tool2.children.add(runOf('completed'));
    await mount(t, c2, tool2);

    expect(find.byIcon(Icons.call_split_rounded), findsNothing);
    expect(find.text('pibuddy/fix-bug'), findsNothing);
    await unmount(t);
  });

  testWidgets('历史 run 无 worktree:从详情快照回退取分支标识', (t) async {
    // 历史重建的 run 不带 worktree,服务端详情快照(findHistoricalRun 回传 jsonl 原始记录)有
    final snap = snapOf(result: 'ok')
      ..['worktree'] = {
        'name': 'fix-bug',
        'path': '/repo-wt/fix-bug',
        'branch': 'pibuddy/fix-bug',
      };
    final c = ChatController()..sessionId = 's1';
    addTearDown(c.dispose);
    c.api = FakeApi()..onGet = (_) => snap;
    final tool = ToolItem(id: 't1', title: '侦察', name: 'subagent')
      ..running = false;
    tool.children.add(runOf('completed')); // run 本身无 worktree
    await mount(t, c, tool);

    expect(find.text('pibuddy/fix-bug'), findsOneWidget);
    expect(find.byIcon(Icons.call_split_rounded), findsOneWidget);
    await unmount(t);

    // 快照的 worktree 形状不对(branch 非 String)不炸:整行不渲染
    final snapBad = snapOf(result: 'ok')
      ..['worktree'] = <String, dynamic>{'name': 'x', 'branch': 42};
    final c2 = ChatController()..sessionId = 's1';
    addTearDown(c2.dispose);
    c2.api = FakeApi()..onGet = (_) => snapBad;
    final tool2 = ToolItem(id: 't1', title: '侦察', name: 'subagent')
      ..running = false;
    tool2.children.add(runOf('completed'));
    await mount(t, c2, tool2);

    expect(find.byIcon(Icons.call_split_rounded), findsNothing);
    await unmount(t);
  });

  testWidgets('user 插话行:全文展示 + 计入行数 + 完成页无「等送达」', (t) async {
    final snap = snapOf(
      result: 'ok',
      events: [
        {'kind': 'tool', 'name': 'bash', 'title': 'ls', 'isError': false},
        {'kind': 'user', 'text': '重点看 tokens.dart'},
        {'kind': 'reply', 'text': '好的'},
      ],
    );
    final c = ChatController()..sessionId = 's1';
    addTearDown(c.dispose);
    c.api = FakeApi()..onGet = (_) => snap;
    final tool = ToolItem(id: 't1', title: '侦察', name: 'subagent')
      ..running = false;
    tool.children.add(runOf('completed'));
    await mount(t, c, tool);

    expect(find.text('过程 · 3'), findsOneWidget); // user 行计入可渲染行
    expect(find.text('重点看 tokens.dart'), findsOneWidget);
    expect(find.byIcon(Icons.front_hand_outlined), findsOneWidget);
    expect(find.text('等送达'), findsNothing);
    await unmount(t);
  });

  testWidgets('底栏常驻:running 可编辑,完成后只读、发送禁用、hint 提示已结束', (t) async {
    final snapRun = snapOf(status: 'running', result: '进行中');
    final c1 = ChatController()..sessionId = 's1';
    addTearDown(c1.dispose);
    c1.api = FakeApi()..onGet = (_) => snapRun;
    final tool1 = ToolItem(id: 't1', title: '侦察', name: 'subagent');
    tool1.children.add(runOf('running'));
    await mount(t, c1, tool1);

    expect(find.byType(ChildSteerBar), findsOneWidget);
    var tf = t.widget<TextField>(find.byType(TextField));
    expect(tf.readOnly, isFalse);
    expect(tf.controller!.text, '进度?'); // 输入框默认「进度?」
    expect(
      t
          .widget<IconButton>(
            find.ancestor(
              of: find.byIcon(Icons.send_outlined),
              matching: find.byType(IconButton),
            ),
          )
          .onPressed,
      isNotNull,
    );
    await unmount(t);

    final snapDone = snapOf(result: 'ok');
    final c2 = ChatController()..sessionId = 's1';
    addTearDown(c2.dispose);
    c2.api = FakeApi()..onGet = (_) => snapDone;
    final tool2 = ToolItem(id: 't1', title: '侦察', name: 'subagent')
      ..running = false;
    tool2.children.add(runOf('completed'));
    await mount(t, c2, tool2);

    // 底栏仍在:TextField 只读(hint 指明已结束),发送键禁用
    expect(find.byType(ChildSteerBar), findsOneWidget);
    tf = t.widget<TextField>(find.byType(TextField));
    expect(tf.readOnly, isTrue);
    expect(tf.decoration!.hintText, '子代理已结束，无法插话');
    expect(
      t
          .widget<IconButton>(
            find.ancestor(
              of: find.byIcon(Icons.send_outlined),
              matching: find.byType(IconButton),
            ),
          )
          .onPressed,
      isNull,
    );
    await unmount(t);
  });

  testWidgets('插话发送:POST body {text} + 乐观 user 行', (t) async {
    final srv = await bootSrv(t, snapOf(status: 'running', result: '进行中'));
    await t.enterText(find.byType(TextField), '先看一下 config.dart');
    await t.runAsync(() async {
      await t.tap(find.byIcon(Icons.send_outlined));
      await t.pump();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      await t.pump();
    });

    expect(srv.server.bodiesFor('/api/sessions/s1/children/r1/steer').single, {
      'text': '先看一下 config.dart',
    });
    expect(find.text('先看一下 config.dart'), findsOneWidget);
    expect(find.byIcon(Icons.front_hand_outlined), findsOneWidget);
    // 请求结束:输入框重置为「进度?」并全选(点发送 = 再问一次进度)
    final ctrl = t.widget<TextField>(find.byType(TextField)).controller!;
    expect(ctrl.text, '进度?');
    expect(ctrl.selection, const TextSelection(baseOffset: 0, extentOffset: 3));
    await unmount(t);
  });

  testWidgets('插话 409:SnackBar 提示,输入重置为「进度?」', (t) async {
    final srv = await bootSrv(
      t,
      snapOf(status: 'running', result: '进行中'),
      steerStatus: 409,
    );
    await t.enterText(find.byType(TextField), '还在吗');
    await t.runAsync(() async {
      await t.tap(find.byIcon(Icons.send_outlined));
      await t.pump();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      await t.pump();
    });

    expect(find.text('子代理已结束，无法插话'), findsOneWidget);
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text, '进度?');
    expect(
      srv.server.bodiesFor('/api/sessions/s1/children/r1/steer'),
      hasLength(1),
    );
    await unmount(t);
  });

  testWidgets('输入框默认「进度?」:点发送直发', (t) async {
    final srv = await bootSrv(t, snapOf(status: 'running', result: '进行中'));
    await t.runAsync(() async {
      await t.tap(find.byIcon(Icons.send_outlined));
      await t.pump();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      await t.pump();
    });

    expect(srv.server.bodiesFor('/api/sessions/s1/children/r1/steer').single, {
      'text': '进度?',
    });
    expect(find.byIcon(Icons.front_hand_outlined), findsOneWidget);
    await unmount(t);
  });

  testWidgets('中止键:running 页为红色实心 BrandDotButton,点按发 abort;完成后不显示', (t) async {
    final srv = await bootSrv(t, snapOf(status: 'running', result: '进行中'));
    expect(find.byType(BrandDotButton), findsOneWidget);
    final btn = t.widget<BrandDotButton>(find.byType(BrandDotButton));
    expect(btn.icon, Icons.stop_rounded);
    expect(
      btn.color,
      Theme.of(t.element(find.byType(BrandDotButton))).colorScheme.error,
    );
    await t.runAsync(() async {
      await t.tap(find.byType(BrandDotButton));
      await Future<void>.delayed(const Duration(milliseconds: 120));
      await t.pump();
    });
    expect(srv.server.hitsOf('POST', '/api/sessions/s1/children/r1/abort'), 1);
    await unmount(t);

    final c2 = ChatController()..sessionId = 's1';
    addTearDown(c2.dispose);
    c2.api = FakeApi()..onGet = (_) => snapOf(result: 'ok');
    final tool2 = ToolItem(id: 't1', title: '侦察', name: 'subagent')
      ..running = false;
    tool2.children.add(runOf('completed'));
    await mount(t, c2, tool2);
    expect(find.byType(BrandDotButton), findsNothing);
    await unmount(t);
  });

  testWidgets('并行 2 个 run:切换 chips 挂在底栏输入栏上方,不在 body 列表', (t) async {
    final c = ChatController()..sessionId = 's1';
    addTearDown(c.dispose);
    c.api = FakeApi()..onGet = (_) => snapOf(status: 'running', result: '进行中');
    final tool = ToolItem(id: 't1', title: '侦察', name: 'subagent')
      ..running = true;
    tool.children
      ..add(runOf('running'))
      ..add(ChildRun(runId: 'r2', agent: 'coder', task: '修一个 bug'));
    await mount(t, c, tool);

    // 不在 body ListView 里(旧位置)
    expect(
      find.descendant(
        of: find.byType(ListView),
        matching: find.text('coder · 运行中'),
      ),
      findsNothing,
    );
    // 在输入栏上方:chip 顶边 y 小于输入框顶边 y
    final chipsTop = t.getTopLeft(find.text('coder · 运行中')).dy;
    final fieldTop = t.getTopLeft(find.byType(TextField)).dy;
    expect(chipsTop, lessThan(fieldTop));
    await unmount(t);
  });

  testWidgets('已结束:待送达提示行不显示(即便 pending > 0)', (t) async {
    final snap = snapOf(result: 'ok')..['pending'] = 2;
    final c = ChatController()..sessionId = 's1';
    addTearDown(c.dispose);
    c.api = FakeApi()..onGet = (_) => snap;
    final tool = ToolItem(id: 't1', title: '侦察', name: 'subagent')
      ..running = false;
    tool.children.add(runOf('completed'));
    await mount(t, c, tool);

    expect(find.textContaining('条插话'), findsNothing);
    await unmount(t);
  });

  testWidgets('pending 2:最后 2 条 user 行带「等送达」,提示行显示条数', (t) async {
    final snap = snapOf(
      status: 'running',
      result: '进行中',
      events: [
        {'kind': 'user', 'text': '第一条插话'},
        {'kind': 'reply', 'text': '收到'},
        {'kind': 'user', 'text': '第二条插话'},
        {'kind': 'user', 'text': '第三条插话'},
      ],
    )..['pending'] = 2;
    final c = ChatController()..sessionId = 's1';
    addTearDown(c.dispose);
    c.api = FakeApi()..onGet = (_) => snap;
    final tool = ToolItem(id: 't1', title: '侦察', name: 'subagent');
    tool.children.add(runOf('running'));
    await mount(t, c, tool);

    expect(find.text('等送达'), findsNWidgets(2));
    expect(find.textContaining('2 条插话'), findsOneWidget);
    await unmount(t);
  });

  testWidgets('POST 在途时切并行 chip:晚到的成功回包不把 user 行串到新页签', (t) async {
    final server = await startFakeServer(t);
    late ChatController c;
    final snap2 = snapOf(status: 'running', result: '另一路进行中');
    final steerGate = Completer<void>(); // 挂住 steer 响应,制造「在途时切页签」
    var steerReplied = false;
    await t.runAsync(() async {
      server.routes['GET /api/sessions/s1/children/r1'] = (req, _) =>
          FakeServer.json(req, snapOf(status: 'running', result: '进行中'));
      server.routes['GET /api/sessions/s1/children/r2'] = (req, _) =>
          FakeServer.json(req, snap2);
      server.routes['POST /api/sessions/s1/children/r1/steer'] =
          (req, body) async {
            await steerGate.future;
            await FakeServer.json(req, {'ok': true, 'queued': 1});
            steerReplied = true;
          };
      c = ctrlFor(server)..sessionId = 's1';
      final tool = ToolItem(id: 't1', title: '侦察', name: 'subagent')
        ..running = true;
      tool.children
        ..add(ChildRun(runId: 'r1', agent: 'scout', task: '侦察目标目录'))
        ..add(ChildRun(runId: 'r2', agent: 'coder', task: '修一个 bug'));
      await t.pumpWidget(
        MaterialApp(
          home: ChildDetailPage(c: c, tool: tool),
        ),
      );
      await t.pump();
      await Future<void>.delayed(const Duration(milliseconds: 120));
      await t.pump();
    });
    addTearDown(c.dispose);

    // r1 页发送:请求已到服务端、回包被挂住(run 切换 chips 不受 _sending 影响)
    await t.enterText(find.byType(TextField), '给 r1 的插话');
    await t.runAsync(() async {
      await t.tap(find.byIcon(Icons.send_outlined));
      await t.pump();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await t.pump();
    });
    expect(server.hitsOf('POST', '/api/sessions/s1/children/r1/steer'), 1);
    expect(server.hitsOf('GET', '/api/sessions/s1/children/r2'), 0);
    // 在途窗口内切到 r2;新页签只有 r2 自己的快照
    await t.runAsync(() async {
      await t.ensureVisible(find.text('coder · 运行中'));
      await t.tap(find.text('coder · 运行中'));
      await t.pump();
      await Future<void>.delayed(const Duration(milliseconds: 120));
      await t.pump();
    });
    expect(find.text('coder · 运行中'), findsOneWidget); // 已在新页签
    expect(find.text('另一路进行中'), findsOneWidget); // r2 快照已落并应用
    expect(server.hitsOf('GET', '/api/sessions/s1/children/r2'), 1);
    expect(find.byIcon(Icons.front_hand_outlined), findsNothing);
    // 放行回包:成功分支若不校验 runId,会把乐观行追加到 r2 快照上
    await t.runAsync(() async {
      steerGate.complete();
      await t.pump();
      await Future<void>.delayed(const Duration(milliseconds: 120));
      await t.pump();
    });
    expect(steerReplied, isTrue); // 回包确实送达过客户端
    // 早退铁证:修好时回包被丢弃、不补发轮询,草稿也留在输入框;
    // 若丢了 runId 校验,成功分支会再 _fetch()(GET r2 变 2)并 clear 输入
    expect(server.hitsOf('GET', '/api/sessions/s1/children/r2'), 1);
    expect(
      t.widget<TextField>(find.byType(TextField)).controller!.text,
      '给 r1 的插话',
    );
    expect(find.byIcon(Icons.front_hand_outlined), findsNothing);
    await unmount(t);
  });

  testWidgets('发送成功:pending 立即取响应 queued(提示行/等送达立即出现)', (t) async {
    final snap = snapOf(status: 'running', result: '进行中');
    final srv = await bootSrv(t, snap);
    // 发送后触发的那次 GET 挂住:断言落在「POST 已回、GET 未回」窗口,
    // pending 只能来自 POST 响应的 queued,而非下一轮快照
    final getGate = Completer<void>();
    srv.server.routes['GET /api/sessions/s1/children/r1'] = (req, _) async {
      await getGate.future;
      await FakeServer.json(req, snap);
    };

    expect(find.textContaining('条插话'), findsNothing); // 初始无提示行
    await t.enterText(find.byType(TextField), '先看一下 config.dart');
    await t.runAsync(() async {
      await t.tap(find.byIcon(Icons.send_outlined));
      await t.pump();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      await t.pump();
    });
    expect(find.textContaining('1 条插话'), findsOneWidget);
    expect(find.text('等送达'), findsOneWidget);
    // 放行 GET:服务端 truth(pending 同为 1),提示行不闪
    await t.runAsync(() async {
      getGate.complete();
      await t.pump();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      await t.pump();
    });
    expect(find.textContaining('1 条插话'), findsOneWidget);
    await unmount(t);
  });

  testWidgets('插话的回答行:默认展开,头带 label + 首句预览(超 40 字截断)', (t) async {
    final snap = snapOf(
      result: 'ok',
      events: [
        {'kind': 'user', 'text': '重点看 tokens.dart'},
        {'kind': 'reply', 'steer': true, 'text': '这是首句预览\n\n第二段只有展开才可见'},
        {'kind': 'reply', 'steer': true, 'text': '好' * 60},
      ],
    );
    final c = ChatController()..sessionId = 's1';
    addTearDown(c.dispose);
    c.api = FakeApi()..onGet = (_) => snap;
    final tool = ToolItem(id: 't1', title: '侦察', name: 'subagent')
      ..running = false;
    tool.children.add(runOf('completed'));
    await mount(t, c, tool);

    // 行计数当普通 reply 计;节点图标:插话行 + 2 条回答行同款 front_hand
    expect(find.text('过程 · 3'), findsOneWidget);
    expect(find.byIcon(Icons.front_hand_outlined), findsNWidgets(3));
    // 默认展开:正文可见(第二段只在展开态渲染);首句预览在行头
    expect(find.textContaining('第二段只有展开才可见'), findsOneWidget);
    expect(find.text('这是首句预览'), findsWidgets);
    // 长首句截断为 40 字 + …
    expect(find.text('${'好' * 40}…'), findsOneWidget);
    await unmount(t);
  });

  testWidgets('普通 reply 行:无「插话的回答」label,仍默认折叠', (t) async {
    final snap = snapOf(
      result: 'ok',
      events: [
        {'kind': 'reply', 'text': '普通回复'},
        {'kind': 'reply', 'steer': false, 'text': '显式 false 也不算'},
      ],
    );
    final c = ChatController()..sessionId = 's1';
    addTearDown(c.dispose);
    c.api = FakeApi()..onGet = (_) => snap;
    final tool = ToolItem(id: 't1', title: '侦察', name: 'subagent')
      ..running = false;
    tool.children.add(runOf('completed'));
    await mount(t, c, tool);

    expect(find.text('插话的回答'), findsNothing);
    expect(find.text('回复 · 4字'), findsOneWidget);
    expect(find.text('回复 · 12字'), findsOneWidget);
    // 折叠态正文不可见
    expect(find.textContaining('普通回复'), findsNothing);
    expect(find.textContaining('显式 false'), findsNothing);
    await unmount(t);
  });

  testWidgets('手动收起后,下一轮轮询快照不再强开插话的回答行', (t) async {
    final snap = snapOf(
      status: 'running', // 起 2s 轮询,收起后等下一轮快照
      result: '进行中',
      events: [
        {'kind': 'user', 'text': '插话'},
        {'kind': 'reply', 'steer': true, 'text': '回答首句\n\n回答第二段'},
      ],
    );
    final c = ChatController()..sessionId = 's1';
    addTearDown(c.dispose);
    c.api = FakeApi()..onGet = (_) => snap;
    final tool = ToolItem(id: 't1', title: '侦察', name: 'subagent');
    tool.children.add(runOf('running'));
    await mount(t, c, tool);

    expect(find.textContaining('回答第二段'), findsOneWidget); // 默认展开
    await t.tap(find.text('插话的回答'));
    await t.pump();
    await t.pump();
    expect(find.textContaining('回答第二段'), findsNothing); // 已收起
    // events 不变的下一轮轮询快照:不得重新展开
    await t.pump(const Duration(seconds: 2)); // 触发周期轮询
    await t.pump(); // 快照落地
    expect(find.text('插话的回答'), findsOneWidget);
    expect(find.textContaining('回答第二段'), findsNothing);
    await unmount(t);
  });
}
