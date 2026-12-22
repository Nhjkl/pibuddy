import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/server_registry.dart';

import 'support/fake_server.dart';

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

  test('占用卡「开隔离 worktree」:create 命中后切到返回的 wt.path', () async {
    final server = await stubServer(workspaces: occupied);
    server.routes['POST /api/worktrees/create'] = (req, body) async =>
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

    expect(server.bodiesFor('/api/worktrees/create'), [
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
}
