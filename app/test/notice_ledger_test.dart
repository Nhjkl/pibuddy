import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/notice_ledger.dart';

import 'support/fake_server.dart';

/// NoticeLedger:全局事件流(/api/events)之上的后台决策卡账本。
/// 非当前会话的 ui_request 计徽标、ui_resolve 摘、断线 10s 重订、
/// hello.asks 快照对齐、dispose 后彻底静默。
void main() {
  initTestEnv();
  tearDown(resetTestEnv);

  late FakeServer fake;
  setUp(() async {
    fake = await startFakeServer();
    fake.holdEvents = true; // 全局流保持打开,事件用 push 手动喂
  });

  NoticeLedger mk() => NoticeLedger(
    api: () => Api(fake.baseUrl, 'test-token'),
    sessionId: () => 's9',
    onSkillsChanged: () {},
  );

  const askBg1 = {
    'id': 'bg1',
    'reqId': 'q1',
    'title': '选库',
    'cwd': '/w',
    'path': '/w/.pi/sessions/bg1.jsonl',
  };
  const askBg2 = {
    'id': 'bg2',
    'reqId': 'q3',
    'title': '另一单',
    'cwd': '/w',
    'path': '/w/.pi/sessions/bg2.jsonl',
  };
  const askBg3 = {
    'id': 'bg3',
    'reqId': 'q4',
    'title': '新卡',
    'cwd': '/w',
    'path': '/w/.pi/sessions/bg3.jsonl',
  };

  test('非当前会话的 ui_request 进徽标,当前会话的不计', () async {
    final ledger = mk();
    addTearDown(ledger.dispose);
    ledger.watch();
    expect(
      await until(() => ledger.gConnected),
      isTrue,
      reason: '订阅后 hello 到达',
    );

    fake.push({'t': 'ui_request', ...askBg1});
    expect(
      await until(() => ledger.bgAsks['bg1'] == '选库'),
      isTrue,
      reason: '后台会话的 ui_request 计徽标',
    );
    expect(ledger.bgAskMeta['bg1'], {
      'reqId': 'q1',
      'cwd': '/w',
      'path': '/w/.pi/sessions/bg1.jsonl',
    }, reason: '回跳凭据随卡入账');

    // 当前会话的卡不进。负面断言借 SSE 有序性:后推的 bg2 落地,
    // 即证明 s9 那条已被消费且未入账
    fake.push({'t': 'ui_request', 'id': 's9', 'reqId': 'q2', 'title': '本会话'});
    fake.push({'t': 'ui_request', ...askBg2});
    expect(
      await until(() => ledger.bgAsks.containsKey('bg2')),
      isTrue,
      reason: '推进可观测事件,确认 s9 那条已被消费',
    );
    expect(ledger.bgAsks.containsKey('s9'), isFalse, reason: '当前会话的卡不计徽标');
    expect(ledger.bgAskMeta.containsKey('s9'), isFalse, reason: '凭据同样不入账');
  });

  test('ui_resolve 摘卡;归 0 时徽标与凭据全清', () async {
    final ledger = mk();
    addTearDown(ledger.dispose);
    ledger.watch();
    expect(
      await until(() => ledger.gConnected),
      isTrue,
      reason: '订阅后 hello 到达',
    );

    fake.push({'t': 'ui_request', ...askBg1});
    fake.push({'t': 'ui_request', ...askBg2});
    expect(
      await until(() => ledger.bgAsks.length == 2),
      isTrue,
      reason: '两张后台卡都入账',
    );

    fake.push({'t': 'ui_resolve', 'id': 'bg1', 'reqId': 'q1'});
    expect(
      await until(() => !ledger.bgAsks.containsKey('bg1')),
      isTrue,
      reason: 'ui_resolve 摘掉对应卡',
    );
    expect(ledger.bgAskMeta.containsKey('bg1'), isFalse, reason: '凭据同步摘除');
    expect(ledger.bgAsks.length, 1, reason: '另一张不受影响');

    fake.push({'t': 'ui_resolve', 'id': 'bg2', 'reqId': 'q3'});
    expect(
      await until(() => ledger.bgAsks.isEmpty),
      isTrue,
      reason: '全部 resolve 后归 0',
    );
    expect(ledger.bgAskMeta, isEmpty, reason: '归 0 时凭据全清');
  });

  test('全局流 onError:立即离线,10s 重订间隔内不重试,到点自动重连', () {
    fakeAsync((async) {
      final ctrls = <StreamController<Map<String, dynamic>>>[];
      final ledger = NoticeLedger(
        api: () {
          final ctrl = StreamController<Map<String, dynamic>>();
          ctrls.add(ctrl);
          return _StubApi(ctrl);
        },
        sessionId: () => 's9',
        onSkillsChanged: () {},
      );
      ledger.watch();
      expect(ctrls.length, 1, reason: '首连订阅一次');
      ctrls.single.add({'t': 'hello', 'id': 's9'});
      async.flushMicrotasks();
      expect(ledger.gConnected, isTrue, reason: 'hello 标记已连');

      ctrls.single.addError(Exception('sse broken'));
      async.flushMicrotasks();
      expect(ledger.gConnected, isFalse, reason: 'onError 立即反映为离线');

      async.elapse(const Duration(seconds: 9));
      expect(ctrls.length, 1, reason: '_rewatchDelay(10s) 内不重订');

      async.elapse(const Duration(seconds: 1));
      expect(ctrls.length, 2, reason: '10s 到点自动重订');

      ledger.dispose();
    });
  });

  test('hello.asks 对齐:首连快照补齐徽标;重连后旧卡摘除、新卡补进', () async {
    final ledger = mk();
    addTearDown(ledger.dispose);
    fake.globalHello = {
      't': 'hello',
      'asks': [askBg1, askBg2],
    };
    ledger.watch();
    expect(
      await until(() => ledger.bgAsks.length == 2),
      isTrue,
      reason: '服务端报 2 张卡 → 徽标 2',
    );
    expect(ledger.bgAskMeta['bg2']?['reqId'], 'q3', reason: '快照卡带回跳凭据');

    // 断线重连:新快照只剩 bg2/bg3 → bg1 摘除、bg3 补进
    fake.globalHello = {
      't': 'hello',
      'asks': [askBg2, askBg3],
    };
    await fake.dropGlobal();
    expect(await until(() => !ledger.gConnected), isTrue, reason: '流断立即离线');
    ledger.reconnectNow();
    expect(
      await until(() => ledger.bgAsks.containsKey('bg3')),
      isTrue,
      reason: '重连快照补新卡',
    );
    expect(ledger.bgAsks.containsKey('bg1'), isFalse, reason: '快照缺的旧卡摘除');
    expect(ledger.bgAsks.containsKey('bg2'), isTrue, reason: '仍在快照的卡保留');
    expect(ledger.bgAskMeta.keys, ['bg2', 'bg3'], reason: '凭据与卡同步对齐');
  });

  test('dispose 后不再响应全局事件', () async {
    final ledger = mk();
    var changes = 0;
    ledger.addListener(() => changes++);
    ledger.watch();
    expect(
      await until(() => ledger.gConnected),
      isTrue,
      reason: '订阅后 hello 到达',
    );
    ledger.dispose(); // 本用例自己关,不登记 tearDown:二次 dispose 会触发断言

    // 负面断言宽限窗:给「dispose 后事件仍被处理」留机会
    fake.push({'t': 'ui_request', ...askBg1});
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(changes, 0, reason: 'dispose 后事件不驱动 notifyListeners');
    expect(ledger.bgAsks, isEmpty, reason: '卡也不再入账');
  });
}

/// 只为断线重订测试造可控的全局流:每次 globalEvents() 给一个新 controller
class _StubApi extends FakeApi {
  _StubApi(this.ctrl) : super('stub');

  final StreamController<Map<String, dynamic>> ctrl;

  @override
  ({Stream<Map<String, dynamic>> events, Future<void> Function() cancel})
  globalEvents() => (events: ctrl.stream, cancel: () async => ctrl.close());
}
