import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/settings.dart';

import 'support/fake_server.dart';

/// 相对时间的 ISO 串:秒级回退,避免用例里写死日期导致“最近活跃”判定随跑测试时刻漂移
String _isoAgo(int seconds) =>
    DateTime.now().subtract(Duration(seconds: seconds)).toIso8601String();

/// switchWorkspace 数据链路:恢复上次会话 / 记录失效兜底 / 持久化 / applySettings 只改 cwd
void main() {
  initTestEnv();

  /// GET /api/sessions?cwd= 按目录回列表;历史快照固定一条 old。
  /// SSE 401 立断、其余路径回 {} 走 fixture 默认(与 first_send_test 同款)
  Future<FakeServer> stubServer(
    Map<String, List<Map<String, dynamic>>> sessionsByCwd,
  ) async {
    final server = await FakeServer.start();
    addTearDown(server.close);
    // 关掉 fixture 的 /messages 故障注入:默认 0 = 首个 /events 命中前回 500,
    // 而 useSession 的 /events 与 /messages 并发在途,谁先到是竞态(旧桩无此依赖)
    server.msgFailUntilEventsHits = -1;
    server.routes['GET /api/sessions'] = (req, _) async {
      final cwd = req.uri.queryParameters['cwd'] ?? '';
      await FakeServer.json(req, {'sessions': sessionsByCwd[cwd] ?? []});
    };
    server.snapshot = {
      'messages': [
        {'role': 'user', 'text': 'old', 'ts': 1},
      ],
    };
    return server;
  }

  Future<ChatController> controller(FakeServer server) async {
    final c = ctrlFor(server);
    addTearDown(c.dispose);
    c.settings.cwd = '/a';
    return c;
  }

  final rowB = {
    'id': 'sB',
    'name': 'B',
    'path': '/p/sB.jsonl',
    'cwd': '/b',
    'modified': _isoAgo(7200), // 2 小时前:不算最近活跃,靠 running 标记命中
    'messageCount': 1,
    'running': true,
  };

  test('switchWorkspace 恢复该目录上次会话(含运行态)并持久化 recent/lastSession', () async {
    final server = await stubServer({
      '/b': [rowB],
    });
    final c = await controller(server);

    c.lastSession['/b'] = '/p/sB.jsonl'; // 模拟上次打开过
    await c.switchWorkspace('/b');

    expect(c.settings.cwd, '/b');
    expect(c.openCwd, '/b');
    expect(c.sessionId, 'sB');
    expect(c.sessionName, 'B');
    expect(c.items, hasLength(1));
    expect((c.items.first as UserMsg).text, 'old'); // 历史已装载
    expect(c.recentCwds, ['/b']);

    // 持久化链(读-改-写 ServerProfile)落地
    await Future<void>.delayed(const Duration(milliseconds: 120));
    final (servers, active) = await ServerProfile.load();
    final prof = servers.firstWhere((s) => s.id == active);
    expect(prof.cwd, '/b');
    expect(prof.recentCwds, ['/b']);
    expect(prof.lastSession['/b'], '/p/sB.jsonl');
  });

  test('上次会话已被删且目录无其它会话:清记录并退回新会话', () async {
    final server = await stubServer({});
    final c = await controller(server);

    c.lastSession['/c'] = '/p/gone.jsonl';
    await c.switchWorkspace('/c');

    expect(c.settings.cwd, '/c');
    expect(c.sessionId, isNull); // 空态新会话
    expect(c.lastSession.containsKey('/c'), isFalse); // 记录被清
    expect(c.recentCwds.first, '/c');
  });

  test('首次进入无记录:默认进该目录最近一次会话,并记入 lastSession', () async {
    // 模拟在 CLI 里用过该目录,本客户端从未打开过:不落空新会话
    final server = await stubServer({
      '/b': [rowB],
    });
    final c = await controller(server);

    await c.switchWorkspace('/b');

    expect(c.sessionId, 'sB'); // 列表按修改时间倒序,首条=最近一次
    expect(c.openCwd, '/b');
    expect(c.lastSession['/b'], '/p/sB.jsonl'); // 落地后记录,下次直接恢复
  });

  test('记录已删但目录还有会话:改进最近一次,旧记录换新', () async {
    final rowC = {
      'id': 'sC',
      'name': 'C',
      'path': '/p/sC.jsonl',
      'cwd': '/c',
      'modified': _isoAgo(3600),
      'messageCount': 3,
      'running': false,
    };
    final server = await stubServer({
      '/c': [
        rowC,
        // 无活跃会话场景:两条都不在跑、都超过一分钟没动静
        {...rowB, 'cwd': '/c', 'running': false},
      ],
    });
    final c = await controller(server);

    c.lastSession['/c'] = '/p/gone.jsonl'; // 指向已删文件
    await c.switchWorkspace('/c');

    expect(c.sessionId, 'sC'); // 最近一次接管
    expect(c.lastSession['/c'], '/p/sC.jsonl');
  });

  test('最近一分钟内有动静的会话优先于上次打开的旧记录', () async {
    final rowOld = {
      'id': 'sOld',
      'name': 'O',
      'path': '/p/sOld.jsonl',
      'cwd': '/b',
      'modified': _isoAgo(7200),
      'messageCount': 1,
      'running': false,
    };
    final rowHot = {
      'id': 'sHot',
      'name': 'H',
      'path': '/p/sHot.jsonl',
      'cwd': '/b',
      'modified': _isoAgo(30), // 半分钟前刚活跃(如 CLI/别的设备聊过)
      'messageCount': 2,
      'running': false,
    };
    final server = await stubServer({
      '/b': [rowHot, rowOld], // 服务端按修改时间倒序
    });
    final c = await controller(server);

    c.lastSession['/b'] = '/p/sOld.jsonl'; // 上次打开的是旧会话
    await c.switchWorkspace('/b');

    expect(c.sessionId, 'sHot'); // 刚活跃过的接管
    expect(c.lastSession['/b'], '/p/sHot.jsonl');
  });

  test('运行中的会话优先于上次打开的旧记录', () async {
    final rowIdle = {
      'id': 'sIdle',
      'name': 'I',
      'path': '/p/sIdle.jsonl',
      'cwd': '/b',
      'modified': _isoAgo(3600),
      'messageCount': 1,
      'running': false,
    };
    final server = await stubServer({
      '/b': [rowIdle, rowB], // rowB 在跑但文件修改时间更旧
    });
    final c = await controller(server);

    c.lastSession['/b'] = '/p/sIdle.jsonl';
    await c.switchWorkspace('/b');

    expect(c.sessionId, 'sB'); // 在跑的直接跟过去
    expect(c.busy, isTrue);
  });

  test('目录里没有最近活跃会话:仍恢复上次打开的会话', () async {
    final rowA1 = {
      'id': 's1',
      'name': 'A1',
      'path': '/p/s1.jsonl',
      'cwd': '/b',
      'modified': _isoAgo(7200),
      'messageCount': 1,
      'running': false,
    };
    final rowA2 = {
      'id': 's2',
      'name': 'A2',
      'path': '/p/s2.jsonl',
      'cwd': '/b',
      'modified': _isoAgo(3600),
      'messageCount': 2,
      'running': false,
    };
    final server = await stubServer({
      '/b': [rowA2, rowA1],
    });
    final c = await controller(server);

    c.lastSession['/b'] = '/p/s1.jsonl'; // 上次打开的是旧会话 s1
    await c.switchWorkspace('/b');

    expect(c.sessionId, 's1'); // 都不活跃 → 维持原语义,回上次打开的
  });

  test('目标已是当前会话所属目录:不重置会话,不重复记录', () async {
    final server = await stubServer({
      '/a': [rowB],
    });
    final c = await controller(server);
    await c.useSession('sB', 'B', cwd: '/a');
    expect(c.openCwd, '/a');
    await c.switchWorkspace('/a');
    expect(c.sessionId, 'sB'); // 会话没被动
    expect(c.items, hasLength(1));
    expect(c.openCwd, '/a');
    expect(c.recentCwds, isEmpty); // no-op 不记录
  });

  test('applySettings 只改 cwd:切到新目录现场,而非停留旧目录会话', () async {
    final server = await stubServer({
      '/a': [rowB],
    }); // /b 无会话:落地新会话
    final c = await controller(server);

    await c.applySettings(); // 基线:记录 ident 与 appliedCwd=/a
    await c.useSession('sB', 'B', cwd: '/a');
    expect(c.openCwd, '/a');

    c.settings.cwd = '/b'; // 模拟设置页改目录保存
    await c.applySettings();
    expect(c.settings.cwd, '/b');
    expect(c.openCwd, isNot('/a')); // 不再停留在旧目录的会话里
    expect(c.sessionId, isNull); // /b 目录空 → 新会话
    expect(c.recentCwds, contains('/b'));
  });

  test('启动进当前工作区:applySettings(restoreLast) 默认恢复最近活跃会话', () async {
    final server = await stubServer({
      '/a': [rowB],
    });
    final c = await controller(server);

    c.lastSession['/a'] = '/p/sB.jsonl'; // 上次打开过该会话
    await c.applySettings(restoreLast: true);

    expect(c.sessionId, 'sB');
    expect(c.openCwd, '/a');
    expect(c.busy, isTrue); // running 态对齐
    expect(c.items, hasLength(1)); // 历史已装载
  });

  test('启动目录无会话:restoreLast 落回新会话空态', () async {
    final server = await stubServer({});
    final c = await controller(server);

    await c.applySettings(restoreLast: true);
    expect(c.sessionId, isNull); // 与旧行为一致:发首条消息时懒创建
  });

  test('设置页保存(不带 restoreLast):不触发恢复', () async {
    final server = await stubServer({
      '/a': [rowB],
    });
    final c = await controller(server);

    await c.applySettings(); // 默认 restoreLast=false
    expect(c.sessionId, isNull);
  });

  test('从历史进入其它目录的会话:当前工作区跟着切过去并持久化;临时会话不改', () async {
    final server = await stubServer({
      '/b': [rowB],
    });
    final c = await controller(server);
    expect(c.settings.cwd, '/a');

    await c.useSession(
      'sB',
      'B',
      running: true,
      cwd: '/b',
      path: '/p/sB.jsonl',
    );

    expect(c.openCwd, '/b');
    expect(c.settings.cwd, '/b'); // 之后新建的会话也落在 /b
    expect(c.recentCwds.first, '/b');
    expect(c.lastSession['/b'], '/p/sB.jsonl');

    await Future<void>.delayed(const Duration(milliseconds: 120));
    final (servers, active) = await ServerProfile.load();
    expect(servers.firstWhere((s) => s.id == active).cwd, '/b');

    // 临时会话不算工作区:不改 settings.cwd
    await c.useSession('t1', 'T', temp: true, cwd: ChatController.tempCwd);
    expect(c.settings.cwd, '/b');
    expect(c.temp, isTrue);
  });

  test('recentCwds 清洗:剔除临时目录残留', () {
    expect(
      ChatController.sanitizeRecentCwds(['/a', ChatController.tempCwd, '/b']),
      ['/a', '/b'],
    );
  });

  test('switchWorkspace 到临时目录:不记入 recentCwds', () async {
    final server = await stubServer({}); // 临时目录无会话:落地新会话
    final c = await controller(server);

    await c.switchWorkspace(ChatController.tempCwd);

    expect(c.recentCwds, isNot(contains(ChatController.tempCwd)));
    expect(c.recentCwds, isEmpty);
  });

  test('resumeSession:cwd 缺行时由 fromMap 兑回 fallback,path 随行透传', () async {
    final server = await stubServer({});
    server.routes['POST /api/sessions'] = (req, _) async {
      await FakeServer.json(req, {'id': 'opened-1', 'running': false});
    };
    final c = await controller(server);

    // 服务端行缺 cwd:fromMap 解析时兑回 cwdFallback(= settings.cwd)
    await c.resumeSession(
      SessionInfo.fromMap({
        'id': 'sB',
        'name': 'B',
        'path': '/p/sB.jsonl',
        'modified': _isoAgo(60),
        'messageCount': 1,
      }, cwdFallback: '/a'),
    );
    expect(server.bodiesFor('/api/sessions').last, {
      'cwd': '/a', // POST body 的 cwd = fallback
      'path': '/p/sB.jsonl',
    });
    expect(c.sessionId, 'opened-1');
    expect(c.sessionName, 'B');

    await c.resumeSession(
      SessionInfo('sB2', 'B2', '/p/sB2.jsonl', _isoAgo(60), 1, cwd: '/b'),
    );
    expect(server.bodiesFor('/api/sessions').last, {
      'cwd': '/b',
      'path': '/p/sB2.jsonl',
    });
    expect(c.sessionId, 'opened-1');
    expect(c.sessionName, 'B2');
  });
}
