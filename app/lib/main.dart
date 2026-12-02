import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb, Uint8List, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart' show Clipboard, ClipboardData, SystemChrome, SystemUiOverlayStyle;
import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:image_picker/image_picker.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:url_launcher/url_launcher.dart';
import 'package:http/http.dart' as http;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'sse/sse.dart';
import 'tokens.dart';

void main() {
  // Android 状态栏融入深色背景
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Color(0xFF0E1730),
    statusBarIconBrightness: Brightness.light,
  ));
  runApp(const PiBuddyApp());
}

class PiBuddyApp extends StatelessWidget {
  const PiBuddyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PiBuddy',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF0A0F1E),
        colorScheme: const ColorScheme(
          brightness: Brightness.dark,
          primary: Color(0xFF22D3EE), onPrimary: Color(0xFF06202B),
          secondary: Color(0xFF8B5CF6), onSecondary: Colors.white,
          tertiary: Color(0xFF7DD3FC),
          surface: Color(0xFF131A2C), onSurface: Color(0xFFE6EAF6),
          surfaceContainerLowest: Color(0xFF0E1424),
          surfaceContainerLow: Color(0xFF141B30),
          surfaceContainer: Color(0xFF1A2238),
          surfaceContainerHigh: Color(0xFF202A44),
          surfaceContainerHighest: Color(0xFF252F4B),
          onSurfaceVariant: Color(0xFFA5B1CC),
          outlineVariant: Color(0xFF2C3A5C),
          error: Color(0xFFF87171), onError: Color(0xFF2A0A0A),
        ),
      ),
      home: const ChatScreen(),
    );
  }
}

// ---------------- models ----------------

class Settings {
  String serverUrl; // e.g. http://192.168.1.5:8788
  String token;
  String cwd; // workspace path on the server
  Settings({this.serverUrl = '', this.token = '', this.cwd = ''});

  // Pre-configured defaults: Android talks to the VPN/ZeroTier address,
  // the H5 build runs in a browser on the Windows host where only loopback works.
  static const vpnUrl = 'http://192.168.193.99:8788';
  static const localUrl = 'http://127.0.0.1:8788';
  static const defToken = 'pibuddy-7f3a9c2e1d';
  static const defCwd = '/home/sean/.local/learn/docs';
}

/// One rendered row in the transcript.
abstract class ChatItem {
  String key = DateTime.now().microsecondsSinceEpoch.toString();
}

class UserMsg extends ChatItem {
  final String text;
  bool runOpen = false; // expand the hidden middle of this run
  int? ts; // unix ms,来自服务端消息
  UserMsg(this.text, {this.ts});
}

/// 已上传待发送的图片:缩略图字节 + 服务器路径
class PendingImage {
  final String serverPath;
  final Uint8List thumb;
  PendingImage(this.serverPath, this.thumb);
}

class AssistantMsg extends ChatItem {
  String text = '';
  String thinking = ''; // reasoning content
  bool streaming = true;
  String stopNote = ''; // e.g. 已中止 / 出错原因
  final List<ToolItem> tools = []; // tool calls made this turn
  bool metaOpen = false; // thinking + tool cards collapsed by default
  int? ts;
  Map<String, dynamic>? usage; // 最后一轮 token 用量(input/cacheRead/cacheWrite/output)
  AssistantMsg({this.ts});
}

class ToolItem {
  final String id; // toolCallId
  String title; // "ls" from live events
  String name; // tool name (history)
  String preview; // args json preview
  String result = '';
  bool isError = false;
  bool running = true;
  bool open = false;
  ToolItem({required this.id, this.title = '', this.name = '', this.preview = ''});
}

class ErrorMsg extends ChatItem {
  final String text;
  ErrorMsg(this.text);
}

class SessionInfo {
  final String id, name, path;
  final String modified;
  final int messageCount;
  SessionInfo(this.id, this.name, this.path, this.modified, this.messageCount);
}

// ---------------- API client ----------------

class Api {
  final Settings s;
  Api(this.s);

  Uri uri(String path, [Map<String, String>? q]) {
    var base = s.serverUrl.replaceAll(RegExp(r'/+$'), '');
    var u = Uri.parse('$base$path');
    if (q != null) u = u.replace(queryParameters: {...u.queryParameters, ...q});
    return u;
  }

  Map<String, String> get headers => {
        'authorization': 'Bearer ${s.token}',
        'content-type': 'application/json; charset=utf-8',
      };

  Map<String, dynamic> _decode(http.Response res) {
    if (res.body.isEmpty) return <String, dynamic>{};
    return (jsonDecode(utf8.decode(res.bodyBytes)) as Map).cast<String, dynamic>();
  }

  Future<Map<String, dynamic>> get(String path, [Map<String, String>? q]) async {
    final res = await http.get(uri(path, q), headers: headers).timeout(const Duration(seconds: 10));
    final data = _decode(res);
    if (res.statusCode >= 400) throw Exception('HTTP ${res.statusCode}: ${res.body}');
    return data;
  }

  Future<Map<String, dynamic>> post(String path, [Map<String, dynamic>? body]) async {
    final res = await http.post(uri(path), headers: headers, body: utf8.encode(jsonEncode(body ?? {})))
        .timeout(const Duration(seconds: 10));
    final data = _decode(res);
    if (res.statusCode >= 400) throw Exception('HTTP ${res.statusCode}: ${res.body}');
    return data;
  }

  Future<Map<String, dynamic>> delete(String path) async {
    final res = await http.delete(uri(path), headers: headers).timeout(const Duration(seconds: 10));
    final data = _decode(res);
    if (res.statusCode >= 400) throw Exception('HTTP ${res.statusCode}: ${res.body}');
    return data;
  }

  /// 上传图片字节到服务器临时目录,返回绝对路径(拼进消息文本发给 AI)
  Future<String> upload(String name, List<int> bytes) async {
    final res = await http.post(uri('/api/upload', {'name': name}), headers: {
      'authorization': 'Bearer ${s.token}',
      'content-type': 'application/octet-stream',
    }, body: bytes).timeout(const Duration(seconds: 30));
    final data = _decode(res);
    if (res.statusCode >= 400) throw Exception('HTTP ${res.statusCode}: ${res.body}');
    return data['path'] as String;
  }

  /// 拉取服务器上已上传的图片字节(用于气泡内回显)
  Future<Uint8List> getFile(String path) async {
    final res = await http.get(uri('/api/file', {'path': path}), headers: {
      'authorization': 'Bearer ${s.token}',
    }).timeout(const Duration(seconds: 20));
    if (res.statusCode >= 400) throw Exception('HTTP ${res.statusCode}');
    return res.bodyBytes;
  }

  /// SSE stream of session events. Returns a cancel function.
  ({Stream<Map<String, dynamic>> events, Future<void> Function() cancel}) events(String sessionId) {
    return connectSse(uri('/api/sessions/$sessionId/events').toString(), s.token);
  }
}

// ---------------- chat screen ----------------

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver {
  static const demo = bool.fromEnvironment('DEMO');
  Settings settings = Settings();
  Api? api;
  String? sessionId;
  String sessionName = '新会话';
  final List<ChatItem> items = [];
  final List<PendingImage> pendingImages = []; // 待发送图片缩略图区
  final input = TextEditingController();
  final scroll = ScrollController();
  bool busy = false; // a run is streaming
  bool stick = true; // auto-scroll pinned to bottom
  String status = ''; // "思考中…" / "工具: xxx"
  List<Map<String, String>> models = []; // {id, name, provider}
  final Map<String, int> modelCw = {}; // id -> contextWindow(tokens)
  String? curModel; // active session's model
  String? pendingModel; // model chosen before a session exists
  List<String> thinkLevels = []; // available thinking levels for current model
  String? curThink; // active session's thinking level
  String? pendingThink; // thinking chosen before a session exists
  bool panelOpen = false;
  StreamSubscription? sseSub;
  void Function()? cancelSse;
  bool connected = false; // SSE 流是否存活
  bool seenOpen = false; // 本次订阅是否已收到 _open(区分首连/重连)
  Timer? rTimer; // 重连退避定时器
  int rTries = 0;

  @override
  void initState() {
    super.initState();
    scroll.addListener(() {
      if (!scroll.hasClients) return;
      final pinned = scroll.position.maxScrollExtent - scroll.position.pixels < 60;
      if (pinned != stick) setState(() => stick = pinned);
    });
    if (!demo) ErrorLog.init();
    input.addListener(_onDraftChanged);
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    // 切回前台时若已断线,立即重连不等退避
    if (s == AppLifecycleState.resumed && !connected && sessionId != null) {
      rTimer?.cancel();
      rTimer = null;
      _reconnect();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    rTimer?.cancel();
    _draftTimer?.cancel();
    sseSub?.cancel();
    cancelSse?.call();
    input.dispose();
    scroll.dispose();
    super.dispose();
  }

  void _fillDemo() {
    sessionName = '修复登录页样式';
    curModel = 'bigmodel/glm-5.3';
    models = [
      {'id': 'kimi/k3.1-pro', 'name': 'Kimi K3.1 Pro (Plus·256K)', 'provider': 'kimi'},
      {'id': 'kimi/kimi-for-coding', 'name': 'Kimi for Coding (Plus·1M)', 'provider': 'kimi'},
      {'id': 'kimi/k3', 'name': 'Kimi K3 (Plus·256K)', 'provider': 'kimi'},
      {'id': 'kimi/k3-256k', 'name': 'Kimi K3 256K (Plus)', 'provider': 'kimi'},
      {'id': 'bigmodel/glm-5.3', 'name': 'GLM 5.3', 'provider': 'bigmodel'},
      {'id': 'bigmodel/glm-5.3-flash', 'name': 'GLM-5.3-Flash', 'provider': 'bigmodel'},
    ];
    final t1 = AssistantMsg()
      ..streaming = false
      ..thinking = '用户想要一个干净的登录页。先看一下现有的 login.dart 结构，检查表单校验和布局问题……'
      ..text = '我来看一下登录页的代码。';
    t1.tools..add(ToolItem(id: 'a', title: 'read lib/pages/login.dart')..running = false..result = 'class LoginPage extends StatelessWidget {\n  // 表单: 用户名 + 密码 + 登录按钮\n}')..add(ToolItem(id: 'b', title: 'rg "LoginPage" lib/')..running = false..result = 'lib/main.dart:23:  home: LoginPage(),\nlib/pages/login.dart:1: class LoginPage');
    final t2 = AssistantMsg()
      ..streaming = false
      ..text = '''找到了。登录页在 `lib/pages/login.dart`,主要问题是:**表单没有校验反馈**,而且密码输入框没有切换明文的功能。

我建议这样改:

1. 给 `TextFormField` 加 `validator`,空值时提示“请输入用户名”
2. 密码框尾部加一个可见性切换图标
3. 登录按钮加 `loading` 状态,防止重复提交

```dart
TextFormField(
  obscureText: _hidePassword,
  decoration: InputDecoration(
    suffixIcon: IconButton(
      icon: Icon(_hidePassword ? Icons.visibility_off : Icons.visibility),
      onPressed: () => setState(() => _hidePassword = !_hidePassword),
    ),
  ),
)
```

需要我直接改吗?''';
    items..add(UserMsg('帮我看看登录页为什么点登录没反应'))..add(t1)..add(t2);
    final t3 = AssistantMsg()..text = '好,顺手把注册页的同样问题也一起修了。'..streaming = false;
    items..add(UserMsg('可以,顺便把注册页也看看'))..add(t3);
    if (demoPanel) panelOpen = true;
  }

  static const demoPanel = bool.fromEnvironment('DEMO_PANEL');

  Future<void> _load() async {
    if (demo) return _fillDemo(); // screenshot-only build: --dart-define=DEMO=true
    final p = await SharedPreferences.getInstance();
    settings
      ..serverUrl = p.getString('serverUrl') ?? (kIsWeb ? Settings.localUrl : Settings.vpnUrl)
      ..token = p.getString('token') ?? Settings.defToken
      ..cwd = p.getString('cwd') ?? Settings.defCwd;
    if (!mounted) return;
    if (settings.serverUrl.isEmpty || settings.token.isEmpty) {
      _openSettings();
    } else {
      setState(() => api = Api(settings));
      _loadModels();
      _initNotify();
      _restoreDraft(); // 启动时找回上次未发出的草稿(draft.new)
    }
  }

  Future<void> _loadModels() async {
    if (api == null) return;
    try {
      final r = await api!.get('/api/models');
      if (!mounted) return;
      setState(() {
        models = (r['models'] as List).map((m) => {'id': m['id'] as String, 'name': (m['name'] ?? '') as String, 'provider': (m['provider'] ?? '') as String}).toList();
        for (final m in r['models'] as List) {
          final cw = m['cw'];
          if (cw is num) modelCw[m['id'] as String] = cw.toInt();
        }
      });
    } catch (_) {}
  }

  Future<void> _openSettings() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => SettingsScreen(settings: settings)));
    final p = await SharedPreferences.getInstance();
    await p.setString('serverUrl', settings.serverUrl);
    await p.setString('token', settings.token);
    await p.setString('cwd', settings.cwd);
    setState(() => api = Api(settings));
  }

  void _scrollDown() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!scroll.hasClients || !stick) return;
      scroll.animateTo(scroll.position.maxScrollExtent, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
    });
  }

  // ---- transcript building ----

  AssistantMsg _streamMsg() {
    if (items.isEmpty || items.last is! AssistantMsg || !(items.last as AssistantMsg).streaming) {
      items.add(AssistantMsg(ts: DateTime.now().millisecondsSinceEpoch));
    }
    return items.last as AssistantMsg;
  }

  ToolItem? _findTool(String id) {
    for (final it in items.reversed) {
      if (it is AssistantMsg) {
        for (final t in it.tools.reversed) {
          if (t.id == id) return t;
        }
      }
    }
    return null;
  }

  void _loadHistory(List<dynamic> messages) {
    for (final raw in messages) {
      final m = raw as Map<String, dynamic>;
      final role = m['role'] as String;
      if (role == 'user') {
        items.add(UserMsg((m['text'] ?? '') as String, ts: m['ts'] as int?));
      } else if (role == 'assistant') {
        final a = AssistantMsg(ts: m['ts'] as int?)
          ..text = (m['text'] ?? '') as String
          ..thinking = (m['thinking'] ?? '') as String
          ..usage = m['usage'] as Map<String, dynamic>?
          ..streaming = false;
        final sr = (m['stopReason'] ?? '') as String;
        if (sr == 'aborted') a.stopNote = '已中止';
        if (sr == 'length') a.stopNote = '达到长度上限';
        if ((m['errorMessage'] ?? '') != '') a.stopNote = (m['errorMessage'] as String);
        for (final tc in ((m['toolCalls'] ?? []) as List)) {
          final c = tc as Map<String, dynamic>;
          a.tools.add(ToolItem(id: c['id'] as String, name: c['name'] as String, preview: (c['preview'] ?? '') as String));
        }
        if (a.text.isNotEmpty || a.thinking.isNotEmpty || a.stopNote.isNotEmpty || a.tools.isNotEmpty) items.add(a);
      } else if (role == 'toolResult') {
        var tool = _findTool(m['toolCallId'] as String);
        if (tool == null) {
          tool = ToolItem(id: m['toolCallId'] as String, name: (m['toolName'] ?? '') as String);
          final AssistantMsg host;
          if (items.isNotEmpty && items.last is AssistantMsg) {
            host = items.last as AssistantMsg;
          } else {
            host = AssistantMsg()..streaming = false;
            items.add(host);
          }
          host.tools.add(tool);
        }
        tool
          ..result = (m['text'] ?? '') as String
          ..isError = m['isError'] == true
          ..running = false;
      }
    }
  }

  // ---- session lifecycle ----

  // ---- 输入草稿:按会话持久化,切会话/重启不丢 ----
  Timer? _draftTimer;
  void _onDraftChanged() {
    _draftTimer?.cancel();
    final key = 'draft.${sessionId ?? 'new'}'; // 捕获当下的 key,避免延迟写入串会话
    final txt = input.text;
    _draftTimer = Timer(const Duration(milliseconds: 600), () async {
      (await SharedPreferences.getInstance()).setString(key, txt);
    });
  }

  Future<void> _restoreDraft() async {
    final p = await SharedPreferences.getInstance();
    if (!mounted) return;
    final d = p.getString('draft.${sessionId ?? 'new'}') ?? '';
    if (input.text != d) input.text = d;
  }

  // ---- 后台完成通知(Android) ----
  FlutterLocalNotificationsPlugin? _notify;
  Future<void> _initNotify() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      final p = FlutterLocalNotificationsPlugin();
      final ok = await p.initialize(settings: const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')));
      await p.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.requestNotificationsPermission();
      if (ok ?? false) _notify = p;
    } catch (_) {} // 通知不可用不影响聊天
  }

  void _notifyIfHidden(String body) {
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) return;
    _notify?.show(
      id: 1,
      title: 'PiBuddy',
      body: body,
      notificationDetails: const NotificationDetails(android: AndroidNotificationDetails('pibuddy', '任务完成', importance: Importance.high, priority: Priority.high)),
    );
  }

  Future<void> _newSession() async {
    if (api == null) return;
    // 不预创建服务端会话:回到空态即可,首条消息发送时才懒创建,避免空会话污染历史列表
    rTimer?.cancel();
    rTimer = null;
    sseSub?.cancel();
    cancelSse?.call();
    setState(() {
      sessionId = null;
      sessionName = '新会话';
      items.clear();
      pendingImages.clear();
      status = '';
      busy = false;
      connected = false;
      seenOpen = false;
    });
    _restoreDraft(); // 新会话草稿键为 draft.new
  }

  Future<void> _useSession(String id, String name) async {
    rTimer?.cancel();
    rTimer = null;
    rTries = 0;
    sseSub?.cancel();
    cancelSse?.call();
    setState(() {
      sessionId = id;
      sessionName = name;
      items.clear();
      status = '';
      busy = false;
      connected = false;
      seenOpen = false;
    });
    try {
      final r = await api!.get('/api/sessions/$id/messages');
      setState(() => _loadHistory(r['messages'] as List));
      _scrollDown();
    } catch (_) {}
    _subscribeSse();
    _restoreDraft();
    try {
      final r = await api!.get('/api/sessions/$id/model');
      if (mounted && r['id'] != null) setState(() => curModel = r['id'] as String);
    } catch (_) {}
    try {
      final r = await api!.get('/api/sessions/$id/thinking');
      if (mounted) {
        setState(() {
          curThink = (r['level'] ?? '') as String;
          thinkLevels = ((r['levels'] ?? []) as List).cast<String>();
        });
      }
    } catch (_) {}
  }

  void _subscribeSse() {
    final e = api!.events(sessionId!);
    cancelSse = e.cancel;
    sseSub = e.events.listen(_onEvent, onError: _onSseDown, onDone: () => _onSseDown(StateError('连接关闭')));
  }

  void _onSseDown(Object err) {
    if (sessionId == null || !mounted) return;
    if (!connected && rTimer != null) return; // 已在重连排队
    ErrorLog.add('SSE 断开: $err');
    setState(() => connected = false);
    final d = [2, 3, 5, 8, 13, 21, 30][rTries < 6 ? rTries : 6];
    rTimer = Timer(Duration(seconds: d), () async {
      rTimer = null;
      // 连不上但服务端可达:多为服务重启丢了内存会话 → 按文件找回
      if (rTries >= 2 && await _tryRevive()) return;
      rTries++;
      _reconnect();
    });
  }

  Future<bool> _tryRevive() async {
    try {
      final r = await api!.get('/api/sessions', {'cwd': settings.cwd});
      Map<String, dynamic>? hit;
      for (final s in ((r['sessions'] ?? []) as List).cast<Map<String, dynamic>>()) {
        if (s['id'] == sessionId) {
          hit = s;
          break;
        }
      }
      if (hit == null) {
        _error('服务端已重启且找不到当前会话，请开新会话');
        if (!mounted) return true;
        setState(() {
          sessionId = null;
          sessionName = '新会话';
          connected = false;
          busy = false;
          items.clear();
        });
        return true;
      }
      final nr = await api!.post('/api/sessions', {'cwd': settings.cwd, 'path': hit['path']});
      ErrorLog.add('服务端重启，已按文件恢复会话');
      await _useSession(nr['id'] as String, sessionName);
      return true;
    } catch (_) {
      return false; // 服务端仍不可达，继续退避重连
    }
  }

  void _reconnect() {
    if (sessionId == null || connected || !mounted) return;
    sseSub?.cancel();
    cancelSse?.call();
    _subscribeSse();
  }

  /// 重连成功后拉快照对齐:错过的事件(增量/工具/完成)以服务端消息为准
  Future<void> _reconcile() async {
    try {
      final r = await api!.get('/api/sessions/$sessionId/messages');
      if (!mounted) return;
      setState(() {
        items.clear();
        _loadHistory(r['messages'] as List);
      });
      _scrollDown();
    } catch (_) {}
  }

  void _onEvent(Map<String, dynamic> ev) {
    final t = ev['t'] as String;
    if (t == '_open') {
      final wasDown = !connected && seenOpen;
      setState(() {
        connected = true;
        rTries = 0;
        rTimer?.cancel();
        rTimer = null;
        if (wasDown) status = '';
      });
      if (wasDown) {
        ErrorLog.add('已重连');
        _reconcile();
      }
      seenOpen = true;
      return;
    }
    if (t == 'hello') {
      // 重连时服务端告知任务仍在跑 → 按钮切为可终止态
      if (ev['busy'] == true) setState(() => busy = true);
    } else if (t == 'model') {
      setState(() => curModel = ev['id'] as String);
    } else if (t == 'thinking') {
      // 服务端用同一事件名发 {level,levels} 与 {text} 两种载荷,按字段区分
      if (ev.containsKey('level')) {
        setState(() {
          curThink = (ev['level'] ?? '') as String;
          final lv = (ev['levels'] ?? []) as List;
          if (lv.isNotEmpty) thinkLevels = lv.cast<String>();
        });
      } else {
        setState(() {
          _streamMsg().thinking += ev['text'] as String;
          status = '思考中…';
        });
      }
    } else if (t == 'delta') {
      setState(() {
        _streamMsg().text += ev['text'] as String;
        status = '';
      });
      _scrollDown();
    } else if (t == 'tool_begin') {
      setState(() {
        _streamMsg().tools.add(ToolItem(id: ev['id'] as String, title: (ev['title'] ?? '') as String));
        status = '工具: ${ev['title']}';
      });
      _scrollDown();
    } else if (t == 'tool_end') {
      setState(() {
        _findTool(ev['id'] as String)?.running = false;
        status = '';
      });
    } else if (t == 'assistant') {
      final m = ev['message'] as Map<String, dynamic>;
      setState(() {
        final text = (m['text'] ?? '') as String;
        final thinking = (m['thinking'] ?? '') as String;
        AssistantMsg? cur;
        if (items.isNotEmpty && items.last is AssistantMsg && (items.last as AssistantMsg).streaming) {
          cur = items.last as AssistantMsg;
        }
        AssistantMsg a;
        if (cur != null) {
          a = cur;
        } else {
          a = AssistantMsg(ts: DateTime.now().millisecondsSinceEpoch);
          items.add(a);
        }
        a
          ..text = text
          ..thinking = thinking
          ..usage = (ev['usage'] ?? m['usage']) as Map<String, dynamic>?
          ..streaming = false;
        final sr = (m['stopReason'] ?? '') as String;
        if (sr == 'aborted') a.stopNote = '已中止';
        if (sr == 'length') a.stopNote = '达到长度上限';
        if ((m['errorMessage'] ?? '') != '') a.stopNote = (m['errorMessage'] as String);
        // tool calls from the final message (dedupe vs toolcall_end events)
        for (final tc in ((m['toolCalls'] ?? []) as List)) {
          final c = tc as Map<String, dynamic>;
          if (_findTool(c['id'] as String) == null) {
            a.tools.add(ToolItem(id: c['id'] as String, name: c['name'] as String, preview: (c['preview'] ?? '') as String));
          }
        }
        // drop only if the turn carries nothing at all (no dot)
        if (a.text.isEmpty && a.thinking.isEmpty && a.stopNote.isEmpty && a.tools.isEmpty) items.remove(a);
      });
      _scrollDown();
    } else if (t == 'toolResult') {
      final m = ev['message'] as Map<String, dynamic>;
      setState(() {
        var tool = _findTool(m['toolCallId'] as String);
        if (tool == null) {
          tool = ToolItem(id: m['toolCallId'] as String, name: (m['toolName'] ?? '') as String);
          final AssistantMsg host;
          if (items.isNotEmpty && items.last is AssistantMsg) {
            host = items.last as AssistantMsg;
          } else {
            host = AssistantMsg()..streaming = false;
            items.add(host);
          }
          host.tools.add(tool);
        }
        tool
          ..result = (m['text'] ?? '') as String
          ..isError = m['isError'] == true
          ..running = false;
      });
      _scrollDown();
    } else if (t == 'done') {
      setState(() {
        busy = false;
        status = '';
        for (final it in items) {
          if (it is AssistantMsg) {
            for (final t2 in it.tools) {
              t2.running = false;
            }
            if (it.streaming) {
              it.streaming = false;
              if (it.text.isEmpty && it.thinking.isEmpty && it.tools.isEmpty) it.stopNote = '已中止';
            }
          }
        }
        // drop assistant turns that carry nothing at all (no dot)
        items.removeWhere((it) => it is AssistantMsg && it.text.isEmpty && it.thinking.isEmpty && it.stopNote.isEmpty && it.tools.isEmpty);
      });
      _notifyIfHidden('${sessionName == '新会话' ? '任务' : sessionName} · 回复完成');
    } else if (t == 'error') {
      setState(() {
        busy = false;
        status = '';
        items.add(ErrorMsg('${ev['message']}'));
      });
      _notifyIfHidden('${sessionName} · 出错');
    }
  }

  Future<void> _openLink(String? href) async {
    if (href == null) return;
    final u = Uri.tryParse(href);
    if (u == null || !u.hasScheme || !await canLaunchUrl(u)) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('无法打开链接: $href')));
      return;
    }
    await launchUrl(u, mode: LaunchMode.externalApplication);
  }

  void _error(String text) {
    ErrorLog.add(text);
    setState(() {
      busy = false;
      status = '';
      items.add(ErrorMsg(text));
    });
  }

  // ---- sending ----

  Future<void> _send() async {
    final text = input.text.trim();
    final imgs = List<PendingImage>.of(pendingImages);
    if ((text.isEmpty && imgs.isEmpty) || busy) return;
    if (api == null) return _openSettings();
    final full = imgs.isEmpty ? text : '$text${text.isEmpty ? '' : '\n'}${imgs.map((p) => p.serverPath).join('\n')}';
    // SSE 已断时先试探重连(HTTP 可能仍通,POST 会成功,流靠重连补回)
    if (sessionId != null && !connected) {
      rTimer?.cancel();
      rTimer = null;
      _reconnect();
    }
    input.clear();
    // 发出即清草稿
    unawaited(SharedPreferences.getInstance().then((p) => p.remove('draft.${sessionId ?? 'new'}')));
    setState(() {
      pendingImages.clear();
      items.add(UserMsg(full, ts: DateTime.now().millisecondsSinceEpoch));
      busy = true;
      status = '思考中…';
    });
    _scrollDown();
    try {
      if (sessionId == null) {
        final r = await api!.post('/api/sessions', {'cwd': settings.cwd});
        await _useSession(r['id'] as String, text.length > 20 ? '${text.substring(0, 20)}…' : text);
        if (pendingModel != null) {
          final pm = pendingModel;
          pendingModel = null;
          try {
            await api!.post('/api/sessions/$sessionId/model', {'id': pm});
            if (mounted) setState(() => curModel = pm);
          } catch (_) {}
        }
        if (pendingThink != null) {
          final pt = pendingThink;
          pendingThink = null;
          try {
            await api!.post('/api/sessions/$sessionId/thinking', {'level': pt});
          } catch (_) {}
        }
        // re-add user msg since _useSession cleared msgs (history is empty on server too)
        setState(() => items.add(UserMsg(full, ts: DateTime.now().millisecondsSinceEpoch)));
      }
      await api!.post('/api/sessions/$sessionId/message', {'text': full});
    } catch (e) {
      _error('$e');
    }
  }

  Future<void> _stop() async {
    try {
      await api!.post('/api/sessions/$sessionId/abort');
    } catch (_) {}
  }

  // 拍照/选图 → 上传到服务器临时目录 → 缩略图挂在输入框上方,发送时路径随消息带给 AI
  Future<void> _attach() async {
    if (api == null) return _openSettings();
    final src = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.photo_outlined),
            title: const Text('相册'),
            onTap: () => Navigator.pop(ctx, ImageSource.gallery),
          ),
          ListTile(
            leading: const Icon(Icons.photo_camera_outlined),
            title: const Text('拍照'),
            onTap: () => Navigator.pop(ctx, ImageSource.camera),
          ),
        ]),
      ),
    );
    if (src == null) return;
    try {
      final f = await ImagePicker().pickImage(source: src, maxWidth: 2048, imageQuality: 85);
      if (f == null) return;
      setState(() => status = '上传图片…');
      final bytes = await f.readAsBytes();
      final p = await api!.upload(f.name, bytes);
      setState(() {
        status = '';
        pendingImages.add(PendingImage(p, bytes));
      });
    } catch (e) {
      _error('上传失败: $e');
    }
  }

  // ---- UI ----

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      decoration: const BoxDecoration(gradient: T.bgGradient),
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          scrolledUnderElevation: 0,
          title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(mainAxisSize: MainAxisSize.min, children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: busy ? cs.primary : (sessionId != null ? (!connected ? cs.error : T.success) : T.offline),
                  boxShadow: [
                    BoxShadow(
                        color: (busy ? cs.primary : sessionId != null ? (!connected ? cs.error : T.success) : T.offline)
                            .withValues(alpha: busy ? 0.6 : 0.5),
                        blurRadius: 6)
                  ],
                ),
              ),
              const SizedBox(width: 8),
              // 状态点在 ShaderMask 外,否则被渐变遮罩染色、红/绿失效
              Expanded(
                child: ShaderMask(
                  blendMode: BlendMode.srcIn,
                  shaderCallback: (r) => T.brandGradient.createShader(r),
                  child: Text(sessionName, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, letterSpacing: 0.5)),
                ),
              ),
            ]),
            if (!connected && sessionId != null)
              Text('连接断开·重连中…', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: cs.error))
            else if (status.isNotEmpty)
              Text(status, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
          ]),
          actions: [
            IconButton(icon: const Icon(Icons.add_comment_outlined), tooltip: '新会话', onPressed: _newSession),
            IconButton(icon: const Icon(Icons.history), tooltip: '历史会话', onPressed: _openSessions),
            IconButton(icon: const Icon(Icons.settings_outlined), tooltip: '设置', onPressed: _openSettings),
          ],
        ),
        body: Column(children: [
          Expanded(
            child: Stack(children: [
              if (items.isEmpty) _emptyState() else _list(),
              if (!stick)
                Positioned(
                  right: 14,
                  bottom: 12,
                  child: FloatingActionButton.small(
                    backgroundColor: cs.surfaceContainerHigh,
                    foregroundColor: cs.onSurface,
                    onPressed: () => scroll.animateTo(scroll.position.maxScrollExtent, duration: const Duration(milliseconds: 250), curve: Curves.easeOut),
                    child: const Icon(Icons.arrow_downward, size: 18),
                  ),
                ),
            ]),
          ),
          _modelPanel(),
          _inputBar(),
        ]),
      ),
    );
  }

  Widget _emptyState() {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 76,
            height: 76,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: T.logoGradient,
              boxShadow: [BoxShadow(color: cs.primary.withValues(alpha: 0.3), blurRadius: 28, spreadRadius: 2)],
            ),
            child: const Center(child: Text('π', style: TextStyle(fontSize: 40, color: T.textOnGradient, fontWeight: FontWeight.w700))),
          ),
          const SizedBox(height: 18),
          Text('PiBuddy', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, letterSpacing: 2, color: cs.onSurface)),
          const SizedBox(height: 6),
          Text('你的 AI 编程助手 · 连接 Pi 后端', style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
          const SizedBox(height: 26),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            alignment: WrapAlignment.center,
            children: [
              for (final p in const ['列出当前目录的文件', '用一句话介绍你自己', '帮我看看这个项目是做什么的'])
                InkWell(
                  borderRadius: BorderRadius.circular(T.rPanel),
                  onTap: () {
                    input.text = p;
                    _send();
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(T.rPanel),
                      border: Border.all(color: cs.outlineVariant, width: 0.5),
                    ),
                    child: Text(p, style: TextStyle(fontSize: 12.5, color: cs.onSurface, fontWeight: FontWeight.w500)),
                  ),
                ),
            ],
          ),
        ]),
      ),
    );
  }

  String _relTime(String iso) {
    final d = DateTime.tryParse(iso);
    if (d == null) return iso;
    final diff = DateTime.now().difference(d);
    if (diff.inMinutes < 1) return '刚刚';
    if (diff.inHours < 1) return '${diff.inMinutes} 分钟前';
    if (diff.inDays < 1) return '${diff.inHours} 小时前';
    if (diff.inDays < 30) return '${diff.inDays} 天前';
    return '${d.month}/${d.day}';
  }

  String _fmtTs(int? ts) {
    if (ts == null) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ts);
    final two = (int v) => v.toString().padLeft(2, '0');
    final now = DateTime.now();
    final sameDay = d.year == now.year && d.month == now.month && d.day == now.day;
    return sameDay ? '${two(d.hour)}:${two(d.minute)}' : '${d.month}/${d.day} ${two(d.hour)}:${two(d.minute)}';
  }

  String _fmtTok(int n) => n < 1000 ? '$n' : n < 1000000 ? '${(n / 1000).toStringAsFixed(n < 10000 ? 1 : 0)}k' : '${(n / 1000000).toStringAsFixed(1)}M';

  Map<String, dynamic>? _lastUsage() {
    for (final it in items.reversed) {
      if (it is AssistantMsg && it.usage != null && !it.streaming) return it.usage!;
    }
    return null;
  }

  /// 上下文表点击 → 用量明细(本轮 + 累计)
  Future<void> _ctxSheet() async {
    final cs = Theme.of(context).colorScheme;
    final win = modelCw[curModel];
    final last = _lastUsage();
    int turns = 0, tin = 0, tout = 0;
    for (final it in items) {
      if (it is AssistantMsg && it.usage != null && !it.streaming) {
        turns++;
        final u = it.usage!;
        tin += ((u['input'] ?? 0) as num).toInt() + ((u['cacheRead'] ?? 0) as num).toInt() + ((u['cacheWrite'] ?? 0) as num).toInt();
        tout += ((u['output'] ?? 0) as num).toInt();
      }
    }
    Widget row(String label, String v) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(children: [
        SizedBox(width: 88, child: Text(label, style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant))),
        Expanded(child: Text(v, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, fontFeatures: [FontFeature.tabularFigures()]))),
      ]),
    );
    await showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Token 用量', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: cs.onSurface)),
            const SizedBox(height: 8),
            if (win != null)
              Text('上下文窗口 ${_fmtTok(win)} · 已用 ${_fmtTok(_ctxUsed() ?? 0)}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            const Divider(height: 22),
            if (last == null)
              Text('当前模型未报告用量', style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant))
            else ...[
              Text('本轮', style: TextStyle(fontSize: 12, color: cs.primary, fontWeight: FontWeight.w600)),
              row('输入(含缓存)', _fmtTok(((last['input'] ?? 0) as num).toInt() + ((last['cacheRead'] ?? 0) as num).toInt() + ((last['cacheWrite'] ?? 0) as num).toInt())),
              row('其中缓存命中', _fmtTok(((last['cacheRead'] ?? 0) as num).toInt())),
              row('输出', _fmtTok(((last['output'] ?? 0) as num).toInt())),
              const SizedBox(height: 4),
              Text('累计 $turns 轮', style: TextStyle(fontSize: 12, color: cs.primary, fontWeight: FontWeight.w600)),
              row('输入合计', _fmtTok(tin)),
              row('输出合计', _fmtTok(tout)),
              row('总计', _fmtTok(tin + tout)),
            ],
          ]),
        ),
      ),
    );
  }

  /// 最近一轮 usage(下一轮输入≈input+cacheRead+cacheWrite+output)
  int? _ctxUsed() {
    for (final it in items.reversed) {
      if (it is AssistantMsg && it.usage != null && !it.streaming) {
        final u = it.usage!;
        return ((u['input'] ?? 0) as num).toInt() + ((u['cacheRead'] ?? 0) as num).toInt() + ((u['cacheWrite'] ?? 0) as num).toInt() + ((u['output'] ?? 0) as num).toInt();
      }
    }
    return null;
  }

  static const _thinkZh = {'off': '关', 'minimal': '极低', 'low': '低', 'medium': '中', 'high': '高', 'xhigh': '超高', 'max': '最高'};

  /// 输入栏旁的思考等级胶囊(点击开模型面板)
  Widget _thinkChipInline() {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(T.rChip),
      onTap: () {
        // 不主动收键盘:面板在输入栏上方,键盘不遮挡;收起会打断输入
        setState(() => panelOpen = !panelOpen);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: cs.surfaceContainerLow,
          borderRadius: BorderRadius.circular(T.rChip),
          border: Border.all(color: panelOpen ? cs.primary : cs.outlineVariant, width: 0.8),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.psychology_alt, size: 14, color: cs.secondary),
          const SizedBox(width: 3),
          Text('思:${_thinkZh[curThink] ?? curThink}', style: TextStyle(fontSize: 12, color: cs.onSurface, fontWeight: FontWeight.w500)),
        ]),
      ),
    );
  }

  void _copyText(String text) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已复制'), duration: Duration(milliseconds: 900)));
  }

  /// 长按用户气泡:复制 / 编辑重发
  void _userActions(UserMsg m) {
    final cs = Theme.of(context).colorScheme;
    showModalBottomSheet(
      context: context,
      backgroundColor: cs.surfaceContainerLow,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(T.rPanel))),
      builder: (bctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.copy),
            title: const Text('复制内容', style: TextStyle(fontSize: 14)),
            onTap: () {
              Navigator.pop(bctx);
              _copyText(m.text);
            },
          ),
          ListTile(
            leading: const Icon(Icons.edit_outlined),
            title: const Text('编辑重发(放回输入框)', style: TextStyle(fontSize: 14)),
            onTap: () {
              Navigator.pop(bctx);
              input.text = m.text;
              setState(() {});
            },
          ),
        ]),
      ),
    );
  }

  Widget _list() => ListView(
        controller: scroll,
        padding: const EdgeInsets.all(12),
        children: _blocks(),
      );

  /// Group items into render blocks: each user message opens a "run";
  /// everything between it and the run's final answer collapses into one strip.
  List<Widget> _blocks() {
    final out = <Widget>[];
    var run = <AssistantMsg>[];
    UserMsg? curUser;
    void flush() {
      if (run.isEmpty) return;
      final inter = run.length > 1 ? run.sublist(0, run.length - 1) : <AssistantMsg>[];
      final last = run.last;
      if (inter.isNotEmpty) {
        final th = inter.fold<int>(0, (s, a) => s + a.thinking.length);
        final nTools = inter.fold<int>(0, (s, a) => s + a.tools.length);
        final busyTools = inter.any((a) => a.tools.any((t) => t.running));
        out.add(_runStrip(curUser, turns: inter.length, thinkingChars: th, tools: nTools, busyTools: busyTools));
        if (curUser?.runOpen == true) out.addAll(inter.map(_assistantTurn));
      }
      out.add(_assistantTurn(last));
      run = [];
    }

    for (final it in items) {
      if (it is UserMsg) {
        flush();
        curUser = it;
        out.add(_userBubble(it));
      } else if (it is AssistantMsg) {
        run.add(it);
      } else if (it is ErrorMsg) {
        out.add(_errorBubble(it));
      }
    }
    flush();
    return out;
  }

  Widget _runStrip(UserMsg? user, {required int turns, required int thinkingChars, required int tools, required bool busyTools}) {
    final cs = Theme.of(context).colorScheme;
    final open = user?.runOpen == true;
    return Align(
      alignment: Alignment.centerLeft,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => setState(() => user?.runOpen = !open),
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(color: cs.surfaceContainerLow, borderRadius: BorderRadius.circular(T.rInner), border: Border.all(color: cs.outlineVariant, width: 0.5)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(open ? Icons.expand_less : Icons.expand_more, size: 16, color: cs.onSurfaceVariant),
            const SizedBox(width: 2),
            Text('中间过程 · ${turns}轮', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            const SizedBox(width: 10),
            if (thinkingChars > 0) ...[
              const Icon(Icons.psychology_alt, size: 13, color: T.thinking),
              const SizedBox(width: 3),
              Text('思考 ${_fmtNum(thinkingChars)}字', style: const TextStyle(fontSize: 12, color: T.thinking)),
              const SizedBox(width: 8),
            ],
            if (tools > 0) ...[
              const Icon(Icons.build_circle_outlined, size: 13, color: T.tool),
              const SizedBox(width: 3),
              Text('工具 ×$tools', style: const TextStyle(fontSize: 12, color: T.tool)),
            ],
            if (busyTools) ...[
              const SizedBox(width: 8),
              const SizedBox(width: 13, height: 13, child: CircularProgressIndicator(strokeWidth: 2)),
            ],
          ]),
        ),
      ),
    );
  }

  String _fmtNum(int n) => n >= 1000 ? '${(n / 1000).toStringAsFixed(1)}k' : '$n';

  // 独立成行的绝对路径且以图片扩展名结尾 → 视为上传图片,气泡内回显
  static final _imgPathRe = RegExp(r'^/\S+\.(?:jpe?g|png|gif|webp|bmp)$', caseSensitive: false);

  Widget _userBubble(UserMsg m) {
    final cs = Theme.of(context).colorScheme;
    final words = m.text.split(RegExp(r'\s+'));
    final imgs = words.where((w) => _imgPathRe.hasMatch(w)).toList();
    final rest = words.where((w) => !_imgPathRe.hasMatch(w)).join(' ').trim();
    final ts = _fmtTs(m.ts);
    return Align(
      alignment: Alignment.centerRight,
      child: Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
        GestureDetector(
          onLongPress: () => _userActions(m),
          child: Container(
            margin: const EdgeInsets.symmetric(vertical: 4),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width - 24),
            decoration: BoxDecoration(
              gradient: T.bubbleGradient,
              borderRadius: BorderRadius.circular(T.rBubble),
              boxShadow: [BoxShadow(color: cs.primary.withValues(alpha: 0.25), blurRadius: 12, offset: const Offset(0, 3))],
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
              for (final p in imgs)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: _RemoteImage(api, p, key: ValueKey(p)),
                ),
              if (rest.isNotEmpty)
                SelectableText(rest, style: const TextStyle(color: T.textOnGradient, fontSize: 15, height: 1.4)),
            ]),
          ),
        ),
        if (ts.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(right: 6, bottom: 2),
            child: Text(ts, style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant.withValues(alpha: 0.7))),
          ),
      ]),
    );
  }

  Widget _errorBubble(ErrorMsg m) {
    final cs = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width - 24),
        decoration: BoxDecoration(color: cs.error.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(T.rBubble)),
        child: Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.error_outline, color: cs.error, size: 18),
          const SizedBox(width: 8),
          Flexible(child: SelectableText(m.text, style: TextStyle(color: cs.error, fontSize: 14, height: 1.4))),
        ]),
      ),
    );
  }

  /// One assistant turn: collapsible meta (thinking + tool cards), then the text bubble.
  Widget _assistantTurn(AssistantMsg m) {
    final hasMeta = m.thinking.isNotEmpty || m.tools.isNotEmpty;
    final anyRunning = m.tools.any((t) => t.running);
    final cs = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width - 24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (hasMeta)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => setState(() => m.metaOpen = !m.metaOpen),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(color: cs.surfaceContainerLow, borderRadius: BorderRadius.circular(T.rInner), border: Border.all(color: cs.outlineVariant, width: 0.5)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(m.metaOpen ? Icons.expand_less : Icons.expand_more, size: 16, color: cs.onSurfaceVariant),
                    if (m.thinking.isNotEmpty) ...[
                      const Icon(Icons.psychology_alt, size: 14, color: T.thinking),
                      const SizedBox(width: 3),
                      Text('思考 ${m.thinking.length}字', style: const TextStyle(fontSize: 12, color: T.thinking)),
                      if (m.tools.isNotEmpty) const SizedBox(width: 10),
                    ],
                    if (m.tools.isNotEmpty) ...[
                      const Icon(Icons.build_circle_outlined, size: 14, color: T.tool),
                      const SizedBox(width: 3),
                      Text('工具 ×${m.tools.length}', style: const TextStyle(fontSize: 12, color: T.tool)),
                    ],
                    if (anyRunning) ...[
                      const SizedBox(width: 8),
                      const SizedBox(width: 13, height: 13, child: CircularProgressIndicator(strokeWidth: 2)),
                    ],
                  ]),
                ),
              ),
            ),
          if (hasMeta && m.metaOpen) ...[
            if (m.thinking.isNotEmpty)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 4),
                padding: const EdgeInsets.all(10),
                constraints: const BoxConstraints(maxHeight: 260),
                decoration: BoxDecoration(color: T.thinkingBg, borderRadius: BorderRadius.circular(T.rInner)),
                child: SingleChildScrollView(
                  child: SelectableText(m.thinking, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant, height: 1.4)),
                ),
              ),
            for (final t in m.tools) _toolCard(t),
          ],
          if (m.text.isNotEmpty || (!m.streaming && m.stopNote.isNotEmpty) || m.streaming)
            GestureDetector(
              onLongPress: () => m.text.isNotEmpty ? _copyText(m.text) : null,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(color: cs.surfaceContainerHighest, borderRadius: BorderRadius.circular(T.rBubble), border: Border.all(color: cs.outlineVariant, width: 0.5)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (m.text.isNotEmpty)
                  MarkdownBody(
                    data: m.text,
                    selectable: true,
                    onTapLink: (_, href, __) => _openLink(href),
                    builders: {'pre': _CodeBlockBuilder()},
                    styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
                      p: const TextStyle(fontSize: 15, height: 1.4),
                      a: TextStyle(color: cs.primary, decoration: TextDecoration.underline, decorationColor: cs.primary.withValues(alpha: 0.5)),
                      code: TextStyle(fontSize: 13, color: cs.primary, backgroundColor: cs.surfaceContainerLow),
                      codeblockPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      codeblockDecoration: BoxDecoration(color: cs.surfaceContainerLow, borderRadius: BorderRadius.circular(T.rCode)),
                      blockquoteDecoration: BoxDecoration(border: Border(left: BorderSide(color: cs.outlineVariant, width: 3))),
                      listBullet: const TextStyle(fontSize: 15, height: 1.4),
                      tableHead: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                      tableBody: const TextStyle(fontSize: 13),
                    ),
                  ),
                if (m.text.isEmpty && m.streaming)
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                    const SizedBox(width: 8),
                    Text(m.thinking.isNotEmpty || m.tools.isNotEmpty ? '处理中…' : '…', style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13)),
                  ]),
                if (m.stopNote.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text('⚠ ${m.stopNote}', style: const TextStyle(fontSize: 12, color: T.warn)),
                  ),
                if (!m.streaming && m.ts != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: Text(_fmtTs(m.ts), style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant.withValues(alpha: 0.7))),
                    ),
                  ),
              ]),
              ),
            ),
        ]),
      ),
    );
  }

  Widget _toolCard(ToolItem t) {
    final cs = Theme.of(context).colorScheme;
    final label = t.title.isNotEmpty ? t.title : (t.name.isNotEmpty ? t.name : t.id);
    final subtitle = t.title.isNotEmpty && t.name.isNotEmpty && !t.title.startsWith(t.name) ? t.name : (t.preview.isNotEmpty ? t.preview : '');
    Widget trailing;
    if (t.running) {
      trailing = const SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2));
    } else if (t.isError) {
      trailing = Icon(Icons.close, size: 16, color: cs.error);
    } else {
      trailing = const Icon(Icons.check, size: 16, color: T.ok);
    }
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width - 24),
        decoration: BoxDecoration(
          color: cs.surfaceContainerLow,
          borderRadius: BorderRadius.circular(T.rCard),
          border: Border.all(color: cs.outlineVariant, width: 0.5),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(T.rCard),
          onTap: () => setState(() => t.open = !t.open),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(Icons.build_circle_outlined, size: 16, color: t.isError ? cs.error : cs.tertiary),
                const SizedBox(width: 8),
                Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500))),
                Icon(t.open ? Icons.expand_less : Icons.expand_more, size: 16, color: cs.onSurfaceVariant),
                const SizedBox(width: 6),
                trailing,
              ]),
              if (subtitle.isNotEmpty && t.open)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(subtitle, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant), maxLines: 3, overflow: TextOverflow.ellipsis),
                ),
              if (t.result.isNotEmpty && t.open)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(top: 6),
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(color: T.codeBg, borderRadius: BorderRadius.circular(T.rCode)),
                  child: SelectableText(
                    t.result,
                    style: TextStyle(fontSize: 11, height: 1.35, color: t.isError ? cs.error : cs.onSurfaceVariant, fontFamily: 'monospace'),
                  ),
                ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _modelPanel() => AnimatedSize(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        alignment: Alignment.bottomCenter,
        child: panelOpen ? _modelPanelBody() : const SizedBox(width: double.infinity),
      );

  Widget _modelPanelBody() {
    final cs = Theme.of(context).colorScheme;
    final sel = curModel ?? pendingModel;
    final selName = models.where((m) => m['id'] == sel).map((m) => m['name']).followedBy([sel ?? '']).first ?? '';
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(T.rPanel),
        border: Border.all(color: cs.outlineVariant, width: 0.5),
      ),
      constraints: const BoxConstraints(maxHeight: 264),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(child: Container(width: 36, height: 4, margin: const EdgeInsets.only(bottom: 10), decoration: BoxDecoration(color: cs.surfaceContainerHighest, borderRadius: BorderRadius.circular(2)))),
          Row(children: [
            Icon(Icons.auto_awesome, size: 14, color: cs.primary),
            const SizedBox(width: 6),
            const Text('切换模型', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
            const Spacer(),
            Flexible(child: Text(selName, textAlign: TextAlign.right, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: cs.tertiary))),
          ]),
          const SizedBox(height: 10),
          Flexible(
            child: SingleChildScrollView(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [for (final m in models) _modelChip(m, m['id'] == sel)],
                ),
                if (thinkLevels.length > 1) ...[
                  const SizedBox(height: 12),
                  Row(children: [
                    Icon(Icons.psychology_alt, size: 14, color: cs.secondary),
                    const SizedBox(width: 6),
                    const Text('思考等级', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                    const Spacer(),
                    Flexible(
                        child: Text('当前: ${curThink ?? pendingThink ?? 'medium'}',
                            textAlign: TextAlign.right,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant))),
                  ]),
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final lv in thinkLevels)
                      _thinkChip(lv, lv == (curThink ?? pendingThink) || (curThink == null && pendingThink == null && lv == 'medium')),
                  ]),
                ],
              ]),
            ),
          ),
        ],
      ),
    );
  }

  Widget _modelChip(Map<String, String> m, bool on) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(T.rChip),
      onTap: () => _pickModel(m['id']!),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: on ? cs.primary.withValues(alpha: 0.14) : cs.surfaceContainer,
          borderRadius: BorderRadius.circular(T.rChip),
          border: Border.all(color: on ? cs.primary : cs.outlineVariant, width: on ? 1.2 : 0.5),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(m['name']!.isEmpty ? m['id']! : m['name']!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: on ? cs.tertiary : cs.onSurface, fontWeight: on ? FontWeight.w600 : FontWeight.w400)),
          if (m['provider']!.isNotEmpty) ...[
            const SizedBox(width: 6),
            Text(m['provider']!, style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant)),
          ],
        ]),
      ),
    );
  }

  Widget _thinkChip(String level, bool on) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(T.rChip),
      onTap: () => _pickThink(level),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: on ? cs.secondary.withValues(alpha: 0.16) : cs.surfaceContainer,
          borderRadius: BorderRadius.circular(T.rChip),
          border: Border.all(color: on ? cs.secondary : cs.outlineVariant, width: on ? 1.2 : 0.5),
        ),
        child: Text(level,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12.5, color: on ? T.accentPurpleLight : cs.onSurface, fontWeight: on ? FontWeight.w600 : FontWeight.w400)),
      ),
    );
  }

  Future<void> _pickModel(String id) async {
    if (sessionId == null) {
      setState(() => pendingModel = id);
      return;
    }
    try {
      await api!.post('/api/sessions/$sessionId/model', {'id': id});
      if (mounted) setState(() => curModel = id);
      final r = await api!.get('/api/sessions/$sessionId/thinking'); // levels differ per model
      if (mounted) {
        setState(() {
          curThink = (r['level'] ?? '') as String;
          thinkLevels = ((r['levels'] ?? []) as List).cast<String>();
        });
      }
    } catch (e) {
      _error('切换失败: $e');
    }
  }

  Future<void> _pickThink(String level) async {
    if (sessionId == null) {
      setState(() => pendingThink = level);
      return;
    }
    try {
      final r = await api!.post('/api/sessions/$sessionId/thinking', {'level': level});
      if (mounted) setState(() => curThink = (r['level'] ?? level) as String); // server may clamp
    } catch (e) {
      _error('切换失败: $e');
    }
  }

  Widget _inputBar() {
    final cs = Theme.of(context).colorScheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (pendingImages.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 2, 2, 4),
              child: SizedBox(
                height: 66,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: pendingImages.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 10),
                  itemBuilder: (_, i) {
                    final img = pendingImages[i];
                    return Stack(
                      clipBehavior: Clip.none,
                      children: [
                        GestureDetector(
                          onTap: () => showImageViewer(context, Image.memory(img.thumb, fit: BoxFit.contain)),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(T.rInner),
                            child: Image.memory(img.thumb, width: 66, height: 66, fit: BoxFit.cover, gaplessPlayback: true),
                          ),
                        ),
                        Positioned(
                          top: -7,
                          right: -7,
                          child: GestureDetector(
                            onTap: () => setState(() => pendingImages.removeAt(i)),
                            child: Container(
                              padding: const EdgeInsets.all(3),
                              decoration: BoxDecoration(color: cs.surfaceContainerHighest, shape: BoxShape.circle, border: Border.all(color: cs.outlineVariant)),
                              child: Icon(Icons.close, size: 12, color: cs.onSurface),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          // 功能按钮放在输入框上方,给输入框腾出整行宽度
          Row(children: [
            IconButton(
              tooltip: '图片',
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints(minWidth: 36, minHeight: 34),
              icon: Icon(Icons.add_photo_alternate_outlined, color: cs.tertiary, size: 21),
              onPressed: _attach,
            ),
            const SizedBox(width: 4),
            // 常驻显示当前模型名,免开面板
            InkWell(
              borderRadius: BorderRadius.circular(T.rChip),
              onTap: () {
                // 不主动收键盘:面板在输入栏上方,键盘不遮挡;收起会打断输入
                setState(() => panelOpen = !panelOpen);
                if (panelOpen && models.isEmpty) _loadModels();
              },
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(T.rChip),
                  border: Border.all(color: panelOpen ? cs.primary : cs.outlineVariant, width: 0.8),
                ),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(panelOpen ? Icons.keyboard_arrow_down : Icons.auto_awesome, size: 14, color: cs.primary),
                  const SizedBox(width: 3),
                  Text(
                    (sessionId != null || pendingModel != null ? (curModel ?? pendingModel) : null)?.split('/').last ?? '模型',
                    style: TextStyle(fontSize: 12, color: cs.onSurface, fontWeight: FontWeight.w500),
                  ),
                ]),
              ),
            ),
            // 常驻显示思考等级(仅多档模型)
            if (thinkLevels.length > 1 && curThink != null)
              Padding(
                padding: const EdgeInsets.only(left: 4),
                child: _thinkChipInline(),
              ),
            // 上下文占用:used/window + 迷你进度条
            if (sessionId != null) ...[
              const Spacer(),
              Builder(builder: (_) {
                final used = _ctxUsed();
                if (used == null) return const SizedBox.shrink();
                final win = modelCw[curModel];
                final ratio = (win != null && win > 0) ? (used / win).clamp(0.0, 1.0) : null;
                final col = ratio == null ? cs.onSurfaceVariant : ratio > 0.9 ? cs.error : ratio > 0.7 ? T.warn : cs.onSurfaceVariant;
                return InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: _ctxSheet,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Text(
                        win != null ? '${_fmtTok(used)}/${_fmtTok(win)}' : _fmtTok(used),
                        style: TextStyle(fontSize: 10.5, color: col, fontFeatures: [FontFeature.tabularFigures()]),
                      ),
                      if (ratio != null) ...[
                        const SizedBox(width: 5),
                        SizedBox(
                          width: 38,
                          height: 3,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(2),
                            child: LinearProgressIndicator(value: ratio, minHeight: 3, backgroundColor: cs.surfaceContainerHighest, valueColor: AlwaysStoppedAnimation(col)),
                          ),
                        ),
                      ],
                    ]),
                  ),
                );
              }),
            ],
          ]),
          Row(children: [
          Expanded(
            child: TextField(
              controller: input,
              minLines: 1,
              maxLines: 5,
              onSubmitted: (_) => _send(),
              decoration: InputDecoration(
                hintText: sessionId == null ? '连接服务器后开始对话…' : '输入消息',
                filled: true,
                fillColor: cs.surfaceContainerLow,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(T.rSheet), borderSide: BorderSide(color: cs.outlineVariant)),
                enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(T.rSheet), borderSide: BorderSide(color: cs.outlineVariant)),
                focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(T.rSheet), borderSide: BorderSide(color: cs.primary, width: 1.2)),
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
              ),
            ),
          ),
          const SizedBox(width: 8),
          busy
              ? IconButton.filled(icon: const Icon(Icons.stop), onPressed: _stop)
              : Container(
                  decoration: BoxDecoration(
                    gradient: T.bubbleGradient,
                    shape: BoxShape.circle,
                    boxShadow: [BoxShadow(color: cs.primary.withValues(alpha: 0.35), blurRadius: 10, offset: const Offset(0, 2))],
                  ),
                  child: IconButton(icon: const Icon(Icons.arrow_upward, color: T.textOnGradient), onPressed: _send),
                ),
          ]),
        ]),
      ),
    );
  }

  Future<void> _openSessions() async {
    if (api == null) return;
    try {
      final r = await api!.get('/api/sessions', {'cwd': settings.cwd});
      final list = (r['sessions'] as List)
          .map((s) => SessionInfo(
                s['id'] as String,
                s['name'] as String,
                s['path'] as String,
                s['modified'] as String,
                (s['messageCount'] ?? 0) as int,
              ))
          .toList();
      if (!mounted) return;
      var sessions = list; // 可变副本：删除后就地移除
      await showModalBottomSheet(
        context: context,
        backgroundColor: Theme.of(context).colorScheme.surfaceContainerLow,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(T.rSheet))),
        builder: (_) => StatefulBuilder(
          builder: (context, setSheet) => SafeArea(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 16),
              children: [
                const Padding(
                  padding: EdgeInsets.all(10),
                  child: Text('历史会话', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                ),
                ...sessions.map((s) {
                final cur = s.id == sessionId;
                final cs = Theme.of(context).colorScheme;
                return Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(T.rBubble),
                    border: Border.all(color: cur ? cs.primary : cs.outlineVariant, width: cur ? 1.2 : 0.5),
                  ),
                  child: ListTile(
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(T.rBubble)),
                    leading: CircleAvatar(
                      radius: 17,
                      backgroundColor: cs.surfaceContainerHigh,
                      child: Icon(cur ? Icons.chat_bubble : Icons.chat_bubble_outline, size: 17, color: cs.tertiary),
                    ),
                    title: Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, fontWeight: cur ? FontWeight.w600 : FontWeight.w500)),
                    subtitle: Text('${_relTime(s.modified)} · ${s.messageCount}条', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (cur) Text('当前', style: TextStyle(fontSize: 11, color: cs.primary)),
                        IconButton(
                          icon: Icon(Icons.delete_outline, size: 18, color: cs.onSurfaceVariant),
                          tooltip: '删除',
                          onPressed: () async {
                            final ok = await showDialog<bool>(
                              context: context,
                              builder: (dctx) => AlertDialog(
                                title: const Text('删除会话', style: TextStyle(fontSize: 16)),
                                content: Text('删除「${s.name}」？聊天记录文件将被删除，不可恢复。', style: const TextStyle(fontSize: 13)),
                                actions: [
                                  TextButton(onPressed: () => Navigator.pop(dctx, false), child: const Text('取消')),
                                  FilledButton(
                                    style: FilledButton.styleFrom(backgroundColor: cs.errorContainer, foregroundColor: cs.onErrorContainer),
                                    onPressed: () => Navigator.pop(dctx, true),
                                    child: const Text('删除'),
                                  ),
                                ],
                              ),
                            );
                            if (ok != true) return;
                            try {
                              await api!.delete('/api/sessions/${s.id}?file=1&cwd=${Uri.encodeComponent(settings.cwd)}');
                              ErrorLog.add('已删除会话: ${s.name}');
                              setSheet(() => sessions.remove(s));
                              if (cur && mounted) {
                                setState(() {
                                  sessionId = null;
                                  sessionName = '新会话';
                                  connected = false;
                                  busy = false;
                                  items.clear();
                                });
                                Navigator.pop(context);
                              }
                            } catch (e) {
                              _error('删除会话失败: $e');
                            }
                          },
                        ),
                      ],
                    ),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                    onTap: () async {
                      Navigator.pop(context);
                      try {
                        final r = await api!.post('/api/sessions', {'cwd': settings.cwd, 'path': s.path});
                        await _useSession(r['id'] as String, s.name);
                      } catch (e) {
                        _error('$e');
                      }
                    },
                  ),
                );
              }),
            ],
          ),
        ),
        ),
      );
    } catch (e) {
      _error('获取会话列表失败: $e');
    }
  }
}

// ---------------- settings screen ----------------

// ---------------- remote image bubble ----------------

/// 从服务端 /api/file 拉取上传的图片并显示;失败时退回显示路径文本
/// (如 48h 后被清理或服务端换了环境)。
// ---------------- 全屏看图 ----------------

/// 黑底全屏看图:捏合缩放/双指平移,点遮罩或右上角关闭
void showImageViewer(BuildContext context, Widget image) {
  showDialog(context: context, barrierColor: Colors.black87, builder: (_) => _ImageViewer(image: image));
}

class _ImageViewer extends StatelessWidget {
  final Widget image;
  const _ImageViewer({required this.image});

  @override
  Widget build(BuildContext context) {
    return Dialog(
      insetPadding: EdgeInsets.zero,
      backgroundColor: Colors.transparent,
      child: Stack(children: [
        InteractiveViewer(maxScale: 6, minScale: 0.5, child: Center(child: SizedBox(width: double.infinity, height: double.infinity, child: image))),
        Positioned(
          top: 40,
          right: 16,
          child: IconButton.filledTonal(
            style: IconButton.styleFrom(backgroundColor: Colors.black54),
            icon: const Icon(Icons.close, color: Colors.white),
            onPressed: () => Navigator.pop(context),
          ),
        ),
      ]),
    );
  }
}

class _RemoteImage extends StatefulWidget {
  final Api? api;
  final String path;
  const _RemoteImage(this.api, this.path, {super.key});

  @override
  State<_RemoteImage> createState() => _RemoteImageState();
}

class _RemoteImageState extends State<_RemoteImage> {
  Uint8List? _bytes;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final api = widget.api;
    if (api == null) return _fail();
    try {
      final b = await api.getFile(widget.path);
      if (mounted) setState(() => _bytes = b);
    } catch (_) {
      _fail();
    }
  }

  void _fail() {
    if (mounted) setState(() => _failed = true);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (_failed) {
      return SelectableText(widget.path, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant));
    }
    if (_bytes == null) {
      return Container(
        width: 140,
        height: 100,
        decoration: BoxDecoration(color: cs.surfaceContainerHigh.withValues(alpha: 0.4), borderRadius: BorderRadius.circular(10)),
        child: const Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
      );
    }
    return GestureDetector(
      onTap: () => showImageViewer(context, Image.memory(_bytes!, fit: BoxFit.contain)),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 260, maxHeight: 300),
          child: Image.memory(_bytes!, fit: BoxFit.contain),
        ),
      ),
    );
  }
}

// ---------------- markdown code block with copy ----------------

class _CodeBlockBuilder extends MarkdownElementBuilder {
  @override
  bool isBlockElement() => true;

  @override
  Widget? visitElementAfterWithContext(BuildContext context, md.Element element, TextStyle? preferredStyle, TextStyle? parentStyle) {
    return _CodeBlockView(element.textContent);
  }
}

class _CodeBlockView extends StatefulWidget {
  final String code;
  const _CodeBlockView(this.code);

  @override
  State<_CodeBlockView> createState() => _CodeBlockViewState();
}

class _CodeBlockViewState extends State<_CodeBlockView> {
  bool _copied = false;
  Timer? _reset;

  @override
  void dispose() {
    _reset?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Stack(children: [
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: SelectableText(widget.code,
            style: TextStyle(fontSize: 13, height: 1.4, color: cs.onSurface, fontFamily: 'monospace')),
      ),
      Positioned(
        top: 4,
        right: 4,
        child: IconButton(
          tooltip: '复制代码',
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
          icon: Icon(_copied ? Icons.check : Icons.copy, size: 14, color: _copied ? T.success : cs.onSurfaceVariant),
          onPressed: () {
            Clipboard.setData(ClipboardData(text: widget.code));
            _reset?.cancel();
            setState(() => _copied = true);
            _reset = Timer(const Duration(milliseconds: 1200), () {
              if (mounted) setState(() => _copied = false);
            });
          },
        ),
      ),
    ]);
  }
}

class SettingsScreen extends StatefulWidget {
  final Settings settings;
  const SettingsScreen({super.key, required this.settings});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final url = TextEditingController(text: widget.settings.serverUrl);
  late final token = TextEditingController(text: widget.settings.token);
  late final cwd = TextEditingController(text: widget.settings.cwd);
  String probe = '';

  @override
  void dispose() {
    url.dispose();
    token.dispose();
    cwd.dispose();
    super.dispose();
  }

  Future<void> _test() async {
    setState(() => probe = '测试中…');
    final s = Settings(serverUrl: url.text.trim(), token: token.text.trim());
    try {
      await Api(s).get('/api/health');
      setState(() => probe = '✅ 连接成功');
    } catch (e) {
      setState(() => probe = '❌ $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        TextField(controller: url, decoration: const InputDecoration(labelText: '服务器地址', hintText: 'http://192.168.1.5:8788', border: OutlineInputBorder())),
        const SizedBox(height: 12),
        TextField(controller: token, decoration: const InputDecoration(labelText: '访问令牌 (Token)', border: OutlineInputBorder())),
        const SizedBox(height: 12),
        TextField(
          controller: cwd,
          decoration: InputDecoration(
            labelText: '服务器上的工作目录',
            hintText: '/home/user/project',
            border: const OutlineInputBorder(),
            suffixIcon: IconButton(
              tooltip: '浏览目录',
              icon: const Icon(Icons.folder_open),
              onPressed: () async {
                final picked = await Navigator.push<String>(context, MaterialPageRoute(builder: (_) => CwdPicker(settings: widget.settings, initial: cwd.text.trim())));
                if (picked != null) cwd.text = picked;
              },
            ),
          ),
        ),
        const SizedBox(height: 20),
        FilledButton(
          onPressed: () {
            widget.settings
              ..serverUrl = url.text.trim()
              ..token = token.text.trim()
              ..cwd = cwd.text.trim();
            Navigator.pop(context);
          },
          child: const Text('保存'),
        ),
        const SizedBox(height: 12),
        OutlinedButton(onPressed: _test, child: const Text('测试连接')),
        const SizedBox(height: 12),
        OutlinedButton(
          onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const LogScreen())),
          child: const Text('错误日志'),
        ),
        if (probe.isNotEmpty)
          Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(probe, style: TextStyle(fontSize: 13, color: probe.startsWith('✅') ? T.success : probe.startsWith('❌') ? Theme.of(context).colorScheme.error : null))),
        Padding(
            padding: const EdgeInsets.only(top: 24),
            child: Text('服务端启动: pibuddy/server 目录运行 npm start', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 12))),
      ]),
    );
  }
}

// ---------------- 服务器目录选择器 ----------------

/// 浏览服务端目录选 cwd:逐级进入,底部确认使用
/// shortcut: 只列目录不列文件;目录可能很大,一次性 readdir 够快(本地盘)
class CwdPicker extends StatefulWidget {
  final Settings settings;
  final String initial;
  const CwdPicker({super.key, required this.settings, required this.initial});

  @override
  State<CwdPicker> createState() => _CwdPickerState();
}

class _CwdPickerState extends State<CwdPicker> {
  late String cur = widget.initial;
  List<String>? dirs;
  String? parent;
  String? err;
  String selected = '';

  @override
  void initState() {
    super.initState();
    _load(cur);
  }

  Future<void> _load(String p) async {
    setState(() {
      dirs = null;
      err = null;
      cur = p;
    });
    final api = Api(widget.settings);
    try {
      final r = await api.get('/api/fs', {'path': p});
      if (!mounted) return;
      setState(() {
        dirs = ((r['dirs'] ?? []) as List).cast<String>();
        parent = r['parent'] as String?;
        if (selected.isEmpty) selected = cur;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => err = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('选择工作目录'),
        actions: [
          IconButton(
            tooltip: '根目录',
            icon: const Icon(Icons.home_outlined),
            onPressed: () => _load('/'),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(children: [
        // 面包屑:当前路径 + 返回上级
        Material(
          color: cs.surfaceContainerLow,
          child: InkWell(
            onTap: parent != null ? () => _load(parent!) : null,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
              child: Row(children: [
                Icon(parent != null ? Icons.arrow_upward : Icons.folder, size: 16, color: parent != null ? cs.primary : cs.onSurfaceVariant),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    cur,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: cs.onSurface, fontFeatures: [FontFeature.tabularFigures()]),
                  ),
                ),
                if (parent != null) Text('上一级', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
              ]),
            ),
          ),
        ),
        Expanded(
          child: err != null
              ? _placeholder(Icons.error_outline, '无法读取:$err')
              : dirs == null
                  ? const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
                  : dirs!.isEmpty
                      ? _placeholder(Icons.folder_off_outlined, '此目录下没有子目录\n可直接使用当前目录')
                      : ListView.builder(
                          itemCount: dirs!.length,
                          itemBuilder: (_, i) {
                            final d = dirs![i];
                            return ListTile(
                              dense: true,
                              leading: Icon(d.startsWith('.') ? Icons.folder_special_outlined : Icons.folder_outlined, size: 20, color: d.startsWith('.') ? cs.tertiary : cs.secondary),
                              title: Text(d, style: const TextStyle(fontSize: 14)),
                              trailing: const Icon(Icons.chevron_right, size: 18),
                              onTap: () => _load('$cur/${d}'.replaceAll('/+', '/')),
                            );
                          },
                        ),
        ),
      ]),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: FilledButton.icon(
            icon: const Icon(Icons.check),
            label: Text('使用此目录'),
            onPressed: () => Navigator.pop(context, cur),
          ),
        ),
      ),
    );
  }

  Widget _placeholder(IconData icon, String text) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 44, color: Theme.of(context).colorScheme.onSurfaceVariant),
            const SizedBox(height: 10),
            Text(text, textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurfaceVariant)),
            const SizedBox(height: 14),
            if (cur != '/')
              OutlinedButton(onPressed: () => _load('/'), child: const Text('回根目录')),
          ]),
        ),
      );
}

// ---------------- error log ----------------

/// 持久化错误日志(最近200条),所有 _error/SSE 断连都写入;设置页可查看。
class ErrorLog {
  static final List<String> entries = [];
  static Future<void> init() async {
    final p = await SharedPreferences.getInstance();
    entries
      ..clear()
      ..addAll(p.getStringList('errorLog') ?? []);
  }

  static Future<void> add(String text) async {
    final n = DateTime.now();
    final two = (int v) => v.toString().padLeft(2, '0');
    entries.add('${two(n.month)}-${two(n.day)} ${two(n.hour)}:${two(n.minute)}:${two(n.second)} $text');
    if (entries.length > 200) entries.removeRange(0, entries.length - 200);
    final p = await SharedPreferences.getInstance();
    await p.setStringList('errorLog', entries);
  }

  static Future<void> clear() async {
    entries.clear();
    final p = await SharedPreferences.getInstance();
    await p.setStringList('errorLog', []);
  }
}

class LogScreen extends StatefulWidget {
  const LogScreen({super.key});

  @override
  State<LogScreen> createState() => _LogScreenState();
}

class _LogScreenState extends State<LogScreen> {
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final list = ErrorLog.entries.toList().reversed.toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('错误日志'),
        actions: [
          IconButton(
            tooltip: '复制全部',
            icon: const Icon(Icons.copy_all_outlined),
            onPressed: () => Clipboard.setData(ClipboardData(text: list.reversed.join('\n'))),
          ),
          IconButton(
            tooltip: '清空',
            icon: const Icon(Icons.delete_sweep_outlined),
            onPressed: () async {
              await ErrorLog.clear();
              if (context.mounted) setState(() {});
            },
          ),
        ],
      ),
      body: list.isEmpty
          ? Center(child: Text('暂无错误记录', style: TextStyle(color: cs.onSurfaceVariant)))
          : ListView.separated(
              padding: const EdgeInsets.all(12),
              itemCount: list.length,
              itemBuilder: (_, i) => SelectableText(list[i], style: TextStyle(fontSize: 13, color: cs.onSurface, fontFamily: 'monospace')),
              separatorBuilder: (_, _) => Divider(height: 1, color: cs.outlineVariant),
            ),
    );
  }
}
