import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/server_registry.dart';
import 'package:pibuddy_app/settings.dart';
import 'package:pibuddy_app/store.dart';

import 'support/fake_server.dart';

import 'support/prefs.dart';

/// ServerRegistry 单一真源:幂等 load / upsert 按 id 替换 / remove 切启用项 /
/// updateActive 只改传入字段 / ServerProfile 相等性按 id
void main() {
  tearDown(resetTestEnv);
  setUp(() {
    MemStore.install();
  });

  ServerProfile srv(String id, {String name = '', String cwd = '/w'}) =>
      ServerProfile(
        id: id,
        name: name,
        serverUrl: 'http://127.0.0.1:1',
        token: 't',
        cwd: cwd,
      );

  /// 预置服务器到 MemStore(registry.load 从这里读)
  Future<void> seed(List<ServerProfile> list, String activeId) async {
    final mem = Store.instance as MemStore;
    await mem.setString(
      K.servers,
      jsonEncode(list.map((s) => s.toJson()).toList()),
    );
    await mem.setString(K.activeServerId, activeId);
  }

  List<String> storedIds() =>
      (jsonDecode((Store.instance as MemStore)[K.servers]!) as List)
          .map((j) => (j as Map)['id'] as String)
          .toList();

  test('load 幂等:已加载后再 load 不重读 Store,列表保持同一实例', () async {
    await seed([srv('a')], 'a');
    final reg = ServerRegistry.instance;
    await reg.load();
    final first = reg.profiles.single;
    // 改掉落盘内容:若第二次 load 重读,会拿到 id 'b' 的新对象
    await seed([srv('b')], 'b');
    await reg.load();
    expect(identical(reg.profiles.single, first), isTrue);
    expect(reg.activeId, 'a');
    expect(reg['b'], isNull);
  });

  test('upsert:新 id 追加、同 id 原位替换,均落盘并通知', () async {
    await seed([srv('a', name: 'A')], 'a');
    final reg = ServerRegistry.instance;
    await reg.load();
    var notified = 0;
    reg.addListener(() => notified++);

    await reg.upsert(srv('b', name: 'B'));
    expect(reg.profiles.map((s) => s.id), ['a', 'b']);
    expect(storedIds(), ['a', 'b']);

    await reg.upsert(srv('b', name: 'B2', cwd: '/w2'));
    expect(reg.profiles, hasLength(2)); // 替换不追加
    expect(reg['b']?.name, 'B2');
    expect(reg['b']?.cwd, '/w2');
    expect(storedIds(), ['a', 'b']);
    expect(notified, 2);
  });

  test('remove:删启用项切到列表首台并落盘,删空/未知 id 返回 null', () async {
    await seed([srv('a'), srv('b')], 'a');
    final reg = ServerRegistry.instance;
    await reg.load();

    expect(await reg.remove('zzz'), isNull); // 未知 id 不动作
    expect(reg.profiles, hasLength(2));

    final newActive = await reg.remove('a');
    expect(newActive?.id, 'b');
    expect(reg.activeId, 'b');
    expect((Store.instance as MemStore)[K.activeServerId], 'b');
    expect(storedIds(), ['b']);

    expect(await reg.remove('b'), isNull); // 删空
    expect(reg.profiles, isEmpty);
    expect(reg.activeId, '');
  });

  test('updateActive:只改 f 里 copyWith 带上的字段,其余与落盘保持', () async {
    await seed([
      ServerProfile(
        id: 'a',
        name: 'A',
        serverUrl: 'http://x',
        token: 't1',
        cwd: '/x',
      ),
    ], 'a');
    final reg = ServerRegistry.instance;
    await reg.load();

    await reg.updateActive(
      (p) => p.copyWith(
        cwd: '/y',
        recentCwds: ['/y'],
        lastSession: {'/y': '/p/s.jsonl'},
      ),
    );
    final p = reg.active;
    expect(p.cwd, '/y');
    expect(p.recentCwds, ['/y']);
    expect(p.lastSession['/y'], '/p/s.jsonl');
    expect(p.name, 'A'); // 未传入字段不变
    expect(p.token, 't1');
    expect(p.serverUrl, 'http://x');

    final raw =
        jsonDecode((Store.instance as MemStore)[K.servers]!).single as Map;
    expect(raw['cwd'], '/y'); // 落盘同步
    expect(raw['token'], 't1');
  });

  test('ServerProfile copyWith 与 ==/hashCode 按 id', () {
    final a = srv('a', name: 'A', cwd: '/w');
    final a2 = a.copyWith(name: 'A2', token: 't2');
    expect(identical(a2, a), isFalse); // copyWith 出新对象
    expect(a2.name, 'A2');
    expect(a2.token, 't2');
    expect(a2.serverUrl, a.serverUrl); // 未传入字段保持
    expect(a2.cwd, '/w');

    expect(a2, a); // 同 id 即相等(字段不同也算同一台)
    expect(a.hashCode, a2.hashCode);
    expect(a, isNot(a.copyWith(id: 'b')));

    // 列表 remove/contains 按 id 生效
    final list = [a, a2];
    expect(list.contains(srv('a')), isTrue);
    list.remove(srv('a'));
    expect(list, [a2]);

    // 全字段拷贝
    final full = a.copyWith(
      id: 'c',
      serverUrl: 'http://y',
      recentCwds: ['/c'],
      lastSession: {'k': 'v'},
    );
    expect(full.id, 'c');
    expect(full.serverUrl, 'http://y');
    expect(full.cwd, '/w');
    expect(full.recentCwds, ['/c']);
    expect(full.lastSession, {'k': 'v'});
  });
}
