import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';

import 'support/fake_server.dart';

/// 回归(docs/plan-reconnect-fix.md 2.6):全局事件流没有 seq/回放,重连只收到裸 hello,
/// 断线期间错过的 ui_request/ui_resolve 让后台决策卡徽标不丢即多。
/// 现在 hello 带服务端快照 asks,客户端按快照 reconcile;reconnectNow 也覆盖全局流
void main() {
  initTestEnv();

  late FakeServer fake;
  setUp(() async {
    fake = await FakeServer.start();
    fake.holdEvents = true; // 全局流与会话流都保持打开
  });
  tearDown(() => fake.close());

  ChatController mk() => ctrlFor(fake);

  const s7 = {
    'id': 's7',
    'reqId': 'r1',
    'title': '选方案',
    'cwd': '/w',
    'path': '/w/s7.jsonl',
  };
  const s8 = {
    'id': 's8',
    'reqId': 'r8',
    'title': '继续吗',
    'cwd': '/w',
    'path': '/w/s8.jsonl',
  };

  test('T8 首连 hello.asks 补徽标;断线期间的事件靠重连快照对齐(补新卡/摘旧卡)', () async {
    fake.globalHello = {
      't': 'hello',
      'asks': [s7],
    };
    final c = mk();
    addTearDown(c.dispose);
    await c.applySettings(); // 启动路径:建 Api + 订阅全局流
    expect(
      await until(() => c.bgAsks['s7'] == '选方案'),
      isTrue,
      reason: '首连快照补徽标',
    );
    expect(c.bgAskMeta['s7'], {
      'reqId': 'r1',
      'cwd': '/w',
      'path': '/w/s7.jsonl',
    });
    expect(c.gConnected, isTrue);

    fake.push({'t': 'ui_request', ...s8}); // 在线时的实时事件照旧
    expect(await until(() => c.bgAsks['s8'] == '继续吗'), isTrue);

    // 断线:期间 s8 的卡在另一端被答掉(服务端快照里只剩 s7)。
    // reconnectNow 对全局流也要立即生效,不等 10s 固定退避
    fake.globalHello = {
      't': 'hello',
      'asks': [s7],
    };
    await fake.dropGlobal();
    expect(await until(() => !c.gConnected), isTrue, reason: '流断了要立刻反映为离线');
    c.reconnectNow();
    expect(
      await until(
        () =>
            c.gConnected &&
            c.bgAsks.containsKey('s7') &&
            !c.bgAsks.containsKey('s8'),
      ),
      isTrue,
      reason: '重连 hello 快照对齐:留 s7、摘 s8',
    );
    expect(c.bgAsks.keys, ['s7']);
    expect(c.bgAskMeta.keys, ['s7']);
    expect(fake.hitsOf('GET', '/api/events'), 2);
  });

  test('当前会话自己的卡不计入徽标(走会话流);旧服务端 hello 不带 asks → 不动徽标', () async {
    fake.globalHello = {
      't': 'hello',
      'asks': [s7, s8],
    };
    final c = mk();
    addTearDown(c.dispose);
    await c.useSession('s7', '当前'); // 先进 s7,再订阅全局流
    await c.applySettings();
    expect(await until(() => c.gConnected), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(c.bgAsks.keys, ['s8'], reason: 's7 是当前会话,它的卡不该进后台徽标');
    expect(c.bgAskMeta.keys, ['s8']);

    final c2 = mk();
    addTearDown(c2.dispose);
    fake.globalHello = {'t': 'hello'}; // 旧服务端
    await c2.applySettings();
    expect(await until(() => c2.gConnected), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(c2.bgAsks, isEmpty, reason: '没有快照就不 reconcile(版本错配安全)');
  });

  test('全局流 ui_request / hello.asks 同步解析选项详情并在摘卡时清理', () async {
    fake.globalHello = {
      't': 'hello',
      'asks': [
        {
          ...s7,
          'options': ['方案甲', '方案乙'],
          'recommended': 1,
          'message': '推荐乙',
          'deadline': 88888,
        },
      ],
    };
    final c = mk();
    addTearDown(c.dispose);
    await c.applySettings();
    expect(await until(() => c.bgAsks['s7'] == '选方案'), isTrue);
    final d7 = c.ledger.bgAskDetails['s7'];
    expect(d7, isNotNull);
    expect(d7!.options, ['方案甲', '方案乙']);
    expect(d7.recommended, 1);
    expect((d7.message ?? '').trim(), '推荐乙');
    expect(d7.deadline, 88888);

    fake.push({
      't': 'ui_request',
      ...s8,
      'options': ['继续', '取消'],
      'recommended': 0,
    });
    expect(await until(() => c.bgAsks['s8'] == '继续吗'), isTrue);
    expect(c.ledger.bgAskDetails['s8']?.options, ['继续', '取消']);

    fake.push({'t': 'ui_resolve', 'id': 's8', 'reqId': 'r8'});
    expect(await until(() => !c.bgAsks.containsKey('s8')), isTrue);
    expect(c.ledger.bgAskDetails.containsKey('s8'), isFalse);
  });
}
