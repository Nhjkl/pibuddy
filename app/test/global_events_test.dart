import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 回归(docs/plan-reconnect-fix.md 2.6):全局事件流没有 seq/回放,重连只收到裸 hello,
/// 断线期间错过的 ui_request/ui_resolve 让后台决策卡徽标不丢即多。
/// 现在 hello 带服务端快照 asks,客户端按快照 reconcile;reconnectNow 也覆盖全局流
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  SharedPreferences.setMockInitialValues({});

  late _Fake fake;
  setUp(() async => fake = await _Fake.start());
  tearDown(() => fake.close());

  ChatController mk() {
    final c = ChatController();
    c.settings.serverUrl = fake.baseUrl;
    c.settings.token = 't';
    return c;
  }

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
    fake.asks = [s7];
    final c = mk();
    addTearDown(c.dispose);
    await c.applySettings(); // 启动路径:建 Api + 订阅全局流
    expect(await _until(() => c.bgAsks['s7'] == '选方案'), isTrue, reason: '首连快照补徽标');
    expect(c.bgAskMeta['s7'], {'reqId': 'r1', 'cwd': '/w', 'path': '/w/s7.jsonl'});
    expect(c.gConnected, isTrue);

    fake.push({'t': 'ui_request', ...s8}); // 在线时的实时事件照旧
    expect(await _until(() => c.bgAsks['s8'] == '继续吗'), isTrue);

    // 断线:期间 s8 的卡在另一端被答掉(服务端快照里只剩 s7)。
    // reconnectNow 对全局流也要立即生效,不等 10s 固定退避
    fake.asks = [s7];
    await fake.dropGlobal();
    expect(await _until(() => !c.gConnected), isTrue, reason: '流断了要立刻反映为离线');
    c.reconnectNow();
    expect(
      await _until(() => c.gConnected && c.bgAsks.containsKey('s7') && !c.bgAsks.containsKey('s8')),
      isTrue,
      reason: '重连 hello 快照对齐:留 s7、摘 s8',
    );
    expect(c.bgAsks.keys, ['s7']);
    expect(c.bgAskMeta.keys, ['s7']);
    expect(fake.globalHits, 2);
  });

  test('当前会话自己的卡不计入徽标(走会话流);旧服务端 hello 不带 asks → 不动徽标', () async {
    fake.asks = [s7, s8];
    final c = mk();
    addTearDown(c.dispose);
    c.api = Api(c.settings);
    await c.useSession('s7', '当前'); // 先进 s7,再订阅全局流
    await c.applySettings();
    expect(await _until(() => c.gConnected), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(c.bgAsks.keys, ['s8'], reason: 's7 是当前会话,它的卡不该进后台徽标');
    expect(c.bgAskMeta.keys, ['s8']);

    final c2 = mk();
    addTearDown(c2.dispose);
    fake.sendAsks = false; // 旧服务端
    await c2.applySettings();
    expect(await _until(() => c2.gConnected), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(c2.bgAsks, isEmpty, reason: '没有快照就不 reconcile(版本错配安全)');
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

/// 最小假服务端:全局流 hello 带可配置 asks 快照,可推事件/掐流;会话流/快照给空数据
class _Fake {
  _Fake._();
  static Future<_Fake> start() async {
    final f = _Fake._();
    f.server = await HttpServer.bind('127.0.0.1', 0);
    f.server.listen(f._handle);
    return f;
  }

  late final HttpServer server;
  final List<HttpResponse> _streams = [];
  int globalHits = 0;
  List<Map<String, dynamic>> asks = [];
  bool sendAsks = true;

  String get baseUrl => 'http://127.0.0.1:${server.port}';

  void push(Map<String, dynamic> obj) {
    for (final r in _streams) {
      r.add(utf8.encode('data: ${jsonEncode(obj)}\n\n'));
    }
  }

  Future<void> dropGlobal() async {
    for (final r in _streams) {
      try {
        await r.close();
      } catch (_) {}
    }
    _streams.clear();
  }

  Future<void> close() async {
    await dropGlobal();
    await server.close(force: true);
  }

  Future<void> _handle(HttpRequest req) async {
    final p = req.uri.path;
    final isGlobal = p == '/api/events';
    if (isGlobal || p.endsWith('/events')) {
      if (isGlobal) globalHits++;
      final res = req.response;
      res.headers.contentType = ContentType('text', 'event-stream');
      res.bufferOutput = false;
      if (isGlobal) {
        _streams.add(res);
        final hello = {'t': 'hello', if (sendAsks) 'asks': asks};
        res.add(utf8.encode('data: ${jsonEncode(hello)}\n\n'));
      } else {
        final id = p.split('/')[3];
        res.add(utf8.encode(
          'data: ${jsonEncode({'t': 'hello', 'id': id, 'busy': false, 'queued': 0, 'lastSeq': 0})}\n\n',
        ));
      }
      await res.flush();
      return; // 保持打开
    }
    if (p.endsWith('/messages')) {
      return _json(req, 200, {
        'messages': [],
        'lastSeq': 0,
        'running': false,
        'queued': 0,
        'pendingUi': [],
      });
    }
    if (p == '/api/models') return _json(req, 200, {'models': []});
    return _json(req, 200, <String, dynamic>{});
  }
}
