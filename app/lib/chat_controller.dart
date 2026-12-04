import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart'
    show TextSelection, TextEditingController, GlobalKey;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'error_log.dart';
import 'models.dart';
import 'notify.dart';
import 'util.dart';

/// 聊天业务逻辑:会话生命周期 / SSE 流与重连 / 发送中止 / 草稿 / 模型与思考等级。
/// UI 层(chat_screen 等)通过 ListenableBuilder 监听 rebuild。
/// 注:Dart 的 part 只能拆库不能拆类,mixin 拆分又要求大量私有成员转公有,
/// 所以状态高度耦合的控制器保持单文件,按 section 注释组织。
/// 折叠条锚点:列表坐标系里的位置(列表懒加载,滑远后元素卸载,靠缓存值判断)
class RunStripAnchor {
  final GlobalKey key = GlobalKey();
  double? top; // 折叠条顶部在列表内容中的位置(scroll.pixels 同系)
  double height = 40;
}

/// 输入栏 / 联想用 skill 元信息(GET /api/skills)
class SkillInfo {
  final String name;
  final String description;
  final String source; // global | project
  final bool disableModelInvocation; // 仅 /skill: 强制触发,面板行加锁标

  const SkillInfo({
    required this.name,
    this.description = '',
    this.source = 'global',
    this.disableModelInvocation = false,
  });

  factory SkillInfo.fromJson(Map<String, dynamic> j) => SkillInfo(
        name: j['name'] as String? ?? '',
        description: j['description'] as String? ?? '',
        source: j['source'] as String? ?? 'global',
        disableModelInvocation: j['disableModelInvocation'] == true,
      );
}

/// 待远程确认请求：服务端把扩展/MCP 的 ui.confirm/select/input 桥成 SSE 卡片，
/// 应答走 POST /ui_response；快照里的 pendingUi 可断线恢复
/// (服务端 5 分钟无应答自动按拒绝/取消收敛，客户端不用做超时)
class UiRequest {
  final String id;
  final String kind; // confirm | select | input
  final String title; // 通常是工具名(bash/edit/write…)
  final String message; // 摘要：命令/文件路径 + 工作目录
  final List<String> options; // select 的候选项

  const UiRequest({
    required this.id,
    required this.kind,
    this.title = '',
    this.message = '',
    this.options = const [],
  });

  factory UiRequest.fromJson(Map<String, dynamic> j) => UiRequest(
        id: j['id'] as String? ?? '',
        kind: j['kind'] as String? ?? 'confirm',
        title: j['title'] as String? ?? '',
        message: j['message'] as String? ?? '',
        options: ((j['options'] ?? const []) as List).cast<String>(),
      );
}

class ChatController extends ChangeNotifier {
  static const demo = bool.fromEnvironment('DEMO'); // 截图专用:打开即出模型底部弹层

  Settings settings = Settings();
  Api? api;
  String? sessionId;
  String sessionName = '新会话';

  /// 临时会话工作目录:/tmp 下独占一层,不和系统临时目录里的杂项混在一起
  /// (服务端 openSession 按同值建目录;改这里要同步改 server/index.mjs 的 TEMP_CWD)
  static const tempCwd = '/tmp/pibuddy-scratch';
  bool temp = false; // 临时会话:根目录切到 tempCwd,不进历史列表
  /// 已打开会话所属的工作目录:历史列表里的旧临时会话 cwd 仍是 /tmp,按 cwd 找会话文件要用它
  String? openCwd;
  String get _cwd => openCwd ?? (temp ? tempCwd : settings.cwd);
  final List<ChatItem> items = [];
  final List<PendingImage> pendingImages = []; // 待发送图片缩略图区
  final input = TextEditingController();
  // ---- skill 联想(/ 命令)状态 ----
  List<SkillInfo> skills = const [];
  bool skillsLoading = false; // 首拉骨架屏
  DateTime? skillsAt; // 60s TTL;过期后台刷新不阻塞输入(面板先用旧列表)
  SkillInfo? selectedSkill; // 已选待发 skill(tag):发送时拼 /skill:name 前缀
  UiRequest? pendingUi; // 服务端等待远程确认的请求：卡片展示，快照可恢复
  bool busy = false; // a run is streaming
  int queueN = 0; // followUp 排队中的消息数(忙时可继续发)
  final List<String> pendingQ = []; // 排队消息原文:不进气泡,轮到开跑才落盘 UI
  final Map<UserMsg, RunStripAnchor> strips = {}; // 折叠条定位:缓存列表坐标,滑远卸载后仍可判断
  final Map<String, ToolItem> _toolIdx =
      {}; // id→工具项:SSE tool_end/长历史装载 O(1) 查找
  String status = ''; // "思考中…" / "工具: xxx"
  List<Map<String, String>> models = []; // {id, name, provider}
  final Map<String, int> modelCw = {}; // id -> contextWindow(tokens)
  String? curModel; // active session's model
  String? pendingModel; // model chosen before a session exists
  List<String> thinkLevels = []; // available thinking levels for current model
  String? curThink; // active session's thinking level
  String? pendingThink; // thinking chosen before a session exists
  bool connected = false; // SSE 流是否存活
  bool seenOpen = false; // 本次订阅是否已收到 _open(区分首连/重连)
  bool needsSetup = false; // 缺服务器配置,UI 应弹出设置页
  StreamSubscription? sseSub;
  void Function()? cancelSse;
  Timer? rTimer; // 重连退避定时器
  int rTries = 0;
  bool _disposed = false;
  int _sessGen = 0; // 会话代际:useSession 的后续异步步骤只在仍是最新代际时生效,防切走后旧会话抢写 UI
  // 全局事件流(后台会话完成通知)
  StreamSubscription? gSub;
  void Function()? gCancel;
  Timer? gRetry;
  String? notice; // 前台轻提示,由 ChatScreen 消费后置 null

  // ---- 工作区切换 ----
  /// 最近切换过的工作目录(最新在前):内存镜像启用的 ServerProfile.recentCwds
  List<String> recentCwds = [];

  /// cwd → 最近打开的会话文件:切回工作区时恢复现场(镜像 ServerProfile.lastSession)
  Map<String, String> lastSession = {};

  Future<void> _persistChain = Future.value(); // 持久化串行链,防并发写互相覆盖

  ChatController() {
    input.addListener(_onDraftChanged);
  }

  @override
  void dispose() {
    _disposed = true;
    rTimer?.cancel();
    _draftTimer?.cancel();
    sseSub?.cancel();
    cancelSse?.call();
    gSub?.cancel();
    gCancel?.call();
    gRetry?.cancel();
    input.dispose();
    super.dispose();
  }

  /// 供 UI 在直接改字段(如 items 里的展开态)后触发刷新
  void refresh() => notifyListeners();

  bool _notifPending = false;

  /// SSE 事件常一批到达多条;微任务里合并成一次通知,
  /// 避免一帧内整屏 setState/重建多次(合并后 UI 至少每事件批刷一次)
  void _notify() {
    if (_disposed || _notifPending) return;
    _notifPending = true;
    scheduleMicrotask(() {
      _notifPending = false;
      if (!_disposed) notifyListeners();
    });
  }

  void error(String text) {
    ErrorLog.add(text);
    busy = false;
    status = '';
    items.add(ErrorMsg(text));
    _notify();
  }

  // ---- startup ----

  Future<void> load() async {
    if (demo) {
      return _fillDemo(); // screenshot-only build: --dart-define=DEMO=true
    }
    final p = await SharedPreferences.getInstance();
    // 多服务器:读全部配置 + 启用项,Settings 仍只承载当前启用服务器的运行时值
    final (servers, activeId) = await ServerProfile.load(p);
    final act = servers.firstWhere(
      (s) => s.id == activeId,
      orElse: () => servers.first,
    );
    settings
      ..serverUrl = act.serverUrl
      ..token = act.token
      ..cwd = act.cwd
      ..compact = p.getBool('compact') ?? false;
    recentCwds = List.of(act.recentCwds);
    lastSession = Map.of(act.lastSession);
    if (_disposed) return;
    if (settings.serverUrl.isEmpty || settings.token.isEmpty) {
      needsSetup = true;
      _notify();
    } else {
      applySettings();
    }
    if (!kIsWeb) unawaited(checkVersion()); // Android 启动静默查新版(web 永远是最新)
  }

  // ---- 版本更新检查(/api/version 由 dl 目录文件名自动推导) ----
  String? latestVer; // 服务端最新版,设置页展示
  String? latestApk; // 下载文件名
  bool updateAvail = false; // 齿轮红点
  Future<void> checkVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final r = await api!.get('/api/version');
      latestVer = r['latest'] as String?;
      latestApk = r['apk'] as String?;
      updateAvail = latestVer != null && isNewer(latestVer!, info.version);
      if (!_disposed) _notify();
    } catch (_) {} // 查不到就静默
  }

  /// 设置页保存后调用:重建 Api 并拉取模型列表
  String? _apiIdent; // 已应用的 url|token,用于识别“换了服务器”
  String? _appliedCwd; // 已应用的工作目录:识别「只改了 cwd」的场景
  Future<void> applySettings() async {
    final ident = '${settings.serverUrl}|${settings.token}';
    final switched = _apiIdent != null && _apiIdent != ident;
    final cwdChanged =
        _apiIdent != null && !switched && _appliedCwd != settings.cwd;
    _apiIdent = ident;
    if (switched) {
      // 切换服务器:旧 sessionId 在新后端不存在;顺手让旧服务器停掉正在跑的任务
      try {
        if (busy && sessionId != null)
          unawaited(api!.post('/api/sessions/$sessionId/abort'));
      } catch (_) {}
      await newSession();
    }
    api = Api(settings);
    _watchGlobal();
    if (cwdChanged) {
      // 只改了工作目录:当前会话还属于旧目录,按新目录恢复现场(设置页已保存)
      await switchWorkspace(settings.cwd, persist: false);
    }
    _appliedCwd = settings.cwd;
    _notify();
    await loadModels();
    await Notifier.init();
    await restoreDraft(); // 启动时找回上次未发出的草稿(draft.new)
    unawaited(prefetchWorkspaces()); // 预热服务端派生缓存,首次开工作区弹层更快
  }

  Future<void> loadModels() async {
    if (api == null) return;
    try {
      final r = await api!.get('/api/models');
      if (_disposed) return;
      // 单条字段缺失只降级(空 name/provider),不因一条坏数据丢掉整个模型列表
      models = [
        for (final m in (r['models'] ?? []) as List)
          if (m is Map && m['id'] is String)
            {
              'id': m['id'] as String,
              'name': (m['name'] ?? '') as String,
              'provider': (m['provider'] ?? '') as String,
            },
      ];
      for (final m in (r['models'] ?? []) as List) {
        if (m is! Map || m['id'] is! String) continue;
        final cw = m['cw'];
        if (cw is num) modelCw[m['id'] as String] = cw.toInt();
      }
      _notify();
    } catch (_) {}
  }

  void _fillDemo() {
    sessionName = '修复登录页样式';
    curModel = 'bigmodel/glm-5.3';
    models = [
      {
        'id': 'kimi/k3.1-pro',
        'name': 'Kimi K3.1 Pro (Plus·256K)',
        'provider': 'kimi',
      },
      {
        'id': 'kimi/kimi-for-coding',
        'name': 'Kimi for Coding (Plus·1M)',
        'provider': 'kimi',
      },
      {'id': 'kimi/k3', 'name': 'Kimi K3 (Plus·256K)', 'provider': 'kimi'},
      {'id': 'kimi/k3-256k', 'name': 'Kimi K3 256K (Plus)', 'provider': 'kimi'},
      {'id': 'bigmodel/glm-5.3', 'name': 'GLM 5.3', 'provider': 'bigmodel'},
      {
        'id': 'bigmodel/glm-5.3-flash',
        'name': 'GLM-5.3-Flash',
        'provider': 'bigmodel',
      },
    ];
    final t1 = AssistantMsg()
      ..streaming = false
      ..thinking = '用户想要一个干净的登录页。先看一下现有的 login.dart 结构，检查表单校验和布局问题……'
      ..text = '我来看一下登录页的代码。';
    t1.tools
      ..add(
        ToolItem(id: 'a', title: 'read lib/pages/login.dart')
          ..running = false
          ..result = 'class LoginPage extends StatelessWidget {\n  // 表单: 用户名 + 密码 + 登录按钮\n}',
      )
      ..add(
        ToolItem(id: 'b', title: 'rg "LoginPage" lib/')
          ..running = false
          ..result = 'lib/main.dart:23:  home: LoginPage(),\nlib/pages/login.dart:1: class LoginPage',
      );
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
    items
      ..add(UserMsg('帮我看看登录页为什么点登录没反应'))
      ..add(t1)
      ..add(t2);
    final t3 = AssistantMsg()
      ..text = '好,顺手把注册页的同样问题也一起修了。'
      ..streaming = false;
    items
      ..add(UserMsg('可以,顺便把注册页也看看'))
      ..add(t3);
    // 流式中的末轮(截图用):思考 chip 显示“思考中…”,答案文末带呼吸光标
    final t4 = AssistantMsg()
      ..streaming = true
      ..thinking = '注册页在 lib/pages/register.dart,校验逻辑和登录页是同一套写法,直接复用修改。';
    t4.text = '注册页的问题和登录页一样,`validator` 缺失。我先改 `lib/pages/register.dart`:';
    items
      ..add(UserMsg('再看看注册页'))
      ..add(t4);
  }

  // ---- transcript building ----

  /// 当前流式轮的落点(排队的已不入列,直接找尾部流式中的 assistant)
  AssistantMsg? _streamingTurn() {
    final i = items.length - 1;
    if (i >= 0 &&
        items[i] is AssistantMsg &&
        (items[i] as AssistantMsg).streaming) {
      return items[i] as AssistantMsg;
    }
    return null;
  }

  AssistantMsg streamMsg() {
    final cur = _streamingTurn();
    if (cur != null) return cur;
    final a = AssistantMsg(ts: DateTime.now().millisecondsSinceEpoch);
    items.add(a);
    return a;
  }

  ToolItem? findTool(String id) => _toolIdx[id];

  /// 添加工具项并登记索引(items 里只经此入口加工具,保证索引完整)
  void _addTool(AssistantMsg host, ToolItem t) {
    host.tools.add(t);
    _toolIdx[t.id] = t;
  }

  /// 清空当前会话内容(消息/队列/锚点/工具索引),换会话/重置统一走这里
  void _clearTranscript() {
    items.clear();
    pendingQ.clear();
    strips.clear();
    _toolIdx.clear();
    _queueJustSynced = false;
    pendingUi = null; // 确认卡片属会话现场，随转录一起清，快照里再恢复
  }

  void loadHistory(List<dynamic> messages) {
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
        if (a.thinking.isNotEmpty) a.thinkSegs = 1; // 历史每条 assistant 消息即一段
        final sr = (m['stopReason'] ?? '') as String;
        if (sr == 'aborted') a.stopNote = '已中止';
        if (sr == 'length') a.stopNote = '达到长度上限';
        if ((m['errorMessage'] ?? '') != '') {
          a.stopNote = (m['errorMessage'] as String);
        }
        for (final tc in ((m['toolCalls'] ?? []) as List)) {
          final c = tc as Map<String, dynamic>;
          _addTool(
            a,
            ToolItem(
              id: c['id'] as String,
              name: c['name'] as String,
              preview: (c['preview'] ?? '') as String,
            ),
          );
        }
        if (a.text.isNotEmpty ||
            a.thinking.isNotEmpty ||
            a.stopNote.isNotEmpty ||
            a.tools.isNotEmpty) {
          items.add(a);
        }
      } else if (role == 'toolResult') {
        var tool = findTool(m['toolCallId'] as String);
        if (tool == null) {
          tool = ToolItem(
            id: m['toolCallId'] as String,
            name: (m['toolName'] ?? '') as String,
          );
          final AssistantMsg host;
          if (items.isNotEmpty && items.last is AssistantMsg) {
            host = items.last as AssistantMsg;
          } else {
            host = AssistantMsg()..streaming = false;
            items.add(host);
          }
          _addTool(host, tool);
        }
        tool
          ..result = (m['text'] ?? '') as String
          ..isError = m['isError'] == true
          ..running = false
          ..open = m['isError'] == true;
      }
    }
  }

  // ---- 输入草稿:按会话持久化,切会话/重启不丢 ----
  Timer? _draftTimer;
  void _onDraftChanged() {
    _draftTimer?.cancel();
    final key =
        temp ? 'temp' : (sessionId ?? 'new'); // 捕获当下的 key,避免延迟写入串会话
    final txt = input.text;
    final sk = selectedSkill?.name;
    _draftTimer = Timer(const Duration(milliseconds: 600), () async {
      final p = await SharedPreferences.getInstance();
      await p.setString('draft.$key', txt);
      // skill tag 随草稿同键族持久化(select/clear 也调本方法刷新)
      if (sk != null) {
        await p.setString('skill.$key', sk);
      } else {
        await p.remove('skill.$key');
      }
    });
  }

  Future<void> restoreDraft() async {
    final p = await SharedPreferences.getInstance();
    if (_disposed) return;
    final key = temp ? 'temp' : (sessionId ?? 'new');
    final d = p.getString('draft.$key') ?? '';
    if (input.text != d) input.text = d;
    final sk = p.getString('skill.$key');
    selectedSkill = sk == null
        ? null
        // 列表还没拉到时降级为仅名字:tag 照常显示,描述留空
        : skills.where((s) => s.name == sk).firstOrNull ?? SkillInfo(name: sk);
  }

  // ---- skill 联想 ----

  /// 首次输入 / 时懒加载;60s TTL,过期后台刷新(stale-while-revalidate)
  Future<void> ensureSkills() async {
    if (api == null) return;
    final fresh = skillsAt != null &&
        DateTime.now().difference(skillsAt!) < const Duration(seconds: 60);
    if (fresh || skillsLoading) return;
    skillsLoading = true;
    _notify();
    try {
      final r = await api!.get('/api/skills', {'cwd': _cwd});
      if (_disposed) return;
      skills = [
        for (final s in (r['skills'] as List? ?? const []))
          if (s is Map) SkillInfo.fromJson(Map<String, dynamic>.from(s)),
      ];
      skillsAt = DateTime.now();
    } catch (_) {
      // 失败保留旧列表;从未成功过才提示,下次输入 / 自动重试
      if (skills.isEmpty && !_disposed) notice = '技能列表加载失败,再输一次 / 可重试';
    } finally {
      if (!_disposed) {
        skillsLoading = false;
        _notify();
      }
    }
  }

  void selectSkill(SkillInfo s) {
    selectedSkill = s;
    _onDraftChanged(); // tag 状态随草稿持久化
    _notify();
  }

  void clearSelectedSkill() {
    if (selectedSkill == null) return;
    selectedSkill = null;
    _onDraftChanged();
    _notify();
  }

  SkillInfo? _skillByName(String name) =>
      skills.where((s) => s.name == name).firstOrNull;

  // ---- session lifecycle ----

  Future<void> newSession({bool temp = false}) async {
    if (api == null) return;
    // 不预创建服务端会话:回到空态即可,首条消息发送时才懒创建,避免空会话污染历史列表
    _sessGen++; // 使在途的 useSession 后续步骤失效(否则其 _subscribeSse 会踩到 sessionId==null)
    rTimer?.cancel();
    rTimer = null;
    sseSub?.cancel();
    cancelSse?.call();
    sessionId = null;
    sessionName = temp ? '临时会话' : '新会话';
    this.temp = temp;
    openCwd = null;
    // 会话态的模型/思考随会话结束;最近选择暂存到 pending,否则残留的 curModel
    // 会遮住新选择(chip 与弹层高亮都读 curModel ?? pending),看起来像点了没反应
    pendingModel ??= curModel;
    pendingThink ??= (curThink?.isNotEmpty == true ? curThink : null);
    curModel = null;
    curThink = null;
    thinkLevels = [];
    _clearTranscript();
    pendingImages.clear();
    status = '';
    busy = false;
    connected = false;
    seenOpen = false;
    _notify();
    await restoreDraft(); // 新会话草稿键为 draft.new;临时会话为 draft.temp
  }

  // ---- 工作区切换 ----

  /// 切换工作目录:记录最近 → 恢复该目录上次会话(没有则新会话)。
  /// 正在跑的任务不中止:服务端继续执行,完成时全局通知照常
  /// (切服务器才 abort——那是因为旧服务器不可达,语义不同)
  Future<void> switchWorkspace(String cwd, {bool persist = true}) async {
    if (api == null) return;
    cwd = cwd.trim();
    if (cwd.isEmpty) return;
    // 目标已是当前会话所属目录(含点「当前」行):不重置会话;
    // 跨目录场景(设置目录≠会话目录)则把设置同步过去
    if (cwd == (openCwd ?? (temp ? tempCwd : settings.cwd))) {
      if (cwd != settings.cwd) {
        settings.cwd = cwd;
        _touchCwd(cwd);
        if (persist) unawaited(_persistProfile());
        _notify();
      }
      return;
    }
    // 让在途 useSession 的后续步骤失效,断开旧会话流(不 abort)
    _sessGen++;
    rTimer?.cancel();
    rTimer = null;
    sseSub?.cancel();
    cancelSse?.call();
    settings.cwd = cwd;
    temp = false;
    openCwd = null;
    connected = false;
    seenOpen = false;
    busy = false;
    status = '';
    _appliedCwd = cwd;
    _touchCwd(cwd);
    _notify();
    if (persist) unawaited(_persistProfile());
    await _restoreLastSession(cwd);
  }

  void _touchCwd(String cwd) {
    recentCwds = [cwd, ...recentCwds.where((x) => x != cwd)];
    if (recentCwds.length > ServerProfile.kMaxRecent) {
      recentCwds.removeRange(ServerProfile.kMaxRecent, recentCwds.length);
    }
  }

  /// 按 cwd 恢复上次打开的会话;记录已失效(文件被删)则清记录开新会话
  Future<void> _restoreLastSession(String cwd) async {
    final gen = _sessGen;
    final path0 = lastSession[cwd];
    if (path0 != null && path0.isNotEmpty) {
      try {
        final r = await api!.get('/api/sessions', {'cwd': cwd});
        if (_disposed || gen != _sessGen) return;
        for (final s in (r['sessions'] ?? []) as List) {
          if (s is Map && s['path'] == path0) {
            await useSession(
              s['id'] as String,
              (s['name'] ?? '') as String,
              running: s['running'] == true,
              cwd: cwd,
            );
            return;
          }
        }
        lastSession.remove(cwd); // 上次的会话已被删,清记录
        unawaited(_persistProfile());
      } catch (_) {} // 列表拉不到就走新会话
    }
    if (_disposed || gen != _sessGen) return; // 已切走:别动新工作区的状态
    await newSession();
  }

  /// 预热服务端工作区列表(派生扫描 + 30s 缓存),首次打开弹层不用等
  Future<void> prefetchWorkspaces() async {
    try {
      await api?.get('/api/workspaces', {'recent': jsonEncode(recentCwds)});
    } catch (_) {}
  }

  /// 把 settings.cwd / recentCwds / lastSession 写回启用的 ServerProfile。
  /// 读-改-写:不覆盖设置页可能同时改过的其它字段(name/token/其它服务器);
  /// 链式串行:连续快速切换时后一次状态最终胜出
  Future<void> _persistProfile() {
    _persistChain = _persistChain.then((_) async {
      try {
        final p = await SharedPreferences.getInstance();
        final (servers, activeId) = await ServerProfile.load(p);
        final i = servers.indexWhere((s) => s.id == activeId);
        if (i == -1) return;
        servers[i]
          ..cwd = settings.cwd
          ..recentCwds = List.of(recentCwds)
          ..lastSession = Map.of(lastSession);
        await ServerProfile.save(p, servers, activeId);
      } catch (_) {} // 持久化失败不影响内存态
    });
    return _persistChain;
  }

  Future<void> useSession(
    String id,
    String name, {
    bool? temp,
    bool running = false,
    bool keepLocal = false, // 懒创建首发场景:保留本地 transcript/pending,不拉空历史
    String? cwd, // 会话文件所属工作目录(从历史列表进入时传)
    String? path, // 会话文件路径:记入 lastSession,切回工作区时恢复现场
  }) async {
    final gen = ++_sessGen; // 后续每个 await 后都检查代际:用户已切走就不再抢写状态
    if (temp != null) this.temp = temp;
    if (cwd != null && cwd.isNotEmpty) openCwd = cwd;
    if (path != null && path.isNotEmpty && !this.temp) {
      // 记录该工作区上次打开的会话(临时会话不记:tempCwd 不是工作区)
      lastSession[cwd != null && cwd.isNotEmpty ? cwd : settings.cwd] = path;
      unawaited(_persistProfile());
    }
    rTimer?.cancel();
    rTimer = null;
    rTries = 0;
    sseSub?.cancel();
    cancelSse?.call();
    sessionId = id;
    sessionName = name;
    pendingUi = null; // 确认卡片属上一个会话现场，切换即清(keepLocal 路径不走 _clearTranscript)
    if (!keepLocal) {
      // 进入已有会话:丢弃新会话期暂存的选择,以会话自身的模型/思考为准
      pendingModel = null;
      pendingThink = null;
      _clearTranscript();
      status = '';
    }
    busy = running; // 进入即对齐真实运行状态,不赌 hello 时序
    connected = false;
    seenOpen = false;
    _notify();
    if (!keepLocal) {
      try {
        final r = await api!.get('/api/sessions/$id/messages');
        if (_disposed || gen != _sessGen) return;
        loadHistory(r['messages'] as List);
        _restorePendingUi(r);
        _notify();
      } catch (_) {}
    }
    if (_disposed || gen != _sessGen) return;
    _subscribeSse();
    if (!keepLocal) await restoreDraft();
    if (_disposed || gen != _sessGen) return;
    try {
      final r = await api!.get('/api/sessions/$id/model');
      if (_disposed || gen != _sessGen) return;
      if (r['id'] != null) {
        curModel = r['id'] as String;
        _notify();
      }
    } catch (_) {}
    try {
      final r = await api!.get('/api/sessions/$id/thinking');
      if (_disposed || gen != _sessGen) return;
      curThink = (r['level'] ?? '') as String;
      thinkLevels = ((r['levels'] ?? []) as List).cast<String>();
      _notify();
    } catch (_) {}
  }

  /// 全局事件流:别的会话完成任务时提醒(当前会话由自身 done 事件处理)
  void _watchGlobal() {
    gSub?.cancel();
    gCancel?.call();
    gRetry?.cancel();
    final g = api!.globalEvents();
    gCancel = g.cancel;
    gSub = g.events.listen(
      (ev) {
        if (ev['t'] == 'task_done' &&
            ev['id'] is String &&
            ev['id'] != sessionId) {
          _notifyBgDone(ev['id'] as String);
        } else if (ev['t'] == 'ui_request' &&
            ev['id'] is String &&
            ev['id'] != sessionId) {
          _notifyBgUi(ev['id'] as String, ev['title'] as String? ?? '操作');
        }
      },
      onError: (_) => _retryGlobal(),
      onDone: _retryGlobal,
    );
  }

  void _retryGlobal() {
    if (_disposed) return;
    gSub?.cancel();
    gCancel?.call();
    gRetry?.cancel();
    gRetry = Timer(const Duration(seconds: 10), _watchGlobal);
  }

  Future<void> _notifyBgDone(String id) async {
    var name = '后台会话';
    try {
      final r = await api!.get('/api/sessions', {'cwd': _cwd});
      final hit = ((r['sessions'] ?? []) as List)
          .where((s) => s['id'] == id)
          .firstOrNull;
      if (hit?['name'] != null) name = hit!['name'] as String;
    } catch (_) {}
    if (_disposed) return;
    notice = '「$name」已完成';
    _notify();
    Notifier.notifyIfHidden('「$name」已完成');
  }

  /// 别的会话在等你确认(全局流)：同样走轻提示+系统通知，不带卡片(不在那个会话里)
  Future<void> _notifyBgUi(String id, String title) async {
    var name = '后台会话';
    try {
      final r = await api!.get('/api/sessions', {'cwd': _cwd});
      final hit = ((r['sessions'] ?? []) as List)
          .where((s) => s['id'] == id)
          .firstOrNull;
      if (hit?['name'] != null) name = hit!['name'] as String;
    } catch (_) {}
    if (_disposed) return;
    notice = '「$name」等待确认： $title';
    _notify();
    Notifier.notifyIfHidden('「$name」等待确认： $title');
  }

  void _subscribeSse() {
    final e = api!.events(sessionId!);
    cancelSse = e.cancel;
    sseSub = e.events.listen(
      onEvent,
      onError: _onSseDown,
      onDone: () => _onSseDown(StateError('连接关闭')),
    );
  }

  void _onSseDown(Object err) {
    if (sessionId == null || _disposed) return;
    if (!connected && rTimer != null) return; // 已在重连排队
    ErrorLog.add('SSE 断开: $err');
    connected = false;
    _notify();
    final d = [2, 3, 5, 8, 13, 21, 30][rTries < 6 ? rTries : 6];
    rTimer = Timer(Duration(seconds: d), () async {
      rTimer = null;
      // 连不上但服务端可达:多为服务重启丢了内存会话 → 按文件找回
      if (rTries >= 2 && await _tryRevive()) return;
      rTries++;
      reconnect();
    });
  }

  Future<bool> _tryRevive() async {
    try {
      final r = await api!.get('/api/sessions', {'cwd': _cwd});
      Map<String, dynamic>? hit;
      for (final s
          in ((r['sessions'] ?? []) as List).cast<Map<String, dynamic>>()) {
        if (s['id'] == sessionId) {
          hit = s;
          break;
        }
      }
      if (hit == null) {
        error('服务端已重启且找不到当前会话，请开新会话');
        if (_disposed) return true;
        sessionId = null;
        sessionName = '新会话';
        connected = false;
        busy = false;
        _clearTranscript();
        _notify();
        return true;
      }
      final nr = await api!.post('/api/sessions', {
        'cwd': _cwd,
        'path': hit['path'],
      });
      ErrorLog.add('服务端重启，已按文件恢复会话');
      await useSession(
        nr['id'] as String,
        sessionName,
        running: nr['running'] == true,
      );
      return true;
    } catch (_) {
      return false; // 服务端仍不可达，继续退避重连
    }
  }

  void reconnect() {
    if (sessionId == null || connected || _disposed) return;
    sseSub?.cancel();
    cancelSse?.call();
    _subscribeSse();
  }

  /// 切回前台时若已断线,立即重连不等退避
  void reconnectNow() {
    if (!connected && sessionId != null) {
      rTimer?.cancel();
      rTimer = null;
      reconnect();
    }
  }

  bool _queueJustSynced = false; // 重连对齐后:首个队列事件只裁剪不落气泡(消息已在拉回的历史里)

  /// 重连成功后拉快照对齐:错过的事件(增量/工具/完成)以服务端消息为准
  Future<void> _reconcile() async {
    final gen = _sessGen;
    try {
      final r = await api!.get('/api/sessions/$sessionId/messages');
      if (_disposed || gen != _sessGen) return;
      // 排队中的消息未落盘,快照里看不到:先留着,等首个 queue 事件对齐裁剪
      final kept = List<String>.of(pendingQ);
      _clearTranscript();
      pendingQ.addAll(kept);
      loadHistory(r['messages'] as List);
      _restorePendingUi(r);
      _queueJustSynced = true;
      _notify();
    } catch (_) {}
  }

  void onEvent(Map<String, dynamic> ev) {
    try {
      _handleEvent(ev);
    } catch (e, st) {
      // 单条事件解析失败只记日志,不拖垮整条 SSE 订阅
      ErrorLog.add('事件处理失败 (${ev['t']}): $e\n$st');
    }
  }

  void _handleEvent(Map<String, dynamic> ev) {
    final t = ev['t'] as String;
    if (t == '_open') {
      final wasDown = !connected && seenOpen;
      connected = true;
      rTries = 0;
      rTimer?.cancel();
      rTimer = null;
      if (wasDown) status = '';
      _notify();
      if (wasDown) {
        ErrorLog.add('已重连');
        _reconcile();
      }
      seenOpen = true;
      return;
    }
    if (t == 'hello') {
      // 重连时以服务端为准双向对齐:任务已结束(如断线期间完成)则解锁,仍在跑则切终止态
      final b = ev['busy'] == true;
      _syncQueue(((ev['queued'] ?? 0) as num).toInt());
      if (b != busy) {
        busy = b;
        _notify();
      }
    } else if (t == 'busy') {
      // 轮次真开始(服务端 runPrompt):修新会话首条消息 busy 被 useSession/hello 冲掉的窗口
      if (!busy) {
        busy = true;
        if (status.isEmpty) status = '思考中…';
        _notify();
      }
    } else if (t == 'model') {
      curModel = ev['id'] as String;
      _notify();
    } else if (t == 'thinking') {
      // 服务端用同一事件名发 {level,levels} 与 {text} 两种载荷,按字段区分
      if (ev.containsKey('level')) {
        curThink = (ev['level'] ?? '') as String;
        final lv = (ev['levels'] ?? []) as List;
        if (lv.isNotEmpty) thinkLevels = lv.cast<String>();
        _notify();
      } else {
        final a = streamMsg();
        if (!a.thinkOpen) {
          a.thinkOpen = true;
          a.thinkSegs++;
        }
        a.thinking += ev['text'] as String;
        status = '思考中…';
        _notify();
      }
    } else if (t == 'delta') {
      final a = streamMsg();
      a.thinkOpen = false;
      a.text += ev['text'] as String;
      status = '';
      _notify();
    } else if (t == 'tool_begin') {
      final a = streamMsg()..thinkOpen = false;
      _addTool(
        a,
        ToolItem(
          id: ev['id'] as String,
          name: (ev['name'] ?? '') as String,
          title: (ev['title'] ?? '') as String,
          preview: (ev['preview'] ?? '') as String,
        ),
      );
      status = '工具: ${ev['title']}';
      _notify();
    } else if (t == 'tool_end') {
      findTool(ev['id'] as String)?.running = false;
      status = '';
      _notify();
    } else if (t == 'assistant') {
      final m = ev['message'] as Map<String, dynamic>;
      final text = (m['text'] ?? '') as String;
      final thinking = (m['thinking'] ?? '') as String;
      AssistantMsg? cur = _streamingTurn();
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
        ..thinkOpen = false
        ..usage = (ev['usage'] ?? m['usage']) as Map<String, dynamic>?
        ..streaming = false;
      final sr = (m['stopReason'] ?? '') as String;
      if (sr == 'aborted') a.stopNote = '已中止';
      if (sr == 'length') a.stopNote = '达到长度上限';
      if ((m['errorMessage'] ?? '') != '') {
        a.stopNote = (m['errorMessage'] as String);
      }
      // tool calls from the final message (dedupe vs toolcall_end events)
      for (final tc in ((m['toolCalls'] ?? []) as List)) {
        final c = tc as Map<String, dynamic>;
        if (findTool(c['id'] as String) == null) {
          _addTool(
            a,
            ToolItem(
              id: c['id'] as String,
              name: c['name'] as String,
              preview: (c['preview'] ?? '') as String,
            ),
          );
        }
      }
      // drop only if the turn carries nothing at all (no dot)
      if (a.text.isEmpty &&
          a.thinking.isEmpty &&
          a.stopNote.isEmpty &&
          a.tools.isEmpty) {
        items.remove(a);
      }
      _notify();
    } else if (t == 'toolResult') {
      final m = ev['message'] as Map<String, dynamic>;
      var tool = findTool(m['toolCallId'] as String);
      if (tool == null) {
        tool = ToolItem(
          id: m['toolCallId'] as String,
          name: (m['toolName'] ?? '') as String,
        );
        final AssistantMsg host =
            _streamingTurn() ??
            (items.isNotEmpty && items.last is AssistantMsg
                ? items.last as AssistantMsg
                : () {
                    final h = AssistantMsg()..streaming = false;
                    items.add(h);
                    return h;
                  }());
        _addTool(host, tool);
      }
      tool
        ..result = (m['text'] ?? '') as String
        ..isError = m['isError'] == true
        ..running = false
        ..open = m['isError'] == true; // 失败不折叠:出错卡片自动展开
      _notify();
    } else if (t == 'queue') {
      // followUp 队列变化:轮到的挂起消息开跑,此刻才落进气泡
      _syncQueue(((ev['n'] ?? 0) as num).toInt());
    } else if (t == 'done') {
      _finishTurn();
      Notifier.notifyIfHidden(
        '${sessionName == '新会话' ? '任务' : sessionName} · 回复完成',
      );
    } else if (t == 'error') {
      busy = false;
      status = '';
      items.add(ErrorMsg('${ev['message']}'));
      _notify();
      Notifier.notifyIfHidden('${sessionName} · 出错');
    } else if (t == 'ui_request') {
      // 远程确认：卡片 + 状态文本 + 前台轻提示 + 后台系统通知
      final r = ev['req'] as Map<String, dynamic>?;
      if (r != null) {
        pendingUi = UiRequest.fromJson(r);
        status = '等待你确认…';
        notice = '${r['title']} 等待你确认';
        _notify();
        Notifier.notifyIfHidden('PiBuddy · ${r['title']} 等待你确认');
      }
    } else if (t == 'ui_resolve') {
      // 已应答(本端或另一端)：摘卡片，不覆盖正在滚动的状态文本
      if (pendingUi?.id == ev['id']) {
        pendingUi = null;
        if (status == '等待你确认…') status = '';
        _notify();
      }
    } else if (t == 'ui_notify') {
      // 扩展 ui.notify 轻提示：复用前台 SnackBar 通路
      final msg = (ev['message'] ?? '') as String;
      if (msg.isNotEmpty) {
        notice = msg;
        _notify();
      }
    }
  }

  /// 快照恢复待确认请求：多端同看时谁先恢复谁展示
  void _restorePendingUi(Map<String, dynamic> r) {
    final pu = ((r['pendingUi'] ?? const []) as List)
        .cast<Map<String, dynamic>>();
    pendingUi = pu.isEmpty ? null : UiRequest.fromJson(pu.first);
  }

  // ---- sending ----

  /// 返回 false 表示缺服务器配置,UI 应回退到设置页
  Future<bool> send({bool steer = false}) async {
    final sk = selectedSkill;
    final text = input.text.trim();
    final imgs = List<PendingImage>.of(pendingImages);
    // 有 skill tag 时 skill 本身就是内容:空参数也放行,发送键可用的前提
    if (text.isEmpty && imgs.isEmpty && sk == null) return true; // 忙时不拦:发送=排队插队
    if (api == null) return false;
    // skill tag → /skill:name 前缀;SDK 按第一个空格切命令与参数
    // (agent-session.js _expandSkillCommand),args 内可含换行,客户端不发结构化数据
    final cmd = sk == null ? '' : '/skill:${sk.name}';
    final rest = [
      if (text.isNotEmpty) text,
      ...imgs.map((p) => p.serverPath),
    ].join('\n');
    final full = cmd.isEmpty
        ? rest
        : rest.isEmpty
            ? cmd
            : '$cmd $rest';
    if (sk != null && text.isEmpty && imgs.isEmpty) {
      notice = '已按 ${sk.name} 的指令执行'; // 空参数发出有轻提示,消息不拦
    }
    // SSE 已断时先试探重连(HTTP 可能仍通,POST 会成功,流靠重连补回)
    if (sessionId != null && !connected) {
      rTimer?.cancel();
      rTimer = null;
      reconnect();
    }
    input.clear();
    // 发出即清草稿(文本 + skill tag 同步清)
    unawaited(
      SharedPreferences.getInstance().then(
        (p) {
          p.remove('draft.${sessionId ?? 'new'}');
          p.remove('skill.${sessionId ?? 'new'}');
        },
      ),
    );
    pendingImages.clear();
    selectedSkill = null;
    // 排队消息不进消息体:先挂到输入栏上方的待发队列,轮到它开跑才落进气泡(插话/首发不受影响)
    final hold = !steer && busy && sessionId != null;
    if (hold) {
      pendingQ.add(full);
    } else {
      items.add(
        UserMsg(full, ts: DateTime.now().millisecondsSinceEpoch)
          ..steered = steer,
      );
    }
    if (!busy) {
      busy = true;
      status = '思考中…';
    }
    _notify();
    try {
      if (sessionId == null) {
        // 先快照用户选择(useSession 普通路径会清 pending;keepLocal 下也统一由这里接管)
        final pm = pendingModel;
        final pt = pendingThink;
        final r = await api!.post('/api/sessions', {'cwd': _cwd});
        // keepLocal:不清本地 transcript(刚加的用户气泡不闪没),不拉空历史,不 restoreDraft
        await useSession(
          r['id'] as String,
          temp
              ? '临时会话'
              : (text.length > 20 ? '${text.substring(0, 20)}…' : text),
          running: true,
          keepLocal: true,
          path: r['sessionFile'] as String?,
        );
        pendingModel = null;
        pendingThink = null;
        if (pm != null) {
          try {
            await api!.post('/api/sessions/$sessionId/model', {'id': pm});
            if (!_disposed) {
              curModel = pm;
              _notify();
            }
          } catch (_) {}
        }
        if (pt != null) {
          try {
            await api!.post('/api/sessions/$sessionId/thinking', {'level': pt});
          } catch (_) {}
        }
      }
      final r = await api!.post('/api/sessions/$sessionId/message', {
        'text': full,
        if (steer) 'steer': true,
      });
      // 竞态校正:本地判忙而服务端实际空闲(刚收尾)→ 没排队,直接转正进气泡
      if (hold && r['queued'] != true && pendingQ.isNotEmpty) {
        items.add(
          UserMsg(
            pendingQ.removeAt(0),
            ts: DateTime.now().millisecondsSinceEpoch,
          ),
        );
        _notify();
      }
    } catch (e) {
      error('$e');
    }
    return true;
  }

  Future<void> stop() async {
    if (sessionId == null) return;
    try {
      await api!.post('/api/sessions/$sessionId/abort');
      _finishTurn(); // 队列还有活时它只换状态；真结束才收敛(done 再到也幂等)
    } catch (e) {
      error('终止失败： $e');
    }
  }

  /// 应答远程确认卡片：confirmed/value/cancelled 三选一，乐观摘卡片。
  /// 发送失败不弹回：服务端 5 分钟兜底会把请求按拒绝收敛，重开快照也能恢复。
  Future<void> respondUi(
    UiRequest r, {
    bool? confirmed,
    String? value,
    bool cancelled = false,
  }) async {
    final sid = sessionId;
    if (sid == null) return;
    if (pendingUi?.id == r.id) {
      pendingUi = null;
      if (status == '等待你确认…') status = '';
      _notify();
    }
    try {
      await api!.post('/api/sessions/$sid/ui_response', {
        'id': r.id,
        if (cancelled) 'cancelled': true,
        if (!cancelled && confirmed != null) 'confirmed': confirmed,
        if (!cancelled && confirmed == null) 'value': value ?? '',
      });
    } catch (e) {
      ErrorLog.add('确认应答发送失败： $e');
    }
  }

  /// 撤回第 i 条排队消息:从服务端 followUp 队列摘除,文本放回输入框(可编辑重发)
  /// 先摘本地再调接口:期间到达的 queue 事件按 FIFO 头对齐,不会把后面的消息误弹进气泡;
  /// 接口失败则回填原 index(恢复与服务端队列对齐)并报错
  Future<void> unqueue(int i) async {
    if (sessionId == null || i < 0 || i >= pendingQ.length) return;
    final text = pendingQ.removeAt(i);
    // 排队原文若带 /skill: 前缀,撤回时还原成 tag,参数文本放回输入框
    SkillInfo? qSkill;
    var body = text;
    final m = RegExp(r'^/skill:(\S+)(?:\s([\s\S]*))?$').firstMatch(text);
    if (m != null) {
      qSkill =
          _skillByName(m.group(1)!) ?? SkillInfo(name: m.group(1)!);
      body = m.group(2) ?? '';
    }
    _notify();
    try {
      await api!.delete('/api/sessions/$sessionId/queue?index=$i');
    } catch (e) {
      pendingQ.insert(i > pendingQ.length ? pendingQ.length : i, text);
      _notify();
      error('$e');
      return;
    }
    // 先装 tag 再写文本:input 监听器捕获两者,草稿一次写对
    if (qSkill != null) selectedSkill = qSkill;
    input.text = input.text.isEmpty ? body : '${input.text}\n$body';
    input.selection = TextSelection.collapsed(offset: input.text.length);
    _notify();
  }

  /// 收敛一轮对话的收尾状态:解锁、停流、去掉空轮次
  /// 以服务端队列长度为准对齐本地挂起队列:轮到的消息开跑,此刻才进消息体
  void _syncQueue(int n) {
    queueN = n;
    if (_queueJustSynced) {
      // 重连对齐后的首个队列事件:被消费的排队消息已在拉回的历史里,只裁剪防重复进气泡
      _queueJustSynced = false;
      if (pendingQ.length > n) pendingQ.removeRange(0, pendingQ.length - n);
      _notify();
      return;
    }
    while (pendingQ.length > n) {
      items.add(
        UserMsg(
          pendingQ.removeAt(0),
          ts: DateTime.now().millisecondsSinceEpoch,
        ),
      );
    }
    _notify();
  }

  void _finishTurn() {
    if (queueN > 0) {
      // 队列还有活:下一轮马上开始,保持运行态
      status = '思考中…';
      _notify();
      return;
    }
    _syncQueue(0); // 防御:漏掉最后一次 queue 事件也不留挂起尾巴
    busy = false;
    status = '';
    for (final it in items) {
      if (it is AssistantMsg) {
        for (final t2 in it.tools) {
          t2.running = false;
        }
        if (it.streaming) {
          it.streaming = false;
          if (it.text.isEmpty && it.thinking.isEmpty && it.tools.isEmpty) {
            it.stopNote = '已中止';
          }
        }
      }
    }
    items.removeWhere(
      (it) =>
          it is AssistantMsg &&
          it.text.isEmpty &&
          it.thinking.isEmpty &&
          it.stopNote.isEmpty &&
          it.tools.isEmpty,
    );
    _notify();
  }

  // ---- model / thinking ----

  Future<void> pickModel(String id) async {
    if (sessionId == null) {
      pendingModel = id;
      _notify();
      return;
    }
    try {
      await api!.post('/api/sessions/$sessionId/model', {'id': id});
      if (!_disposed) {
        curModel = id;
        _notify();
      }
      final r = await api!.get(
        '/api/sessions/$sessionId/thinking',
      ); // levels differ per model
      if (!_disposed) {
        curThink = (r['level'] ?? '') as String;
        thinkLevels = ((r['levels'] ?? []) as List).cast<String>();
        _notify();
      }
    } catch (e) {
      error('切换失败: $e');
    }
  }

  Future<void> pickThink(String level) async {
    if (sessionId == null) {
      pendingThink = level;
      _notify();
      return;
    }
    try {
      final r = await api!.post('/api/sessions/$sessionId/thinking', {
        'level': level,
      });
      if (!_disposed) {
        curThink = (r['level'] ?? level) as String; // server may clamp
        _notify();
      }
    } catch (e) {
      error('切换失败: $e');
    }
  }

  // ---- usage helpers ----

  Map<String, dynamic>? lastUsage() {
    for (final it in items.reversed) {
      if (it is AssistantMsg && it.usage != null && !it.streaming) {
        return it.usage!;
      }
    }
    return null;
  }

  /// 最近一轮 usage(下一轮输入≈input+cacheRead+cacheWrite+output)
  int? ctxUsed() {
    for (final it in items.reversed) {
      if (it is AssistantMsg && it.usage != null && !it.streaming) {
        final u = it.usage!;
        return ((u['input'] ?? 0) as num).toInt() +
            ((u['cacheRead'] ?? 0) as num).toInt() +
            ((u['cacheWrite'] ?? 0) as num).toInt() +
            ((u['output'] ?? 0) as num).toInt();
      }
    }
    return null;
  }

  /// 累计:所有已完成轮次的 (轮数, 输入合计, 输出合计)
  (int, int, int) usageTotals() {
    int turns = 0, tin = 0, tout = 0;
    for (final it in items) {
      if (it is AssistantMsg && it.usage != null && !it.streaming) {
        turns++;
        final u = it.usage!;
        tin +=
            ((u['input'] ?? 0) as num).toInt() +
            ((u['cacheRead'] ?? 0) as num).toInt() +
            ((u['cacheWrite'] ?? 0) as num).toInt();
        tout += ((u['output'] ?? 0) as num).toInt();
      }
    }
    return (turns, tin, tout);
  }

  // ---- UI 状态切换(items 内展开态等) ----

  void toggleRun(UserMsg m) {
    m.runOpen = !m.runOpen;
    _notify();
  }

  void toggleMeta(AssistantMsg m) {
    m.metaOpen = !m.metaOpen;
    _notify();
  }

  void toggleText(AssistantMsg m) {
    m.textOpen = !m.textOpen;
    _notify();
  }

  void toggleTool(ToolItem t) {
    t.open = !t.open;
    _notify();
  }

  void removePendingImage(int i) {
    pendingImages.removeAt(i);
    _notify();
  }

  /// 历史列表里删掉了当前会话 → 回到空态
  void clearAfterDelete() {
    _sessGen++;
    sessionId = null;
    openCwd = null;
    sessionName = '新会话';
    connected = false;
    busy = false;
    _clearTranscript();
    _notify();
  }
}
