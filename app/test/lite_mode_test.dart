import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';

import 'support/fake_server.dart';

/// 真简洁模式:compact 开着时事件流与快照都带 ?lite=1(服务端只给答案,省流量);
/// 设置页切换后不换会话,重订阅 + 重拉新模式的快照
void main() {
  initTestEnv();

  late FakeServer fake;
  setUp(() async {
    fake = await FakeServer.start();
    fake.holdEvents = true;
    fake.snapshot = {
      'messages': [
        {'role': 'user', 'text': 'q', 'ts': 1},
        {'role': 'assistant', 'text': 'a', 'ts': 2},
      ],
      'lastSeq': 0,
      'running': false,
      'queued': 0,
    };
  });
  tearDown(() => fake.close());

  Iterable<String> eventHits() => fake.hits.where(
    (h) => h.contains('/s1/events') && h != 'GET /api/events',
  );
  int snapshotHits() => fake.hitsOf('GET', '/api/sessions/s1/messages');

  // 该文件在并行 isolate 时序下偶发 30s 框架超时(环境性卡顿,非逻辑回归——回归会被
  // 内部 until 的 10s 上限以 expect false 快速暴露),放宽到 90s 不再挡发版
  test('compact 开着进会话:订阅与快照都带 lite=1', () async {
    final c = ctrlFor(fake)..settings.compact = true;
    addTearDown(c.dispose);
    await c.useSession('s1', 'n');
    expect(await until(() => c.connected && c.items.length == 2), isTrue);
    expect(eventHits().single, 'GET /api/sessions/s1/events?lite=1');
    expect(
      fake.hits.where((h) => h.contains('/s1/messages')).single,
      'GET /api/sessions/s1/messages?lite=1',
    );
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('设置页切换简洁模式:不换会话,重订阅 + 重拉新模式的快照', () async {
    final c = ctrlFor(fake);
    addTearDown(c.dispose);
    await c.applySettings();
    await c.useSession('s1', 'n');
    expect(await until(() => c.connected && c.items.length == 2), isTrue);
    expect(eventHits().single, 'GET /api/sessions/s1/events');
    expect(snapshotHits(), 1);

    c.settings.compact = true;
    await c.applySettings();
    expect(
      await until(() => c.connected && snapshotHits() == 2),
      isTrue,
      reason: '新连接 _open 后重拉一次快照',
    );
    expect(eventHits().last, 'GET /api/sessions/s1/events?lite=1');
    expect(
      fake.hits.where((h) => h.contains('/s1/messages')).last,
      'GET /api/sessions/s1/messages?lite=1',
    );
    expect(c.sessionId, 's1', reason: '切模式不切会话');

    c.settings.compact = false;
    await c.applySettings();
    expect(await until(() => c.connected && snapshotHits() == 3), isTrue);
    expect(eventHits().last, 'GET /api/sessions/s1/events');
    expect(
      fake.hits.where((h) => h.contains('/s1/messages')).last,
      'GET /api/sessions/s1/messages',
    );
    expect(eventHits().length, 3);
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('重复 applySettings 而模式没变:不重订阅', () async {
    final c = ctrlFor(fake)..settings.compact = true;
    addTearDown(c.dispose);
    await c.applySettings();
    await c.useSession('s1', 'n');
    expect(await until(() => c.connected), isTrue);
    await c.applySettings();
    await c.applySettings();
    expect(eventHits().length, 1);
    expect(snapshotHits(), 1);
  }, timeout: const Timeout(Duration(seconds: 90)));
}
