import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _json(HttpRequest req, Object body) async {
  req.response.headers.contentType = ContentType.json;
  req.response.write(jsonEncode(body));
  await req.response.close();
}

/// switchWorkspace 数据链路:恢复上次会话 / 记录失效兜底 / 持久化 / applySettings 只改 cwd
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  SharedPreferences.setMockInitialValues({});

  Future<HttpServer> stubServer(
    Map<String, List<Map<String, dynamic>>> sessionsByCwd,
  ) async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(server.close);
    server.listen((req) async {
      final path = req.uri.path;
      if (path == '/api/sessions' && req.method == 'GET') {
        final cwd = req.uri.queryParameters['cwd'] ?? '';
        await _json(req, {'sessions': sessionsByCwd[cwd] ?? []});
      } else if (path.endsWith('/messages')) {
        await _json(req, {
          'messages': [
            {'role': 'user', 'text': 'old', 'ts': 1},
          ],
        });
      } else if (path.endsWith('/events')) {
        req.response.statusCode = 401;
        await req.response.close(); // SSE 立即断,与 first_send_test 同款
      } else {
        await _json(req, <String, dynamic>{});
      }
    });
    return server;
  }

  Future<ChatController> controller(HttpServer server) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.settings.serverUrl = 'http://127.0.0.1:${server.port}';
    c.settings.token = 't';
    c.settings.cwd = '/a';
    c.api = Api(c.settings);
    return c;
  }

  final rowB = {
    'id': 'sB',
    'name': 'B',
    'path': '/p/sB.jsonl',
    'cwd': '/b',
    'modified': '2026-12-04T10:00:00',
    'messageCount': 1,
    'running': true,
  };

  test('switchWorkspace 恢复该目录上次会话(含运行态)并持久化 recent/lastSession', () async {
    final server = await stubServer({'/b': [rowB]});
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
    final p = await SharedPreferences.getInstance();
    final (servers, active) = await ServerProfile.load(p);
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
      'modified': '2026-12-04T11:00:00',
      'messageCount': 3,
      'running': false,
    };
    final server = await stubServer({
      '/c': [rowC, {...rowB, 'cwd': '/c'}], // rowC 更新,排前;旧会话居后
    });
    final c = await controller(server);

    c.lastSession['/c'] = '/p/gone.jsonl'; // 指向已删文件
    await c.switchWorkspace('/c');

    expect(c.sessionId, 'sC'); // 最近一次接管
    expect(c.lastSession['/c'], '/p/sC.jsonl');
  });

  test('目标已是当前会话所属目录:不重置会话,不重复记录', () async {
    final server = await stubServer({'/a': [rowB]});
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
    final server = await stubServer({'/a': [rowB]}); // /b 无会话:落地新会话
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
}
