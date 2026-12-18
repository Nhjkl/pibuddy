import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/error_log.dart';
import 'package:pibuddy_app/models.dart';

import 'support/fake_server.dart';

/// 回归(docs/plan-reconnect-fix.md 批次 A):重连阶梯 → _tryRevive 自动恢复。
/// 原实现原生端对 404 的 /events 也发 _open → rTries 清零 → 阶梯卡在第一级 2s 循环,
/// _tryRevive 永远不触发;revive 的 HTTP 往返期间切会话会被清空;
/// 首连晚于快照重试预算时 _open 不补拉 → 已连接却永久空 transcript
void main() {
  initTestEnv();

  late FakeServer fake;
  setUp(() async {
    ErrorLog.entries.clear();
    fake = await FakeServer.start();
    fake.holdEvents = true;
    fake.newSessionId = 'n1'; // POST /api/sessions 后"会话回到内存"
    fake.sessions = [
      {'id': 's9', 'path': '/tmp/s9.jsonl'},
    ];
    fake.snapshot = {
      'messages': [
        {'role': 'user', 'text': 'q', 'ts': 1},
        {'role': 'assistant', 'text': 'par', 'ts': 2},
      ],
      'lastSeq': 0,
      'running': false,
      'queued': 0,
    };
  });
  tearDown(() => fake.close());

  ChatController mk() =>
      ctrlFor(fake)..reconnectBackoffMs = 20; // 阶梯 2/3/5/8…s → 40/60/100/160…ms
  int listHits() => fake.hitsOf('GET', '/api/sessions');
  int postHits() => fake.hitsOf('POST', '/api/sessions');

  test('T1 /events 404(服务端丢了内存会话)→ 第一级就按文件找回 → 重连成功', () async {
    fake.eventsFailFor = 's9';
    fake.eventsFailCount = 999; // s9 永远 404;revive 的 POST 之后换成 n1 才正常
    final c = mk();
    addTearDown(c.dispose);

    await c.useSession('s9', '旧会话');
    expect(await until(() => c.connected), isTrue, reason: '应自动重连成功');

    expect(fake.eventsHits, 2, reason: '一次 404 + 一次成功,不该 2s 一次无限打');
    expect(listHits(), 1, reason: 'GET /api/sessions 按文件找一次');
    expect(postHits(), 1, reason: 'POST /api/sessions 重开一次');
    expect(c.sessionId, 'n1', reason: '切到服务端重开后的新 id');
    expect(await until(() => c.items.length == 2), isTrue, reason: '重开后快照对齐');
    expect(ErrorLog.entries.any((e) => e.contains('已按文件恢复会话')), isTrue);
    expect(
      ErrorLog.entries.any((e) => e.contains('SSE HTTP 404')),
      isTrue,
      reason: '404 应带状态码进日志',
    );
  });

  test('T9 404 = 服务端可达但会话没了:第一级(仅一次失败后)就探测找回,不等阶梯第三级', () async {
    fake.eventsFailFor = 's9';
    fake.eventsFailCount = 999;
    final c = mk();
    addTearDown(c.dispose);

    await c.useSession('s9', '旧会话');
    expect(
      await until(() => listHits() == 1),
      isTrue,
      reason: '探测 GET /api/sessions',
    );
    // 按到达顺序断言(不用命中计数:轮询醒来时第 2 次 /events 可能已发出,计数会漂)
    final li = fake.hits.indexOf('GET /api/sessions');
    final e2 = fake.nthHit(2, 'GET', '/api/sessions/s9/events');
    expect(
      e2 == -1 || e2 > li,
      isTrue,
      reason: '探测发生在第 1 次 /events 失败之后、第 2 次之前: ${fake.hits}',
    );
    expect(await until(() => c.connected), isTrue);
  });

  test('T10 连接被掐(服务不可达)→ 不做探测白等,纯退避重连;恢复后一次连通并补快照', () async {
    fake.eventsResetCount = 3; // 前三次 /events 不回任何字节直接断开
    final c = mk();
    addTearDown(c.dispose);

    await c.useSession('s9', '旧会话');
    expect(await until(() => c.connected), isTrue, reason: '服务端恢复后阶梯重连');

    expect(fake.eventsHits, 4);
    expect(listHits(), 0, reason: '连接层失败期间不该探测(GET 也是白等)');
    expect(postHits(), 0);
    expect(c.sessionId, 's9', reason: '会话没丢,不该 revive');
    expect(
      await until(() => c.items.length == 2),
      isTrue,
      reason: '首连 _open 补拉快照',
    );
    expect(
      ErrorLog.entries.any((e) => e.contains('不可达')),
      isTrue,
      reason: '连接层错误归一成 SseUnreachable',
    );
    expect(ErrorLog.entries.any((e) => e.contains('SSE HTTP')), isFalse);
  });

  test('T11 黑屏回来阶梯已到上限:reconnectNow 立即重连且退避从头爬,不带着 30s 台阶干等', () async {
    fake.eventsFailCount = 999;
    fake.eventsStatus =
        503; // 非 404 非 SseUnreachable:rTries≥2 后每级先 revive(也 503)再继续爬
    fake.listStatus = 503;
    final c = mk();
    addTearDown(c.dispose);

    await c.useSession('s9', '旧会话');
    // 爬满 6 级失败:rTries 已到上限,600ms(30s×20ms)的重连定时器在途
    expect(await until(() => fake.eventsHits >= 7), isTrue);

    c.reconnectNow(); // 模拟切回前台:后台爬出的台阶必须作废
    expect(
      await until(() => fake.eventsHits >= 9, ms: 2000),
      isTrue,
      reason: '立即一跳 + 40ms 后一跳,两跳都该很快发生',
    );
    final g78 = fake.eventsAt[7] - fake.eventsAt[6];
    final g89 = fake.eventsAt[8] - fake.eventsAt[7];
    expect(g78, lessThan(200), reason: 'reconnectNow 要取消在途的 600ms 台阶,立即重连');
    expect(g89, greaterThanOrEqualTo(35), reason: '失败后下一跳从 2s(40ms) 级重新爬');
    expect(g89, lessThan(300), reason: '不能落回 600ms 上限台阶');
  });

  test('T2 /events 401 → 不假在线,阶梯间隔递增不被清零;服务端恢复后一次连通', () async {
    fake.eventsFailCount = 4;
    fake.eventsStatus = 401;
    fake.listStatus = 401; // revive 探测也 401 → 继续走阶梯
    final c = mk();
    addTearDown(c.dispose);
    var connectedAtHits = -1;
    c.addListener(() {
      if (c.connected && connectedAtHits < 0) connectedAtHits = fake.eventsHits;
    });

    await c.useSession('s9', '旧会话');
    expect(await until(() => c.connected), isTrue);

    expect(connectedAtHits, 5, reason: '前 4 次 401 期间绝不能显示已连接');
    expect(fake.eventsHits, 5);
    const want = [40, 60, 100, 160]; // 2/3/5/8 × 20ms
    final gaps = [
      for (var i = 1; i < want.length + 1; i++)
        fake.eventsAt[i] - fake.eventsAt[i - 1],
    ];
    for (var i = 0; i < want.length; i++) {
      expect(gaps[i], greaterThanOrEqualTo(want[i] - 5), reason: '阶梯第 $i 级下限');
      expect(gaps[i], lessThan(want[i] + 120), reason: '阶梯第 $i 级上限');
    }
    expect(ErrorLog.entries.where((e) => e.contains('SSE HTTP 401')).length, 4);
    expect(
      ErrorLog.entries.any((e) => e.contains('已重连')),
      isFalse,
      reason: '从未假在线过,首连不算重连',
    );
  });

  test('T3 revive 的 HTTP 往返期间用户切走 → 不清空新会话、不误报、不重开旧会话', () async {
    fake.eventsFailFor = 's9';
    fake.eventsFailCount = 999; // s9 永远 404;s10 正常
    fake.listDelay = const Duration(milliseconds: 300); // 拉长 revive 窗口
    final c = mk();
    addTearDown(c.dispose);

    await c.useSession('s9', '旧会话');
    expect(
      await until(() => listHits() == 1),
      isTrue,
      reason: '阶梯第三级应触发 revive 探测',
    );
    await c.useSession('s10', '新会话'); // 探测在途时切走(列表里没有 s10)
    await Future<void>.delayed(
      const Duration(milliseconds: 500),
    ); // 让 revive 的 await 走完

    expect(c.sessionId, 's10');
    expect(c.connected, isTrue, reason: '新会话自己的订阅正常连上');
    expect(await until(() => c.items.length == 2), isTrue, reason: '新会话内容完整');
    expect(c.items.whereType<ErrorMsg>(), isEmpty, reason: '不该误报"找不到当前会话"');
    expect(postHits(), 0, reason: '切走后不该再把 s9 重开');
    expect(ErrorLog.entries.any((e) => e.contains('已按文件恢复会话')), isFalse);
  });

  test('T4 进会话时快照预算已耗尽(服务端 5xx)→ 首个 _open 补拉快照,不是空 transcript', () async {
    fake.eventsFailCount = 8;
    fake.eventsStatus = 503;
    fake.listStatus = 503; // revive 探测也失败 → 一直走阶梯直到服务端恢复
    fake.msgFailUntilEventsHits = 8; // /messages 在恢复前也 5xx
    final c = mk();
    c.resyncBackoffMs = 10;
    addTearDown(c.dispose);

    await c.useSession('s9', '旧会话'); // 快照失败 → 退避重试 → 预算耗尽
    expect(
      await until(() => ErrorLog.entries.any((e) => e.contains('已停止重试'))),
      isTrue,
      reason: '快照预算应在首个 _open 之前耗尽,才是本场景',
    );
    expect(c.connected, isFalse);
    expect(c.items, isEmpty);

    expect(
      await until(() => c.connected, ms: 6000),
      isTrue,
      reason: '服务端恢复后阶梯重连',
    );
    expect(
      await until(() => c.items.isNotEmpty),
      isTrue,
      reason: '首连 _open 应补拉快照',
    );
    expect(c.items, hasLength(2));
    expect((c.items[1] as AssistantMsg).text, 'par');
  });
}
