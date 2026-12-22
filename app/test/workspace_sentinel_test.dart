import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/server_registry.dart';
import 'package:pibuddy_app/settings.dart';
import 'package:pibuddy_app/store.dart';
import 'package:pibuddy_app/widgets/chat_screen.dart';

import 'support/fake_server.dart';
import 'support/prefs.dart';

/// switchWorkspace 占用哨兵:persist:true 且目标目录 running>0 → 挂占用卡
/// (「<name> 里已有 N 个会话在干活」)不切,由三动作裁决;persist:false 永不查;
/// cwd 归一比较(尾随 /)与 worktree 路径同查
void main() {
  tearDown(resetTestEnv);
  initTestEnv();

  /// 相对时间的 ISO 串:秒级回退,避免写死日期随跑测试时刻漂移
  String isoAgo(int seconds) =>
      DateTime.now().subtract(Duration(seconds: seconds)).toIso8601String();

  final rowB = {
    'id': 'sB',
    'name': 'B',
    'path': '/p/sB.jsonl',
    'cwd': '/b',
    'modified': isoAgo(7200),
    'messageCount': 1,
    'running': true,
  };

  Map<String, dynamic> wsRow(
    String cwd, {
    String name = 'B',
    int running = 0,
    String? repo,
  }) => {
    'cwd': cwd,
    'name': name,
    'parent': '/',
    'sessionCount': 2,
    'running': running,
    if (repo != null) 'repo': repo,
  };

  /// GET /api/sessions 按目录回列表(仅 /b 有会话);GET /api/workspaces 回派生列表。
  /// SSE 401 立断、/messages 关故障注入(与 workspace_switch_test 同款)
  Future<FakeServer> stubServer({
    List<Map<String, dynamic>> workspaces = const [],
  }) async {
    final server = await startFakeServer();
    server.msgFailUntilEventsHits = -1;
    server.routes['GET /api/sessions'] = (req, _) async {
      final cwd = req.uri.queryParameters['cwd'] ?? '';
      await FakeServer.json(req, {
        'sessions': cwd == '/b' ? [rowB] : [],
      });
    };
    server.routes['GET /api/workspaces'] = (req, _) async =>
        FakeServer.json(req, {'workspaces': workspaces, 'home': '/home/u'});
    return server;
  }

  Future<ChatController> controller(FakeServer server) async {
    final c = ctrlFor(server);
    addTearDown(c.dispose);
    c.settings.cwd = '/a';
    // registry 未加载时 updateActive 空列表不动作,_persistProfile 会抛
    await ServerRegistry.instance.load();
    return c;
  }

  final occupied = [wsRow('/b', name: 'B', running: 2, repo: '/b')];

  test('persist:true 切到 running>0 目录:挂占用卡,默认不切换', () async {
    final server = await stubServer(workspaces: occupied);
    final c = await controller(server);

    await c.switchWorkspace('/b');

    expect(c.wsOccupied?.name, 'B');
    expect(c.wsOccupied?.running, 2);
    expect(c.wsOccupied?.repo, '/b'); // 非 null 才有「开隔离 worktree」动作
    expect(c.wsOccupied?.cwd, '/b');
    expect(c.settings.cwd, '/a'); // 未切
    expect(c.openCwd, isNull);
    expect(c.sessionId, isNull);
    expect(server.hitsOf('GET', '/api/sessions'), 0); // 没有走恢复会话链
  });

  test('占用卡「仍要打开」:照常切换并恢复该目录会话', () async {
    final server = await stubServer(workspaces: occupied);
    final c = await controller(server);

    await c.switchWorkspace('/b');
    await c.occupyProceed();

    expect(c.wsOccupied, isNull); // 裁决后清卡
    expect(c.settings.cwd, '/b');
    expect(c.openCwd, '/b');
    expect(c.sessionId, 'sB');
    expect(c.sessionName, 'B');
    // 占用只查一次:确认动作直接走切换体,不再二次弹卡
    expect(server.hitsOf('GET', '/api/workspaces'), 1);
  });

  test('占用卡「开隔离 worktree」:POST /api/worktrees 命中后切到返回的 wt.path', () async {
    final server = await stubServer(workspaces: occupied);
    server.routes['POST /api/worktrees'] = (req, body) async =>
        FakeServer.json(req, {
          'name': 'pibuddy-x',
          'path': '/b/.wt/pibuddy-x',
          'branch': 'pibuddy/x',
          'top': '/b',
          'rel': '.wt/pibuddy-x',
        });
    final c = await controller(server);

    await c.switchWorkspace('/b');
    await c.occupyToWorktree();

    expect(server.bodiesFor('/api/worktrees'), [
      containsPair('repo', '/b'),
    ]);
    expect(c.wsOccupied, isNull);
    expect(c.settings.cwd, '/b/.wt/pibuddy-x'); // 新 wt 无会话,不会二次弹
  });

  test('目标 cwd running==0:无弹层直接切', () async {
    final server = await stubServer(
      workspaces: [wsRow('/b', running: 0, repo: '/b')],
    );
    final c = await controller(server);

    await c.switchWorkspace('/b');

    expect(c.wsOccupied, isNull);
    expect(c.settings.cwd, '/b');
    expect(c.sessionId, 'sB'); // running==0 不拦,切换体照常恢复最近会话
  });

  test('persist:false(启动恢复/设置改目录)永不查占用', () async {
    final server = await stubServer(workspaces: occupied);
    final c = await controller(server);

    await c.switchWorkspace('/b', persist: false);

    expect(c.wsOccupied, isNull);
    expect(c.settings.cwd, '/b');
    expect(server.hitsOf('GET', '/api/workspaces'), 0); // 压根没发哨兵请求
  });

  test('目标 cwd 带尾随 / 仍命中占用弹层(归一比较)', () async {
    final server = await stubServer(workspaces: occupied);
    final c = await controller(server);

    await c.switchWorkspace('/b/');

    expect(c.wsOccupied, isNotNull);
    expect(c.wsOccupied?.cwd, '/b'); // 卡上带服务端归一形态
    expect(c.settings.cwd, '/a');
  });

  test('目标为 worktree 路径(派生列表 cwd=wt path)同样弹', () async {
    final server = await stubServer(
      workspaces: [
        wsRow('/b', running: 0, repo: '/b'),
        wsRow('/b/.wt/pibuddy-x', name: 'pibuddy-x', running: 1, repo: '/b'),
      ],
    );
    final c = await controller(server);

    await c.switchWorkspace('/b/.wt/pibuddy-x');

    expect(c.wsOccupied?.running, 1);
    expect(c.wsOccupied?.name, 'pibuddy-x');
    expect(c.settings.cwd, '/a');
  });

  // ---- UI 接线:wsOccupied 置位 → ChatScreen 控制器直弹占用卡 ----

  ServerProfile uiProf(FakeServer s) => ServerProfile(
    id: 'a',
    name: '甲',
    serverUrl: s.baseUrl,
    token: 't',
    cwd: '/a',
  );

  /// 预置启用服务器到 MemStore:ServerRegistry.load 从这里读(不 seed 会
  /// needsSetup 顶 SettingsScreen)
  Future<void> seedUi(FakeServer s) async {
    final mem = Store.instance as MemStore;
    await mem.setString(K.servers, jsonEncode([uiProf(s).toJson()]));
    await mem.setString(K.activeServerId, 'a');
  }

  /// 真服务端在途请求靠 runAsync 窗口推进,泵若干轮收敛后 settle
  Future<void> settleUi(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  ChatController chatOf(WidgetTester tester) =>
      (tester.state(find.byType(ChatScreen)) as dynamic).c as ChatController;

  /// UI 版 stub:真 socket 推进(带 tester),路由与纯用例 stubServer 同款。
  /// 会话行不复用 rowB 的 running:true——切换完成后输入栏常驻 busy 动画,
  /// pumpAndSettle 永不收敛;哨兵占用看的是 /api/workspaces 的 running,与此无关
  Future<FakeServer> stubUiServer(
    WidgetTester tester, {
    List<Map<String, dynamic>> workspaces = const [],
  }) async {
    final server = await startFakeServer(tester);
    final rowU = {...rowB, 'running': false};
    server.msgFailUntilEventsHits = -1;
    server.routes['GET /api/sessions'] = (req, _) async {
      final cwd = req.uri.queryParameters['cwd'] ?? '';
      await FakeServer.json(req, {'sessions': cwd == '/b' ? [rowU] : []});
    };
    server.routes['GET /api/workspaces'] = (req, _) async =>
        FakeServer.json(req, {'workspaces': workspaces, 'home': '/home/u'});
    return server;
  }

  testWidgets('占用卡 UI:哨兵置位即弹层(名字+N+三动作);层开着不重弹,遮罩关掉=取消', (tester) async {
    final server = await stubUiServer(tester, workspaces: occupied);
    await seedUi(server);
    await tester.pumpWidget(const MaterialApp(home: ChatScreen()));
    await settleUi(tester);
    final c = chatOf(tester);
    expect(c.wsOccupied, isNull);

    unawaited(c.switchWorkspace('/b')); // 真 socket 链在 runAsync 窗口推进
    await settleUi(tester);

    expect(c.wsOccupied?.name, 'B'); // 卡已置位
    expect(c.wsOccupied?.running, 2);
    expect(find.text('B 里已有 2 个会话在干活'), findsOneWidget);
    expect(find.text('开隔离 worktree 并切过去'), findsOneWidget); // repo 非 null
    expect(find.text('仍要打开'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);

    // 层开着期间哨兵再命中也不重弹(_occupiedShown 门闩只挡重弹)
    unawaited(c.switchWorkspace('/b'));
    await settleUi(tester);
    expect(find.text('仍要打开'), findsOneWidget); // 仍只有一层

    // 遮罩关掉视同取消:卡清掉、_occupiedShown 复位
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.text('仍要打开'), findsNothing);
    expect(c.wsOccupied, isNull);
    await settleUi(tester);
    expect(find.text('仍要打开'), findsNothing);

    // 复位后下次切同一行:重新弹层
    unawaited(c.switchWorkspace('/b'));
    await settleUi(tester);
    expect(c.wsOccupied?.name, 'B');
    expect(find.text('仍要打开'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await settleUi(tester);
    expect(c.wsOccupied, isNull);
  });

  testWidgets('占用卡 UI:「仍要打开」→ 层关并切换完成', (tester) async {
    final server = await stubUiServer(tester, workspaces: occupied);
    await seedUi(server);
    await tester.pumpWidget(const MaterialApp(home: ChatScreen()));
    await settleUi(tester);
    final c = chatOf(tester);

    unawaited(c.switchWorkspace('/b'));
    await settleUi(tester);
    await tester.tap(find.text('仍要打开'));
    await settleUi(tester); // occupyProceed 全链(真 socket)

    expect(find.text('仍要打开'), findsNothing); // 层已关
    expect(c.settings.cwd, '/b');
    expect(c.sessionId, 'sB');
  });

  testWidgets('占用卡 UI:「取消」→ 不切,清卡', (tester) async {
    final server = await stubUiServer(tester, workspaces: occupied);
    await seedUi(server);
    await tester.pumpWidget(const MaterialApp(home: ChatScreen()));
    await settleUi(tester);
    final c = chatOf(tester);

    unawaited(c.switchWorkspace('/b'));
    await settleUi(tester);
    await tester.tap(find.text('取消'));
    await settleUi(tester);

    expect(c.wsOccupied, isNull); // 清卡
    expect(c.settings.cwd, '/a'); // 原地不动
    expect(c.sessionId, isNull);
  });

  testWidgets('占用卡 UI:「开隔离 worktree 并切过去」→ POST /api/worktrees 命中并切到 wt.path', (
    tester,
  ) async {
    final server = await stubUiServer(tester, workspaces: occupied);
    server.routes['POST /api/worktrees'] = (req, body) async =>
        FakeServer.json(req, {
          'name': 'pibuddy-x',
          'path': '/b/.wt/pibuddy-x',
          'branch': 'pibuddy/x',
          'top': '/b',
          'rel': '.wt/pibuddy-x',
        });
    await seedUi(server);
    await tester.pumpWidget(const MaterialApp(home: ChatScreen()));
    await settleUi(tester);
    final c = chatOf(tester);

    unawaited(c.switchWorkspace('/b'));
    await settleUi(tester);
    await tester.tap(find.text('开隔离 worktree 并切过去'));
    await settleUi(tester); // create + 切换全链(真 socket)

    expect(server.bodiesFor('/api/worktrees'), [
      containsPair('repo', '/b'),
    ]);
    expect(c.settings.cwd, '/b/.wt/pibuddy-x'); // 新 wt 无会话,不会二次弹
    expect(c.wsOccupied, isNull);
  });
}
