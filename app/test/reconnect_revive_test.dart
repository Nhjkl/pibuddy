import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/error_log.dart';
import 'package:pibuddy_app/models.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 回归(docs/plan-reconnect-fix.md 批次 A):重连阶梯 → _tryRevive 自动恢复。
/// 原实现原生端对 404 的 /events 也发 _open → rTries 清零 → 阶梯卡在第一级 2s 循环,
/// _tryRevive 永远不触发;revive 的 HTTP 往返期间切会话会被清空;
/// 首连晚于快照重试预算时 _open 不补拉 → 已连接却永久空 transcript
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  SharedPreferences.setMockInitialValues({});

  late _Fake fake;
  ChatController mk() {
    final c = ChatController();
    c.settings.serverUrl = fake.baseUrl;
    c.settings.token = 't';
    c.api = Api(c.settings);
    c.reconnectBackoffMs = 20; // 阶梯 2/3/5/8…s → 40/60/100/160…ms
    return c;
  }

  setUp(() async {
    ErrorLog.entries.clear();
    fake = await _Fake.start();
  });
  tearDown(() => fake.close());

  test('T1 /events 404(服务端丢了内存会话)→ 第一级就按文件找回 → 重连成功', () async {
    fake.eventsFailFor = 's9';
    fake.eventsFailCount = 999; // s9 永远 404;revive 的 POST 之后换成 n1 才正常
    final c = mk();
    addTearDown(c.dispose);

    await c.useSession('s9', '旧会话');
    expect(await _until(() => c.connected), isTrue, reason: '应自动重连成功');

    expect(fake.eventsHits, 2, reason: '一次 404 + 一次成功,不该 2s 一次无限打');
    expect(fake.listHits, 1, reason: 'GET /api/sessions 按文件找一次');
    expect(fake.postHits, 1, reason: 'POST /api/sessions 重开一次');
    expect(c.sessionId, 'n1', reason: '切到服务端重开后的新 id');
    expect(await _until(() => c.items.length == 2), isTrue, reason: '重开后快照对齐');
    expect(ErrorLog.entries.any((e) => e.contains('已按文件恢复会话')), isTrue);
    expect(ErrorLog.entries.any((e) => e.contains('SSE HTTP 404')), isTrue,
        reason: '404 应带状态码进日志');
  });

  test('T9 404 = 服务端可达但会话没了:第一级(仅一次失败后)就探测找回,不等阶梯第三级', () async {
    fake.eventsFailFor = 's9';
    fake.eventsFailCount = 999;
    final c = mk();
    addTearDown(c.dispose);

    await c.useSession('s9', '旧会话');
    expect(await _until(() => fake.hitLog.contains('list')), isTrue, reason: '探测 GET /api/sessions');
    // 按到达顺序断言(不用命中计数:轮询醒来时第 2 次 /events 可能已发出,计数会漂)
    final li = fake.hitLog.indexOf('list');
    final e2 = fake.hitLog.indexOf('events#2');
    expect(e2 == -1 || e2 > li, isTrue,
        reason: '探测发生在第 1 次 /events 失败之后、第 2 次之前: ${fake.hitLog}');
    expect(await _until(() => c.connected), isTrue);
  });

  test('T10 连接被掐(服务不可达)→ 不做探测白等,纯退避重连;恢复后一次连通并补快照', () async {
    fake.eventsResetCount = 3; // 前三次 /events 不回任何字节直接断开
    final c = mk();
    addTearDown(c.dispose);

    await c.useSession('s9', '旧会话');
    expect(await _until(() => c.connected), isTrue, reason: '服务端恢复后阶梯重连');

    expect(fake.eventsHits, 4);
    expect(fake.listHits, 0, reason: '连接层失败期间不该探测(GET 也是白等)');
    expect(fake.postHits, 0);
    expect(c.sessionId, 's9', reason: '会话没丢,不该 revive');
    expect(await _until(() => c.items.length == 2), isTrue, reason: '首连 _open 补拉快照');
    expect(ErrorLog.entries.any((e) => e.contains('不可达')), isTrue,
        reason: '连接层错误归一成 SseUnreachable');
    expect(ErrorLog.entries.any((e) => e.contains('SSE HTTP')), isFalse);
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
    expect(await _until(() => c.connected), isTrue);

    expect(connectedAtHits, 5, reason: '前 4 次 401 期间绝不能显示已连接');
    expect(fake.eventsHits, 5);
    const want = [40, 60, 100, 160]; // 2/3/5/8 × 20ms
    final gaps = [
      for (var i = 1; i < want.length + 1; i++) fake.eventsAt[i] - fake.eventsAt[i - 1],
    ];
    for (var i = 0; i < want.length; i++) {
      expect(gaps[i], greaterThanOrEqualTo(want[i] - 5), reason: '阶梯第 $i 级下限');
      expect(gaps[i], lessThan(want[i] + 120), reason: '阶梯第 $i 级上限');
    }
    expect(ErrorLog.entries.where((e) => e.contains('SSE HTTP 401')).length, 4);
    expect(ErrorLog.entries.any((e) => e.contains('已重连')), isFalse,
        reason: '从未假在线过,首连不算重连');
  });

  test('T3 revive 的 HTTP 往返期间用户切走 → 不清空新会话、不误报、不重开旧会话', () async {
    fake.eventsFailFor = 's9';
    fake.eventsFailCount = 999; // s9 永远 404;s10 正常
    fake.listDelay = const Duration(milliseconds: 300); // 拉长 revive 窗口
    final c = mk();
    addTearDown(c.dispose);

    await c.useSession('s9', '旧会话');
    expect(await _until(() => fake.listHits == 1), isTrue, reason: '阶梯第三级应触发 revive 探测');
    await c.useSession('s10', '新会话'); // 探测在途时切走(列表里没有 s10)
    await Future<void>.delayed(const Duration(milliseconds: 500)); // 让 revive 的 await 走完

    expect(c.sessionId, 's10');
    expect(c.connected, isTrue, reason: '新会话自己的订阅正常连上');
    expect(await _until(() => c.items.length == 2), isTrue, reason: '新会话内容完整');
    expect(c.items.whereType<ErrorMsg>(), isEmpty, reason: '不该误报"找不到当前会话"');
    expect(fake.postHits, 0, reason: '切走后不该再把 s9 重开');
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
    expect(await _until(() => ErrorLog.entries.any((e) => e.contains('已停止重试'))), isTrue,
        reason: '快照预算应在首个 _open 之前耗尽,才是本场景');
    expect(c.connected, isFalse);
    expect(c.items, isEmpty);

    expect(await _until(() => c.connected, ms: 6000), isTrue, reason: '服务端恢复后阶梯重连');
    expect(await _until(() => c.items.isNotEmpty), isTrue, reason: '首连 _open 应补拉快照');
    expect(c.items, hasLength(2));
    expect((c.items[1] as AssistantMsg).text, 'par');
  });
}

Future<bool> _until(bool Function() f, {int ms = 3000}) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (true) {
    if (f()) return true;
    if (DateTime.now().isAfter(end)) return false;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Future<void> _json(HttpRequest req, int status, Object body) async {
  req.response.statusCode = status;
  req.response.headers.contentType = ContentType.json;
  req.response.write(jsonEncode(body));
  await req.response.close();
}

/// 最小假服务端:/events 可配置失败次数与状态码,POST /api/sessions 后"会话回到内存"
class _Fake {
  _Fake._();
  static Future<_Fake> start() async {
    final f = _Fake._();
    f.server = await HttpServer.bind('127.0.0.1', 0);
    f._sw.start();
    f.server.listen(f._handle);
    return f;
  }

  late final HttpServer server;
  final _sw = Stopwatch();
  final List<HttpResponse> _sse = [];
  int eventsHits = 0, listHits = 0, postHits = 0;
  final List<String> hitLog = []; // 请求到达顺序(events#N / list / post):断言先后关系不受轮询时机影响
  final List<int> eventsAt = []; // 每次 /events 命中的毫秒时间戳:验证阶梯间隔
  int eventsResetCount = 0; // 前 N 次 /events 不回字节直接掐断连接(服务不可达)
  int eventsFailCount = 0; // 前 N 次 /events 返回 eventsStatus
  String? eventsFailFor; // 非 null 时只对该会话 id 失败
  int eventsStatus = 404;
  int listStatus = 200; // GET /api/sessions 状态码:≠200 = 服务端不可用(revive 探测失败)
  Duration listDelay = Duration.zero;
  int msgFailUntilEventsHits = 0; // /messages 在 events 命中数 ≤ 该值前返回 500
  List<Map<String, dynamic>> sessions = [
    {'id': 's9', 'path': '/tmp/s9.jsonl'},
  ];
  String get baseUrl => 'http://127.0.0.1:${server.port}';

  Future<void> close() async {
    for (final r in _sse) {
      try {
        await r.close();
      } catch (_) {}
    }
    await server.close();
  }

  Future<void> _handle(HttpRequest req) async {
    final p = req.uri.path;
    if (p == '/api/events') {
      // 全局流:本文件不测它,给个合法 hello 挂着即可(不能落进下面的会话 /events 分支)
      final res = req.response;
      res.headers.contentType = ContentType('text', 'event-stream');
      res.bufferOutput = false;
      _sse.add(res);
      res.add(utf8.encode('data: ${jsonEncode({'t': 'hello', 'asks': []})}\n\n'));
      await res.flush();
      return;
    }
    final seg = p.split('/'); // ''/api/sessions/<id>/events
    if (p.endsWith('/events')) {
      eventsHits++;
      eventsAt.add(_sw.elapsedMilliseconds);
      hitLog.add('events#$eventsHits');
      if (eventsHits <= eventsResetCount) {
        final sock = await req.response.detachSocket(writeHeaders: false);
        sock.destroy();
        return;
      }
      final fail = (eventsFailFor == null || eventsFailFor == seg[3]) &&
          eventsHits <= eventsFailCount;
      if (fail) return _json(req, eventsStatus, {'error': 'session not loaded'});
      final res = req.response;
      res.headers.contentType = ContentType('text', 'event-stream');
      res.bufferOutput = false;
      _sse.add(res);
      res.add(utf8.encode(
        'data: ${jsonEncode({'t': 'hello', 'id': seg[3], 'busy': false, 'queued': 0, 'lastSeq': 0})}\n\n',
      ));
      await res.flush();
      return; // 保持打开
    }
    if (p == '/api/sessions' && req.method == 'GET') {
      listHits++;
      hitLog.add('list');
      if (listDelay > Duration.zero) await Future<void>.delayed(listDelay);
      if (listStatus != 200) return _json(req, listStatus, {'error': 'unavailable'});
      return _json(req, 200, {'sessions': sessions});
    }
    if (p == '/api/sessions' && req.method == 'POST') {
      postHits++;
      hitLog.add('post');
      return _json(req, 200, {'id': 'n1', 'running': false});
    }
    if (p.endsWith('/messages')) {
      if (eventsHits <= msgFailUntilEventsHits) return _json(req, 500, {'error': 'boom'});
      return _json(req, 200, {
        'messages': [
          {'role': 'user', 'text': 'q', 'ts': 1},
          {'role': 'assistant', 'text': 'par', 'ts': 2},
        ],
        'lastSeq': 0,
        'running': false,
        'queued': 0,
      });
    }
    return _json(req, 200, <String, dynamic>{});
  }
}
