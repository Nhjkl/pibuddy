import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/error_log.dart';
import 'package:pibuddy_app/prefs.dart';
import 'package:pibuddy_app/server_registry.dart';
import 'package:pibuddy_app/skill_prefs.dart';
import 'package:pibuddy_app/tokens.dart';
import 'package:pibuddy_app/util.dart';

import 'prefs.dart';

/// 测试通用前置:flutter_test 默认把所有 HttpClient 请求 mock 成 400,
/// 真 socket 测试要卸掉它;持久化换成内存 Store。
void initTestEnv([Map<String, Object> prefs = const {}]) {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  MemStore.install(prefs);
}

/// 复位测试间会串态的全局单例,与 [initTestEnv] 配对放 tearDown:
/// 注册表/外观/skill 偏好单例重建、错误日志清空、输入卡高度回默认。
/// 不动 Store 与 HttpOverrides:不重装 Store 是为了让 initTestEnv 种下的
/// MemStore 及其种子跨用例存活;不碰 HttpOverrides 是因为它由 initTestEnv
/// 按需置空(需要 flutter_test 400 mock 的启动型 widget 测试不能在
/// tearDown 里被反复卸载),且 flutter_test 无公开入口重装 mock、
/// 每个测试文件又是独立进程,不存在跨文件串态。
void resetTestEnv() {
  ServerRegistry.reset();
  Prefs.reset();
  SkillPrefs.reset();
  ErrorLog.entries.clear();
  inputCardHeight.value = 120;
}

/// [FakeServer.start] 并把 close 登记进本用例的拆除链。
/// [tester] 非 null(testWidgets)时起/关都走 runAsync:假时钟区里真 socket
/// 不推进。调用点必须在测试自身内(fake_server_teardown_test.dart 测的就是
/// close 顺序,仍手写 start/close,不走这里)。
Future<FakeServer> startFakeServer([WidgetTester? tester]) async {
  final FakeServer s;
  if (tester == null) {
    s = await FakeServer.start();
    addTearDown(s.close);
  } else {
    s = (await tester.runAsync(FakeServer.start))!;
    addTearDown(() => tester.runAsync(s.close));
  }
  return s;
}

/// 连到 [s] 的控制器(serverUrl/token/api 三件套)。
ChatController ctrlFor(FakeServer s) {
  final c = ChatController();
  c.settings.serverUrl = s.baseUrl;
  c.settings.token = 't';
  c.api = Api(c.settings.serverUrl, c.settings.token);
  return c;
}

/// 轮询等待 [f] 为真,最多 [ms](默认 10s:全量测试并行跑时本机偶有秒级停顿,3s 会误报)。
Future<bool> until(bool Function() f, {int ms = 10000}) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (true) {
    if (f()) return true;
    if (DateTime.now().isAfter(end)) return false;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// 点完确认框的确认键之后用这个代替 pumpAndSettle:确认键走「截帧 → 化沙 → pop」
/// 路径,截帧/读像素是引擎回调(不走假时钟),化沙动画的收尾也接着在真实 zone 里跑,
/// 所以整段放在 runAsync 里用真实时间推进;DELETE 请求也要等真实服务端收到。
Future<void> settleConfirm(WidgetTester tester) async {
  await tester.pumpAndSettle(); // 墨水动画 + endOfFrame 那一帧
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 500)); // 截帧 + 读像素
    await tester.pump(); // 进入化沙动画(或超时兜底)
    await tester.pump(T.durScatter + const Duration(milliseconds: 200)); // 播完
    await Future<void>.delayed(
      const Duration(milliseconds: 300),
    ); // pop → DELETE 到达假服务端
  });
  await tester.pumpAndSettle(); // 路由退场 + 响应处理
}

/// 进程内假服务端。默认行为 = 最常见的「发送桩」:懒创建回 [newSessionId]、
/// SSE 立即 401 断开(控制器走重连路径,不挂死)、其余路径回空 JSON。
/// 要推事件:打开 [holdEvents] 拿流;要特殊语义:往 [routes] 塞。
class FakeServer {
  FakeServer._();
  static Future<FakeServer> start() async {
    final f = FakeServer._();
    f.server = await HttpServer.bind('127.0.0.1', 0);
    f.server.listen(f._handle);
    f.sw.start();
    return f;
  }

  late final HttpServer server;
  String get baseUrl => 'http://127.0.0.1:${server.port}';

  // ---- 记录:所有请求按到达顺序 ----
  /// 'METHOD /path?query'
  final List<String> hits = [];

  /// 带请求体的请求(POST/PUT/DELETE),body 解析失败为 {}
  final List<({String method, String path, Map<String, dynamic> body})> bodies =
      [];

  /// 命中次数;带 query 的请求也算(如 /api/sessions?cwd=…)
  int hitsOf(String method, String path) {
    final key = '$method $path';
    return hits.where((h) => h == key || h.startsWith('$key?')).length;
  }

  Iterable<Map<String, dynamic>> bodiesFor(String path) =>
      bodies.where((b) => b.path == path).map((b) => b.body);

  /// 第 n 次(1 起)命中在 [hits] 里的下标;没有返回 -1
  int nthHit(int n, String method, String path) {
    var k = 0;
    for (var i = 0; i < hits.length; i++) {
      final key = '$method $path';
      final h = hits[i];
      if (h == key || h.startsWith('$key?')) k++;
      if (k == n) return i;
    }
    return -1;
  }

  // ---- 旋钮(默认值 = 发送桩) ----
  String newSessionId = 's1'; // POST /api/sessions 回复的 id
  bool queued = false; // POST …/message 回复
  int messageCode = 200;
  Map<String, dynamic>? snapshot; // GET …/messages;null = 空快照
  int msgFailUntilEventsHits =
      -1; // >-1 时:/messages 在会话流命中数 ≤ 该值前回 500(默认关:/messages 可能先于 /events 到达)
  /// true = SSE 保持打开并登记到流列表;false = 401 立断
  bool holdEvents = false;
  Map<String, dynamic> Function(String id)?
  sessionHello; // 默认 hello(busy false,lastSeq 0)
  Map<String, dynamic> globalHello = {'t': 'hello', 'asks': []};
  List<Map<String, dynamic>> sessions = []; // GET /api/sessions
  int listStatus = 200;
  Duration listDelay = Duration.zero;
  List<Map<String, dynamic>> skills = []; // GET /api/skills
  int unknownStatus = 200; // 未命中任何路由的路径
  /// 自定义路由,键 'METHOD /path' 或 '/path'(任意方法);请求体已预读。
  /// 命中即不再走默认逻辑。
  final Map<
    String,
    Future<void> Function(HttpRequest req, Map<String, dynamic> body)
  >
  routes = {};
  // 会话流故障注入(只对 holdEvents 生效)
  int eventsResetCount = 0; // 前 N 次不回字节直接掐断连接(服务不可达)
  int eventsFailCount = 0; // 前 N 次返回 [eventsStatus]
  int eventsStatus = 404;
  String? eventsFailFor; // 非 null 时只对该会话 id 失败
  final Stopwatch sw = Stopwatch();
  final List<int> eventsAt = []; // 每次 /events 命中的毫秒时间戳
  int get eventsHits =>
      hits.where((h) => h.contains('/events') && h != 'GET /api/events').length;

  // ---- 流 ----
  final List<HttpResponse> globalStreams = [];
  final Map<String, List<HttpResponse>> sessionStreams = {};
  Iterable<HttpResponse> streamsOf(String id) => sessionStreams[id] ?? const [];
  HttpResponse? lastSessionStream(String id) {
    final l = sessionStreams[id];
    return l == null || l.isEmpty ? null : l.last;
  }

  void push(Map<String, dynamic> obj) {
    for (final r in globalStreams) {
      _add(r, obj);
    }
  }

  void pushSession(String id, Map<String, dynamic> obj) {
    for (final r in streamsOf(id)) {
      _add(r, obj);
    }
  }

  Future<void> dropGlobal() => _drop(globalStreams);

  Future<void> dropSession(String id) => _drop(sessionStreams.remove(id) ?? []);

  Future<void> close() async {
    // 必须先 force 关服、再逐条 close 响应(顺序不能反):
    // 当客户端在 SSE 握手中途毁连(请求已到、服务端已注册并 flush hello,
    // 但响应字节未被客户端读取就收到 RST)时,dart:io 对该 HttpResponse 的
    // close() 会挂在 socket flush 上永不完成(单独复现见
    // test/fake_server_teardown_test.dart)。并行全量跑时,SSE 客户端的
    // cancel 与响应解析交错恰好踩中该状态,tearDown 曾因此卡死到 90s 超时。
    // server.close(force:true) 会立刻毁掉所有连接 socket,此后每条
    // response.close() 都因连接已关而立刻完成(正常返回或写错误,均被
    // _drop 捕获),扫尾不再可能挂起。
    await server.close(force: true);
    await _drop(globalStreams);
    for (final l in sessionStreams.values) {
      await _drop(l);
    }
    sessionStreams.clear();
  }

  static void _add(HttpResponse r, Map<String, dynamic> obj) {
    r.add(utf8.encode('data: ${jsonEncode(obj)}\n\n'));
  }

  static Future<void> _drop(List<HttpResponse> streams) async {
    for (final r in streams) {
      try {
        await r.close();
      } catch (_) {}
    }
    streams.clear();
  }

  static Future<void> json(
    HttpRequest req,
    Object body, {
    int status = 200,
  }) async {
    req.response.statusCode = status;
    req.response.headers.contentType = ContentType.json;
    req.response.write(jsonEncode(body));
    await req.response.close();
  }

  static Future<Map<String, dynamic>> readBody(HttpRequest req) async {
    final s = await utf8.decoder.bind(req).join();
    if (s.isEmpty) return {};
    return (jsonDecode(s) as Map).cast<String, dynamic>();
  }

  Future<void> _sse(HttpRequest req, String id) async {
    final res = req.response;
    res.headers.contentType = ContentType('text', 'event-stream');
    res.bufferOutput = false;
    (id == '' ? globalStreams : sessionStreams[id] ??= []).add(res);
    _add(res, id == '' ? globalHello : (sessionHello?.call(id) ?? _hello(id)));
    await res.flush();
  }

  static Map<String, dynamic> _hello(String id) => {
    't': 'hello',
    'id': id,
    'busy': false,
    'queued': 0,
    'lastSeq': 0,
  };

  Future<void> _handle(HttpRequest req) async {
    final method = req.method;
    final path = req.uri.path;
    hits.add('$method ${req.uri}');
    Map<String, dynamic> body = {};
    if (method != 'GET' && method != 'HEAD') body = await readBody(req);
    if (body.isNotEmpty) bodies.add((method: method, path: path, body: body));
    final route = routes['$method $path'] ?? routes[path];
    if (route != null) return route(req, body);

    if (path == '/api/events') return _sse(req, '');
    final seg = path.split('/'); // ''/api/sessions/<id>/events
    if (path.endsWith('/events')) {
      eventsAt.add(sw.elapsedMilliseconds);
      if (eventsAt.length <= eventsResetCount) {
        final sock = await req.response.detachSocket(writeHeaders: false);
        sock.destroy();
        return;
      }
      final id = seg[3];
      final fail =
          (eventsFailFor == null || eventsFailFor == id) &&
          eventsAt.length <= eventsFailCount;
      if (fail) {
        return json(req, {'error': 'session not loaded'}, status: eventsStatus);
      }
      if (holdEvents) return _sse(req, id);
      req.response.statusCode = 401;
      return req.response.close();
    }
    if (path.endsWith('/messages')) {
      if (eventsAt.length <= msgFailUntilEventsHits) {
        return json(req, {'error': 'boom'}, status: 500);
      }
      return json(
        req,
        snapshot ??
            {
              'messages': [],
              'lastSeq': 0,
              'running': false,
              'queued': 0,
              'pendingUi': [],
            },
      );
    }
    if (path == '/api/sessions' && method == 'GET') {
      if (listDelay > Duration.zero) await Future<void>.delayed(listDelay);
      return json(req, {'sessions': sessions}, status: listStatus);
    }
    if (path == '/api/sessions' && method == 'POST') {
      return json(req, {'id': newSessionId, 'running': false});
    }
    if (path.endsWith('/message') && method == 'POST') {
      return json(req, {'queued': queued}, status: messageCode);
    }
    if (path == '/api/models') return json(req, {'models': []});
    if (path == '/api/skills') return json(req, {'skills': skills});
    req.response.statusCode = unknownStatus;
    if (unknownStatus == 200) return json(req, <String, dynamic>{});
    return req.response.close();
  }
}

/// 可编程的 Api:按回调回 JSON;不配的路径 get/post 都回 {}。
class FakeApi extends Api {
  static const _fakeTimeout = Duration(seconds: 10);
  FakeApi([String tag = 'srv']) : super(tag, 't');

  final gets = <String>[];
  final getQueries = <Map<String, String>?>[];
  final posts = <String>[];
  final deletes = <String>[];
  FutureOr<Map<String, dynamic>> Function(String path)? onGet;
  FutureOr<Map<String, dynamic>> Function(String path, Map<String, String>? q)?
  onGetQ;
  FutureOr<Map<String, dynamic>> Function(String path)? onDelete;
  FutureOr<Map<String, dynamic>> Function(
    String path,
    Map<String, dynamic>? body,
  )?
  onPost;

  @override
  Future<Map<String, dynamic>> get(
    String path, [
    Map<String, String>? q,
    Duration timeout = _fakeTimeout,
  ]) async {
    gets.add(path);
    getQueries.add(q);
    if (onGetQ != null) return await onGetQ!(path, q);
    return await (onGet?.call(path) ?? {});
  }

  @override
  Future<Map<String, dynamic>> post(
    String path, [
    Map<String, dynamic>? body,
    Duration timeout = _fakeTimeout,
  ]) async {
    posts.add(path);
    return await (onPost?.call(path, body) ?? {});
  }

  @override
  Future<Map<String, dynamic>> delete(
    String path, [
    Duration timeout = _fakeTimeout,
  ]) async {
    deletes.add(path);
    return await (onDelete?.call(path) ?? {});
  }
}
