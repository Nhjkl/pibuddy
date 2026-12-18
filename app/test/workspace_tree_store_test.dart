import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/workspace_tree_store.dart';

import 'support/fake_server.dart';

Map<String, dynamic> _w(String cwd, {int sessionCount = 0}) => {
  'cwd': cwd,
  'name': cwd.split('/').last,
  'parent': '/',
  'sessionCount': sessionCount,
  'running': 0,
  'modified': 0,
};

Map<String, dynamic> _wsPayload({
  required List<Map<String, dynamic>> items,
  List<String> pins = const [],
  String home = '/home/u',
}) => {'home': home, 'workspaces': items, 'pins': pins};

/// WorkspaceTreeStore 的数据面单测:不走 UI,直接驱动 store 的加载/代际/缓存
void main() {
  test('冷加载落缓存;重开(热启动)直接渲染缓存再静默刷新', () async {
    initTestEnv();
    final s = await FakeServer.start();
    addTearDown(s.close);
    final c = ctrlFor(s);
    c.settings.cwd = '/w1';
    var payload = _wsPayload(items: [_w('/w1', sessionCount: 1)], pins: ['w1']);
    s.routes['GET /api/workspaces'] = (req, body) async =>
        FakeServer.json(req, payload);

    final store = WorkspaceTreeStore(c)..bootstrap();
    expect(store.loading, isTrue);
    expect(await until(() => !store.loading), isTrue);
    expect(store.items.single.cwd, '/w1');
    expect(store.pins, ['w1']);
    expect(store.home, '/home/u');
    expect(c.serverHome, '/home/u'); // 服务端 home 写回控制器
    expect(store.expanded, contains('/w1'));
    expect(
      await until(() => store.sessions['/w1'] != null),
      isTrue,
    ); // 当前目录子列表已拉
    expect(store.ordered.single.cwd, '/w1');

    // 模拟再次打开:重建 store;服务端列表多了一个工作区
    payload = _wsPayload(items: [_w('/w1'), _w('/w2')], pins: ['w1']);
    final reopened = WorkspaceTreeStore(c)..bootstrap();
    expect(reopened.loading, isFalse); // 缓存直接可用,不回骨架屏
    expect(reopened.ordered.single.cwd, '/w1'); // 先摆缓存
    expect(await until(() => reopened.items.length == 2), isTrue);
    expect(reopened.error, isNull);
    // 共享同一份缓存:已关掉的弹层(store)看到的数据同步更新
    expect(store.items.length, 2);
  });

  test('过期响应晚到不覆盖:后发的先回,先发的被代际门丢弃', () async {
    initTestEnv();
    final s = await FakeServer.start();
    addTearDown(s.close);
    final c = ctrlFor(s);
    c.settings.cwd = '/w1';
    final rel1 = Completer<void>();
    final rel2 = Completer<void>();
    var reqCount = 0;
    s.routes['GET /api/workspaces'] = (req, body) async {
      reqCount++;
      if (reqCount == 1) {
        await rel1.future;
        await FakeServer.json(req, _wsPayload(items: [_w('/w-old')]));
      } else {
        await rel2.future;
        await FakeServer.json(req, _wsPayload(items: [_w('/w-new')]));
      }
    };
    final store = WorkspaceTreeStore(c);
    final f1 = store.reload();
    await until(() => reqCount == 1);
    final f2 = store.reload();
    await until(() => reqCount == 2);
    rel2.complete(); // 后发的先回
    expect(
      await until(() => store.items.any((w) => w.cwd == '/w-new')),
      isTrue,
    );
    rel1.complete(); // 先发的晚到
    await f1;
    await f2;
    // 未被旧结果覆盖(列表 = 新工作区 + 当前目录占位节点)
    expect(store.items.where((w) => w.cwd != '/w1').single.cwd, '/w-new');
    expect(store.items.any((w) => w.cwd == '/w-old'), isFalse);
    expect(store.loading, isFalse);
    expect(store.error, isNull);
  });

  test('换 serverUrl:旧缓存作废,退回骨架屏冷加载', () async {
    initTestEnv();
    final s1 = await FakeServer.start();
    addTearDown(s1.close);
    final c = ctrlFor(s1);
    c.settings.cwd = '/w1';
    s1.routes['GET /api/workspaces'] = (req, body) async =>
        FakeServer.json(req, _wsPayload(items: [_w('/w1')]));
    final store = WorkspaceTreeStore(c)..bootstrap();
    expect(await until(() => !store.loading && store.items.isNotEmpty), isTrue);

    final s2 = await FakeServer.start();
    addTearDown(s2.close);
    s2.routes['GET /api/workspaces'] = (req, body) async =>
        FakeServer.json(req, _wsPayload(items: [_w('/w9')]));
    c.settings.serverUrl = s2.baseUrl;
    c.api = Api(c.settings.serverUrl, c.settings.token);
    final reopened = WorkspaceTreeStore(c)..bootstrap();
    expect(reopened.loading, isTrue); // 缓存已作废 → 冷加载
    expect(reopened.ordered, isEmpty); // 没拿旧缓存摆列表
    expect(await until(() => !reopened.loading), isTrue);
    expect(reopened.items.any((w) => w.cwd == '/w9'), isTrue);
    expect(reopened.error, isNull);
  });

  test('弹层关闭后在途 loadSessions 仍落缓存', () async {
    initTestEnv();
    final s = await FakeServer.start();
    addTearDown(s.close);
    final c = ctrlFor(s);
    c.settings.cwd = '/w1';
    s.routes['GET /api/workspaces'] = (req, body) async =>
        FakeServer.json(req, _wsPayload(items: [_w('/w1')]));
    final pend = <String, List<Completer<void>>>{};
    s.routes['GET /api/sessions'] = (req, body) async {
      final cwd = req.uri.queryParameters['cwd'] ?? '';
      final g = Completer<void>();
      (pend[cwd] ??= []).add(g);
      await g.future;
      await FakeServer.json(req, {
        'sessions': cwd == '/w1'
            ? [
                {'id': 'x1', 'name': 'X', 'modified': '0'},
              ]
            : <Map<String, dynamic>>[],
      });
    };
    final store = WorkspaceTreeStore(c)..bootstrap(); // 打开后立刻「关掉」
    await until(() => pend['/w1']?.isNotEmpty ?? false); // 子列表请求挂起中
    // 弹层已关,store 无人订阅:在途请求照常完成并落缓存
    pend['/w1']!.single.complete();
    expect(await until(() => store.sessions['/w1']?.length == 1), isTrue);
    expect(store.sessions['/w1']!.single.id, 'x1');
    // 放行其余挂起请求(tempCwd / /tmp),避免拆服务端时强断套接字
    for (final l in pend.values) {
      for (final g in l) {
        if (!g.isCompleted) g.complete();
      }
    }
    expect(
      await until(() => store.sessions.containsKey(ChatController.tempCwd)),
      isTrue,
    );
  });
}
