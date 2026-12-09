import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart'
    show
        AppLifecycleState,
        TextSelection,
        TextEditingController,
        GlobalKey,
        WidgetsBinding;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'deeplink.dart';
import 'error_log.dart';
import 'models.dart';
import 'notices.dart';
import 'notify.dart';
import 'scripts.dart';
import 'sse/sse_error.dart';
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

/// 站内通知(前台轻提示):由 ChatScreen 消费后置 null。
/// 带sid/cwd 的是可跳转的任务完成通知,SnackBar 附「查看」动作回跳到该会话
/// (path 可空:旧服务端 task_done 不带,回跳时退化为按会话 id 匹配)
class AppNotice {
  final String text;
  final String? sid; // 跳转目标会话 id
  final String? cwd; // 目标会话所在工作区
  final String? path; // 会话文件路径(可靠凭据,服务器重启后 id 会失效)
  const AppNotice(this.text, {this.sid, this.cwd, this.path});

  /// 可回跳:至少要有目标会话 id 与工作区
  bool get canJump => sid != null && cwd != null;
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
  final List<PendingFile> pendingFiles = []; // 待发送文件 chip 区(非图片)
  final List<Quote> pendingQuotes = []; // 待发送的选区引用 chip 区
  /// 在途上传的进度(同一时刻只传一个);null = 没有上传在途
  final ValueNotifier<UploadProgress?> uploading = ValueNotifier(null);
  final input = TextEditingController();
  // ---- skill 联想(/ 命令)状态 ----
  List<SkillInfo> skills = const [];
  bool skillsLoading = false; // 首拉骨架屏
  DateTime? skillsAt; // 60s TTL;过期后台刷新不阻塞输入(面板先用旧列表)
  SkillInfo? selectedSkill; // 已选待发 skill(tag):发送时拼 /skill:name 前缀
  bool busy = false; // a run is streaming
  // 服务端时钟 − 客户端时钟(ms):由用户消息回显/轮结束事件顺手估,折叠条活表用它换算,
  // 手机与 PC 钟差几秒时收敛值不会跳;估不出来按 0
  int serverSkewMs = 0;
  static const _skewLimitMs = 3600 * 1000;

  void _estimateSkew(int serverTs) {
    final skew =
        serverTs - DateTime.now().millisecondsSinceEpoch;
    if (skew.abs() <= _skewLimitMs) serverSkewMs = skew;
  }
  int queueN = 0; // followUp 排队中的消息数(忙时可继续发)
  final List<String> pendingQ = []; // 排队消息原文:不进气泡,轮到开跑才落盘 UI
  final Map<UserMsg, RunStripAnchor> strips = {}; // 折叠条定位:缓存列表坐标,滑远卸载后仍可判断
  final Map<String, ToolItem> _toolIdx =
      {}; // id→工具项:SSE tool_end/长历史装载 O(1) 查找
  List<Map<String, String>> models = []; // {id, name, provider}
  final Map<String, int> modelCw = {}; // id -> contextWindow(tokens)
  String? curModel; // active session's model
  String? pendingModel; // model chosen before a session exists
  List<String> thinkLevels = []; // available thinking levels for current model
  String? curThink; // active session's thinking level
  String? pendingThink; // thinking chosen before a session exists
  bool connected = false; // SSE 流是否存活
  bool seenOpen = false; // 本次订阅是否已收到 _open(区分首连/重连)
  bool _snapshotOk =
      false; // 当前会话是否已有对齐过的快照(keepLocal 路径本地即真相):首连 _open 时仍为 false 就补拉
  int _syncInFlight = 0; // 在途快照数:_open 触发补拉前确认没有在途的,免得每次进会话都拉两遍
  bool historyFailed = false; // 历史快照重试耗尽(弱网/服务端不可达):UI 给出"载入失败·重试"而非骨架屏
  // 进入已有会话/重连补拉时历史快照还没到:此时 transcript 为空,UI 用骨架屏占位,
  // 而不是停在"新会话"空态(新会话 sessionId 为空;懒创建首发 keepLocal 本地即真相,都为 false);
  // 重试已耗尽就不再"在载入",交给失败横幅
  bool get loadingHistory =>
      sessionId != null && !_snapshotOk && !historyFailed;
  int reconnectBackoffMs = 1000; // 阶梯秒数 × 该系数;测试压缩到 20 让重连几拍内走完
  bool needsSetup = false; // 缺服务器配置,UI 应弹出设置页
  StreamSubscription? sseSub;
  void Function()? cancelSse;
  Timer? rTimer; // 重连退避定时器
  int rTries = 0;
  bool _disposed = false;
  int _sessGen = 0; // 会话代际:useSession 的后续异步步骤只在仍是最新代际时生效,防切走后旧会话抢写 UI
  int _lastSeq = 0; // 会话事件序号(seq 协议):seq≤此值的事件已被快照覆盖,直接丢弃;重连重放免疫
  bool _buffering = false; // 订阅→快照对齐之间的事件先暂存,对齐后按 seq 门统一应用
  final List<Map<String, dynamic>> _buf = [];
  int _syncGen = 0; // 快照同步代际:防新旧两次同步互踩
  bool _creating = false; // 懒创建在途:窗口内的后续发送按排队处理,链轮到时才发
  Future<void> _cmdChain = Future.value(); // 会话命令链:发送/终止/撤回按调用顺序串行,前序失败不阻塞后续
  // 全局事件流(后台会话完成通知)
  StreamSubscription? gSub;
  void Function()? gCancel;
  Timer? gRetry;
  AppNotice? notice; // 站内轻提示(技能加载失败/引用上限等),由 ChatScreen 消费后置 null

  // ---- 任务完成通知托盘(未读,点开即清,详见 notices.dart) ----
  /// 未读任务完成通知(最新在前):铃铛数据源;进对应会话/单条已读/全部已读才消,面板只读不清
  final List<NoticeEntry> notices = [];
  String? _noticesServer; // 托盘当前对应的服务器(切服时换载各自的通知)

  // ---- 未读账本(跨 App 关闭的「有结果没看过」判定,与托盘配套) ----
  /// sid → 已看到的收尾时间(ms,服务端时钟)。SSE 收到 task_done / 进会话 / 扫描基线都会推进
  final Map<String, int> _seen = {};
  final Map<String, int> _settledAt = {}; // 最近一次列表扫描得到的各会话 settledAt 缓存
  final Map<String, bool> _settledAborted = {}; // 同上,收尾是否被中止
  bool _unreadReady = false; // seen 账本已从存储载入:扫描只能在载入后跑,否则空账本会被误判成首次基线
  bool _sweeping = false; // 扫描去重(重连风暴时只留一个在飞)
  int _lastSweepAt = 0; // 节流:hello 每次重连都触发,5s 内不重复扫
  static const _sweepMinGapMs = 5000;

  /// 未读完成总数(同会话多次跑完合并,角标按次数累加)
  int get noticeTotal => notices.fold(0, (a, n) => a + n.count);

  String? curPath; // 当前会话文件路径(useSession 收到时记录),_safeCurPath 判可信

  // ---- 决策卡(ask_user)状态 ----
  UiRequest? pendingReq; // 当前会话挂起的决策卡(服务端 sequential,至多一张)
  // true = 这张卡是 SSE 现场收到的:倒计时从满格起;false = 快照恢复的,按服务端 deadline 折算剩余
  bool pendingReqLive = false;
  // true = 服务端已撤掉这张卡的倒计时(本机或另一端碰了卡):所有端一起停表转手动
  bool pendingReqHeld = false;
  final Map<String, String> bgAsks = {}; // 后台会话待答提醒(sessionId→标题):AppBar 警示点数据源
  final Map<String, Map<String, String>> bgAskMeta =
      {}; // 同上会话的回跳凭据(sessionId→{reqId,cwd,path}):通知 payload 用
  bool gConnected =
      false; // 全局事件流在线(hello 起、断开止):reconnectNow 据此立即重连,不等 10s 固定退避
  bool _gSawHello = false; // 进程内收到过 hello:重连对齐补回的"新"卡才弹通知,首连只补徽标

  // ---- 工作区切换 ----
  /// 最近切换过的工作目录(最新在前):内存镜像启用的 ServerProfile.recentCwds
  List<String> recentCwds = [];

  /// 服务端的 home 目录(/api/workspaces 返回),路径条把 /home/<u> 折成 ~ 用;
  /// 空表示未知,显示层会按路径形态推断
  String serverHome = '';

  /// cwd → 最近打开的会话文件:切回工作区时恢复现场(镜像 ServerProfile.lastSession)
  Map<String, String> lastSession = {};

  /// 「最近活跃」窗口:会话修改时间在该窗口内(或正在运行)就视为活跃,
  /// 进工作区时优先跟过去,而不是落回客户端上次打开的旧记录
  static const int kActiveSessionMs = 60 * 1000;

  Future<void> _persistChain = Future.value(); // 持久化串行链,防并发写互相覆盖

  ChatController() {
    input.addListener(_onDraftChanged);
    scripts.addListener(_notify); // 项目快捷按钮:列表/运行态变化 → 整体重建
  }

  /// 项目快捷按钮(.agents/scripts 规范):列表 + 运行流;UI 用 ScriptButton(底行 + 键左侧 ▷ 钮)
  final scripts = ScriptController();
  String get cwdPath => _cwd;

  Future<void> _refreshScripts({bool force = false}) async {
    final a = api;
    if (a == null || _disposed) return;
    await scripts.refresh(a, _cwd, force: force);
  }

  /// 空态 chip / 「+」菜单:把服务端预置提示词发进当前会话,让 AI 按规范生成按钮
  Future<void> generateScripts({bool regenerate = false}) async {
    if (busy || api == null) return;
    final p = regenerate ? scripts.regeneratePrompt : scripts.generatePrompt;
    if (p.isEmpty) return;
    await _sendPrompt(p);
  }

  /// 填入输入框并发送(走普通消息接口:可见、可插话、记入会话)
  Future<void> _sendPrompt(String text) async {
    input.text = text;
    await send();
  }

  @override
  void dispose() {
    _disposed = true;
    rTimer?.cancel();
    _resyncTimer?.cancel();
    _draftTimer?.cancel();
    sseSub?.cancel();
    cancelSse?.call();
    gSub?.cancel();
    gCancel?.call();
    gRetry?.cancel();
    input.dispose();
    uploading.dispose();
    scripts.dispose();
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
    items.add(ErrorMsg(text));
    _notify();
  }

  /// 命令级失败(切模型/撤回/单条发送失败):只报错,不动会话运行状态。
  /// 与 error() 的区别:不当掉 busy——正在跑的任务不能因一次网络抖动被标成已完成
  void commandError(String text) {
    ErrorLog.add(text);
    items.add(ErrorMsg(text));
    _notify();
  }

  /// 会话命令链:把网络命令(发送/终止/撤回)按调用顺序串行执行。
  /// 前序失败不阻塞后续;调用方仍 await 自己这环拿到结果
  Future<T> _chain<T>(Future<T> Function() run) {
    final p = _cmdChain.then((_) => run());
    _cmdChain = p.then((_) {}, onError: (_) {});
    return p;
  }

  /// 简洁模式开关:隐藏中间过程只看最终回答;prefs 持久化
  /// (入口在输入栏 + 菜单的会话组,顶栏不再单独占一键)
  Future<void> toggleCompact() async {
    settings.compact = !settings.compact;
    refresh();
    final p = await SharedPreferences.getInstance();
    await p.setBool('compact', settings.compact);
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
      applySettings(restoreLast: true);
    }
    if (!kIsWeb) unawaited(checkVersion()); // Android 启动静默查新版(web 永远是最新)
    Notifier.onOpen = openAsk; // 通知点击回跳(含冷启动 payload)
    unawaited(Notifier.consumeLaunch());
    // 外部派活(pibuddy:// 链接 / 分享面板 / 选中文字):时序同上,就绪后消费冷启动攒下的
    Deeplinker.onDispatch = dispatchPrompt;
    unawaited(Deeplinker.consume());
  }

  /// 通知点击回跳:payload 'sessionId|reqId|cwd|path',按 cwd+path 重开会话后
  /// 待答卡由快照 pendingUi 恢复;服务器重启后旧 sessionId 失效,cwd/path 是可靠凭据
  Future<void> openAsk(String payload) async {
    final parts = payload.split('|');
    if (parts.length < 4 || api == null) return;
    final sid = parts[0];
    final cwd = parts[2];
    final path = parts.sublist(3).join('|'); // 路径本身理论可含 '|',合并回去
    await openSession(sid: sid, cwd: cwd, path: path);
  }

  /// 外部派活(pibuddy://run 链接 / 分享面板 / 选中文字):填入输入框即发,
  /// 忙时走既有排队;带 cwd 先切工作区。服务器未配置时 send 返 false,
  /// 文字留在输入框,配置好后手动发即可
  Future<void> dispatchPrompt(String text, {String? cwd}) async {
    if (_disposed || text.isEmpty) return;
    if (cwd != null && cwd.isNotEmpty && cwd != (openCwd ?? (temp ? tempCwd : settings.cwd))) {
      try {
        await switchWorkspace(cwd);
      } catch (_) {
        // 切工作区失败(服务器不可达等):退回当前工作区发
      }
    }
    input.text = text;
    input.selection = TextSelection.collapsed(offset: text.length);
    if (await send() == false) {
      notice = AppNotice('还没配置服务器,内容已留在输入框');
      _notify();
    }
  }

  /// 跳到指定会话(决策卡系统通知 / 站内任务完成通知「查看」共用):
  /// 按 cwd+path 在会话列表找到目标后重开;path 空时退化为按 id 匹配
  Future<void> openSession({
    required String sid,
    required String cwd,
    String? path,
  }) async {
    if (sid == sessionId || api == null) return; // 就在这个会话里,无需跳转
    try {
      final r = await api!.get('/api/sessions', {'cwd': cwd});
      Map<String, dynamic>? hit;
      for (final s
          in ((r['sessions'] ?? []) as List).cast<Map<String, dynamic>>()) {
        final p = s['path'] as String?;
        if (s['id'] == sid || (path != null && path.isNotEmpty && p == path)) {
          hit = s;
          break;
        }
      }
      if (hit == null) {
        notice = AppNotice('该会话已不存在,无法打开');
        _notify();
        return;
      }
      final hs = (hit['settledAt'] ?? 0) as num;
      final nr = await api!.post('/api/sessions', {
        'cwd': cwd,
        'path': hit['path'],
      });
      await useSession(
        nr['id'] as String,
        (hit['name'] ?? '后台会话') as String,
        running: nr['running'] == true,
        cwd: cwd,
        path: hit['path'] as String?,
        settledAt: hs > 0 ? hs.toInt() : null,
      );
    } catch (_) {
      notice = AppNotice('打开会话失败,请重试');
      _notify();
    }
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

  /// 设置页保存后调用:重建 Api 并拉取模型列表。
  /// restoreLast:启动进入当前工作区时默认恢复最近活跃会话(设置页保存不走这分支)
  String? _apiIdent; // 已应用的 url|token,用于识别“换了服务器”
  String? _appliedCwd; // 已应用的工作目录:识别「只改了 cwd」的场景
  Future<void> applySettings({bool restoreLast = false}) async {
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
    unawaited(_ensureNoticesLoaded());
    _watchGlobal();
    _refreshScripts();
    if (cwdChanged) {
      // 只改了工作目录:当前会话还属于旧目录,按新目录恢复现场(设置页已保存)
      await switchWorkspace(settings.cwd, persist: false);
    } else if (restoreLast) {
      // 启动进当前工作区:默认恢复最近活跃会话(运行中/一分钟内有动静的 >
      // 上次打开的 > 修改时间最新的);目录没会话/列表拉不到才落回新会话空态
      await _restoreLastSession(settings.cwd);
    }
    _appliedCwd = settings.cwd;
    _notify();
    await loadModels();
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

  /// stopReason/errorMessage → 停止说明(历史加载与收尾事件共用)
  void _applyStopNote(AssistantMsg a, Map<String, dynamic> m) {
    final sr = (m['stopReason'] ?? '') as String;
    if (sr == 'aborted') a.stopNote = '已中止';
    if (sr == 'length') a.stopNote = '达到长度上限';
    if ((m['errorMessage'] ?? '') != '') {
      a.stopNote = (m['errorMessage'] as String);
    }
  }

  /// 从消息体补建工具胶囊;live 收尾时去重(toolcall_end 可能已建)
  void _toolsFromMsg(AssistantMsg a, Map<String, dynamic> m, {bool dedupe = false}) {
    for (final tc in ((m['toolCalls'] ?? []) as List)) {
      final c = tc as Map<String, dynamic>;
      if (dedupe && findTool(c['id'] as String) != null) continue;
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

  /// 缺宿主轮时补一个已收尾的历史轮(工具结果孤儿收容)
  AssistantMsg _defaultToolHost() {
    if (items.isNotEmpty && items.last is AssistantMsg) {
      return items.last as AssistantMsg;
    }
    final h = AssistantMsg()..streaming = false;
    items.add(h);
    return h;
  }

  /// 落一条 toolResult:找到(或补建)工具胶囊并填结果;hostOf 决定新胶囊挂哪轮
  void _applyToolResult(Map<String, dynamic> m, {AssistantMsg Function()? hostOf}) {
    var tool = findTool(m['toolCallId'] as String);
    if (tool == null) {
      tool = ToolItem(
        id: m['toolCallId'] as String,
        name: (m['toolName'] ?? '') as String,
      );
      _addTool(hostOf?.call() ?? _defaultToolHost(), tool);
    }
    tool
      ..result = (m['text'] ?? '') as String
      ..imgs = ((m['imgs'] ?? 0) as num).toInt()
      ..isError = m['isError'] == true
      ..running = false
      ..open = m['isError'] == true; // 失败不折叠:出错卡片自动展开
  }

  /// 序号空间复位:作废在途快照同步与 SSE 缓冲(切会话/重订阅共用)
  void _resetStreamState() {
    _lastSeq = 0; // 新会话 = 新序号空间
    _resyncTimer?.cancel();
    _resyncTries = 0;
    _buf.clear();
    _buffering = false;
    _syncGen++; // 作废在途的旧快照同步
  }

  /// 清空当前会话内容(消息/队列/锚点/工具索引/决策卡),换会话/重置统一走这里
  void _clearTranscript() {
    items.clear();
    pendingQ.clear();
    strips.clear();
    _toolIdx.clear();
    pendingReq = null; // 决策卡属于会话,切走即清(重进由快照 pendingUi 恢复)
    pendingReqLive = false;
    pendingReqHeld = false;
    _queueJustSynced = false;
  }

  void loadHistory(List<dynamic> messages) {
    for (final raw in messages) {
      final m = raw as Map<String, dynamic>;
      final role = m['role'] as String;
      if (role == 'user') {
        items.add(
          UserMsg(
            (m['text'] ?? '') as String,
            ts: m['ts'] as int?,
            echoed: true,
          ),
        );
      } else if (role == 'assistant') {
        final a = AssistantMsg(ts: m['ts'] as int?)
          ..text = (m['text'] ?? '') as String
          ..thinking = (m['thinking'] ?? '') as String
          ..usage = m['usage'] as Map<String, dynamic>?
          ..streaming = false;
        // 历史轮的结束时刻:pi 落盘的 durationMs(模型耗时,timestamp 为起点)
        if (a.ts != null && m['durationMs'] is num) {
          a.endTs = a.ts! + (m['durationMs'] as num).toInt();
        }
        if (a.thinking.isNotEmpty) a.thinkSegs = 1; // 历史每条 assistant 消息即一段
        _applyStopNote(a, m);
        _toolsFromMsg(a, m);
        if (a.text.isNotEmpty ||
            a.thinking.isNotEmpty ||
            a.stopNote.isNotEmpty ||
            a.tools.isNotEmpty) {
          items.add(a);
        }
      } else if (role == 'toolResult') {
        _applyToolResult(m);
      }
    }
  }

  // ---- 输入草稿:按会话持久化,切会话/重启不丢 ----
  Timer? _draftTimer;
  void _onDraftChanged() {
    _draftTimer?.cancel();
    final key = temp ? 'temp' : (sessionId ?? 'new'); // 捕获当下的 key,避免延迟写入串会话
    final txt = input.text;
    final sk = selectedSkill?.name;
    final qs = [for (final q in pendingQuotes) q.toJson()];
    _draftTimer = Timer(const Duration(milliseconds: 600), () async {
      final p = await SharedPreferences.getInstance();
      await p.setString('draft.$key', txt);
      // skill tag 随草稿同键族持久化(select/clear 也调本方法刷新)
      if (sk != null) {
        await p.setString('skill.$key', sk);
      } else {
        await p.remove('skill.$key');
      }
      // 引用 chip 同理(纯文本,比图片/文件附件更适合持久化)
      if (qs.isNotEmpty) {
        await p.setString('quotes.$key', jsonEncode(qs));
      } else {
        await p.remove('quotes.$key');
      }
    });
  }

  Future<void> restoreDraft() async {
    final p = await SharedPreferences.getInstance();
    if (_disposed) return;
    final key = temp ? 'temp' : (sessionId ?? 'new');
    final d = p.getString('draft.$key') ?? '';
    // 引用 chip 先于正文装回:正文触发的草稿回写会把它一并带上
    pendingQuotes.clear();
    final qr = p.getString('quotes.$key');
    if (qr != null && qr.isNotEmpty) {
      try {
        pendingQuotes.addAll(
          (jsonDecode(qr) as List).whereType<Map>().map(
            (j) => Quote.fromJson(j.cast<String, dynamic>()),
          ),
        );
      } catch (_) {} // 损坏就当没有
    }
    if (input.text != d) input.text = d;
    final sk = p.getString('skill.$key');
    selectedSkill = sk == null
        ? null
        // 列表还没拉到时降级为仅名字:tag 照常显示,描述留空
        : skills.where((s) => s.name == sk).firstOrNull ?? SkillInfo(name: sk);
  }

  // ---- 选区引用 ----

  /// 选区工具条「引用」:加入输入框 chip 区。超上限拒绝并轻提示(返回 false);
  /// force 用于还原已发消息(撤回/编辑重发),不受上限约束
  bool addQuote(Quote q, {bool force = false}) {
    if (!force && pendingQuotes.length >= quoteMax) {
      notice = AppNotice('最多引用 $quoteMax 段');
      _notify();
      return false;
    }
    var t = q.text.trim();
    if (t.isEmpty) return false;
    if (t.length > quoteMaxLen) t = '${t.substring(0, quoteMaxLen)}…';
    pendingQuotes.add(Quote(t, q.source));
    _onDraftChanged();
    _notify();
    return true;
  }

  void removePendingQuote(int i) {
    if (i < 0 || i >= pendingQuotes.length) return;
    pendingQuotes.removeAt(i);
    _onDraftChanged();
    _notify();
  }

  /// 把一条已发出的消息原文还原到输入框:引用块拆回 chip(其余文字原样,含
  /// `[附件]` 行);append = 追加到现有输入之后(撤回排队),否则覆盖(编辑重发)。
  /// 服务端展开过的 skill 块(`/skill:x` 落盘后是整段 SKILL.md)还原成 tag + 参数
  void restoreToInput(String raw, {bool append = false}) {
    var src = raw;
    final sm = _skillBlockRe.firstMatch(src);
    if (sm != null) {
      final name = sm.group(1)!;
      selectedSkill = _skillByName(name) ?? SkillInfo(name: name);
      src = sm.group(2) ?? '';
    }
    final s = splitQuotes(src);
    for (final q in s.quotes) {
      addQuote(q, force: true);
    }
    final body = s.text.trim();
    if (!append || input.text.isEmpty) {
      input.text = body;
    } else if (body.isNotEmpty) {
      input.text = '${input.text}\n$body';
    }
    input.selection = TextSelection.collapsed(offset: input.text.length);
  }

  // ---- skill 联想 ----

  /// 首次输入 / 时懒加载;60s TTL,过期后台刷新(stale-while-revalidate)
  Future<void> ensureSkills() async {
    if (api == null) return;
    final fresh =
        skillsAt != null &&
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
      if (skills.isEmpty && !_disposed) notice = AppNotice('技能列表加载失败,再输一次 / 可重试');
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
    curPath = null; // 回到未创建态:旧会话的文件路径不得再被 _safeCurPath 采信
    sessionName = temp ? '临时会话' : '新会话';
    this.temp = temp;
    openCwd = null;
    _refreshScripts(); // 临时/常规会话 cwd 不同,按钮跟着换
    _resetStreamState();
    // 会话态的模型/思考随会话结束;最近选择暂存到 pending,否则残留的 curModel
    // 会遮住新选择(chip 与弹层高亮都读 curModel ?? pending),看起来像点了没反应
    pendingModel ??= curModel;
    pendingThink ??= (curThink?.isNotEmpty == true ? curThink : null);
    curModel = null;
    curThink = null;
    thinkLevels = [];
    _clearTranscript();
    pendingImages.clear();
    pendingFiles.clear();
    pendingQuotes.clear();
    busy = false;
    connected = false;
    seenOpen = false;
    _snapshotOk = false;
    _notify();
    await restoreDraft(); // 新会话草稿键为 draft.new;临时会话为 draft.temp
  }

  // ---- 工作区切换 ----

  /// 切换工作目录:记录最近 → 恢复该目录最近活跃会话(没有则新会话)。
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
    _snapshotOk = false;
    busy = false;
    _appliedCwd = cwd;
    _touchCwd(cwd);
    _refreshScripts();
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

  /// 彻底删除工作区后抹掉客户端记忆:cwd 留在 recentCwds/lastSession 时,
  /// 工作区列表的 recent 兜底会让删干净的目录又以空条目回到「最近」
  void forgetWorkspace(String cwd) {
    final had = recentCwds.remove(cwd);
    final hadLast = lastSession.remove(cwd) != null;
    if (had || hadLast) {
      unawaited(_persistProfile());
      _notify();
    }
  }

  /// 按 cwd 恢复现场:最近活跃的会话优先——正在运行的直接跟过去;
  /// 最近一分钟内有动静的(如刚在 CLI/别的设备聊过)也跟过去;
  /// 否则优先上次打开的会话;无记录或记录已失效则进该目录最近一次
  /// 会话(服务端按修改时间倒序);目录空/列表拉不到才开新会话
  Future<void> _restoreLastSession(String cwd) async {
    final gen = _sessGen;
    final path0 = lastSession[cwd];
    try {
      final r = await api!.get('/api/sessions', {'cwd': cwd});
      if (_disposed || gen != _sessGen) return;
      final list = (r['sessions'] ?? []) as List;
      Map? hit;
      // 活跃优先:任务正在跑的会话,进来就能看到进度(列表可能多条在跑,取最近)
      for (final s in list) {
        if (s is Map && s['running'] == true) {
          hit = s;
          break;
        }
      }
      // 列表首条(修改时间最新)一分钟内有动静也算活跃;
      // abs 兼容端机时钟略快于服务器导致的小幅负差
      if (hit == null && list.isNotEmpty) {
        final s = list.first as Map;
        final m = DateTime.tryParse('${s['modified'] ?? ''}');
        if (m != null &&
            DateTime.now().difference(m).inMilliseconds.abs() <=
                kActiveSessionMs) {
          hit = s;
        }
      }
      if (hit == null && path0 != null && path0.isNotEmpty) {
        for (final s in list) {
          if (s is Map && s['path'] == path0) {
            hit = s;
            break;
          }
        }
      }
      hit ??= list.isEmpty ? null : (list.first as Map); // 进最近一次会话
      if (hit != null) {
        final hs = (hit['settledAt'] ?? 0) as num;
        await useSession(
          hit['id'] as String,
          (hit['name'] ?? '') as String,
          running: hit['running'] == true,
          cwd: cwd,
          path: hit['path'] as String?,
          settledAt: hs > 0 ? hs.toInt() : null,
        );
        return;
      }
      if (path0 != null && path0.isNotEmpty) {
        lastSession.remove(cwd); // 目录已无会话,清失效记录
        unawaited(_persistProfile());
      }
    } catch (_) {} // 列表拉不到就走新会话
    if (_disposed || gen != _sessGen) return; // 已切走:别动新工作区的状态
    await newSession();
  }

  /// 预热服务端工作区列表(派生扫描 + 30s 缓存),首次打开弹层不用等;顺带记下 home
  Future<void> prefetchWorkspaces() async {
    try {
      final r = await api?.get('/api/workspaces', {
        'recent': jsonEncode(recentCwds),
      });
      final home = r?['home'];
      if (home is String && home.isNotEmpty && home != serverHome) {
        serverHome = home;
        notifyListeners();
      }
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
    int? settledAt, // 列表行带来的收尾时间:进入即推 seen 账本(未读基准)
  }) async {
    final gen = ++_sessGen; // 后续每个 await 后都检查代际:用户已切走就不再抢写状态
    if (temp != null) this.temp = temp;
    var profileDirty = false;
    if (cwd != null && cwd.isNotEmpty) {
      openCwd = cwd;
      _refreshScripts();
      // 进入某工作区的历史会话 = 切到那个工作区:之后新建的会话也落在这里。
      // 临时会话不算工作区,不动 settings.cwd
      if (!this.temp && cwd != settings.cwd) {
        settings.cwd = cwd;
        _touchCwd(cwd);
        profileDirty = true;
      }
    }
    if (path != null && path.isNotEmpty && !this.temp) {
      // 记录该工作区上次打开的会话(临时会话不记:tempCwd 不是工作区)
      lastSession[cwd != null && cwd.isNotEmpty ? cwd : settings.cwd] = path;
      profileDirty = true;
    }
    if (profileDirty) unawaited(_persistProfile());
    rTimer?.cancel();
    rTimer = null;
    rTries = 0;
    sseSub?.cancel();
    cancelSse?.call();
    sessionId = id;
    sessionName = name;
    if (path != null && path.isNotEmpty) curPath = path;
    if (_markSeen(id, settledAt: settledAt)) unawaited(_persistSeen());
    if (notices.any((n) => n.sid == id)) {
      // 人已经点进这个会话:它的未读完成通知就地清掉(看着的会话不用再提醒)
      notices.removeWhere((n) => n.sid == id);
      _notify();
      unawaited(_persistNotices());
    }
    if (!keepLocal) {
      // 进入已有会话:丢弃新会话期暂存的选择,以会话自身的模型/思考为准
      pendingModel = null;
      pendingThink = null;
      _clearTranscript();
    }
    busy = running; // 进入即对齐真实运行状态,不赌 hello 时序
    connected = false;
    seenOpen = false;
    _snapshotOk = false;
    historyFailed = false;
    _resetStreamState();
    _notify();
    // 先订阅(开始暂存事件)再拉快照,快照后按 seq 门统一应用:订阅→快照间隙不再丢事件
    if (!keepLocal) {
      _subscribeSse();
      await _syncSnapshot();
    } else {
      // 懒创建首发:本地 transcript 即真相,不拉快照;hello 的 lastSeq 作序号基线
      _subscribeSse();
      _drainBuffer();
      // 首个 _open 也不补拉:此刻服务端可能还没落盘刚发的用户消息,拉了反而抹掉气泡
      _snapshotOk = true;
    }
    if (_disposed || gen != _sessGen) return;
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

  /// 全局事件流:别的会话完成任务时提醒(当前会话由自身 done 事件处理);
  /// 附带决策卡提醒:后台会话挂起提问时记入 bgAsks(AppBar 警示点),resolve/task_done 摘除
  void _watchGlobal() {
    gSub?.cancel();
    gCancel?.call();
    gRetry?.cancel();
    gConnected = false;
    final g = api!.globalEvents();
    gCancel = g.cancel;
    gSub = g.events.listen(
      (ev) {
        if (ev['t'] == 'hello') {
          gConnected = true;
          // 重连/首连对齐:hello 带各会话仍待答的决策卡快照(旧服务端不带 asks → 跳过,维持旧行为)
          if (ev.containsKey('asks')) _reconcileBgAsks(ev['asks'] as List);
          unawaited(_sweepUnread()); // 重连扫描:补出断线(App 关着/后台被杀)期间收尾的任务
          return;
        }
        // AI 刚写了 / 用户改了 .agents/scripts:按钮菜单自动刷新(服务端已按签名去重)
        if (ev['t'] == 'scripts_changed') {
          _refreshScripts(force: true);
          return;
        }
        final gid = ev['id'];
        if (ev['t'] == 'ui_request' && gid is String && gid != sessionId) {
          final title = (ev['title'] ?? '') as String;
          if (bgAsks[gid] != title) {
            bgAsks[gid] = title;
            final meta = bgAskMeta[gid] = {
              'reqId': (ev['reqId'] ?? '') as String,
              'cwd': (ev['cwd'] ?? '') as String,
              'path': (ev['path'] ?? '') as String,
            };
            Notifier.showAsk(
              sessionKey: gid,
              title: title,
              payload: [
                gid,
                meta['reqId'],
                meta['cwd'],
                meta['path'],
              ].join('|'),
            );
            _notify();
          }
          return;
        }
        if (ev['t'] == 'ui_resolve' && gid is String) {
          if (bgAsks.remove(gid) != null) {
            bgAskMeta.remove(gid);
            Notifier.cancelAsk(gid);
            _notify();
          }
          return;
        }
        if (ev['t'] == 'task_done' && gid is String && gid != sessionId) {
          bgAsks.remove(gid); // 任务收尾时卡必然已解决(模型不答不继续),警示点同步摘除
          if (bgAskMeta.remove(gid) != null) Notifier.cancelAsk(gid);
          final at = (ev['at'] ?? 0) as num;
          _recordTaskDone(
            gid,
            name: ev['name'] as String?,
            cwd: ev['cwd'] as String?,
            path: ev['path'] as String?,
            aborted: ev['aborted'] == true,
            at: at > 0 ? at.toInt() : null,
          );
        }
      },
      onError: (_) => _retryGlobal(),
      onDone: _retryGlobal,
    );
  }

  void _retryGlobal() {
    if (_disposed) return;
    gConnected = false;
    gSub?.cancel();
    gCancel?.call();
    gRetry?.cancel();
    gRetry = Timer(const Duration(seconds: 10), _watchGlobal);
  }

  /// 全局流(重)连后按服务端快照对齐后台决策卡:断线期间错过的 ui_request 补上、
  /// 错过的 ui_resolve/task_done 摘掉。当前会话的卡走自身事件流,不计入徽标
  void _reconcileBgAsks(List asks) {
    final seen = <String>{};
    var changed = false;
    for (final a in asks.cast<Map<String, dynamic>>()) {
      final id = a['id'];
      if (id is! String || id == sessionId) continue;
      seen.add(id);
      final title = (a['title'] ?? '') as String;
      if (bgAsks[id] == title && bgAskMeta.containsKey(id)) continue;
      final isNew = !bgAsks.containsKey(id);
      bgAsks[id] = title;
      final meta = bgAskMeta[id] = {
        'reqId': (a['reqId'] ?? '') as String,
        'cwd': (a['cwd'] ?? '') as String,
        'path': (a['path'] ?? '') as String,
      };
      if (isNew && _gSawHello) {
        // 重连补回的卡才弹通知;首连 hello 只补徽标(启动时静默)
        Notifier.showAsk(
          sessionKey: id,
          title: title,
          payload: [id, meta['reqId'], meta['cwd'], meta['path']].join('|'),
        );
      }
      changed = true;
    }
    for (final id in bgAsks.keys.toList()) {
      if (seen.contains(id)) continue;
      bgAsks.remove(id);
      bgAskMeta.remove(id);
      Notifier.cancelAsk(id);
      changed = true;
    }
    _gSawHello = true;
    if (changed) _notify();
  }

  /// 后台(或其他工作区)会话收尾:记入通知托盘(铃铛),不再弹 SnackBar。
  /// [at] 为服务端收尾时钟(与 jsonl 标记行同源):入托盘并推 seen,冷启动扫描才不会重复报同一条
  Future<void> _recordTaskDone(String id,
      {String? name, String? cwd, String? path, bool aborted = false, int? at}) async {
    var n = (name != null && name.isNotEmpty) ? name : '';
    if (n.isEmpty) {
      // 老服务端不带 name:按会话列表反查(仅打开过的会话拿得到)
      try {
        final r = await api!.get('/api/sessions', {'cwd': cwd ?? _cwd});
        final hit = ((r['sessions'] ?? []) as List)
            .where((s) => s['id'] == id)
            .firstOrNull;
        if (hit?['name'] != null) n = hit!['name'] as String;
      } catch (_) {}
    }
    if (_disposed) return;
    final ts = at ?? DateTime.now().millisecondsSinceEpoch;
    _addNotice(NoticeEntry(
      sid: id,
      cwd: (cwd != null && cwd.isNotEmpty) ? cwd : _cwd,
      path: path,
      name: n,
      ts: ts,
      aborted: aborted,
    ));
    _settledAt[id] = ts;
    _settledAborted[id] = aborted;
    if (_markSeen(id, settledAt: ts)) unawaited(_persistSeen());
  }

  /// 当前会话自然收尾:人不在前台也记进托盘(前台时用户全程看着,无需提醒)
  void _recordSelfDone() {
    final lc = WidgetsBinding.instance.lifecycleState;
    if (lc == null || lc == AppLifecycleState.resumed) return;
    final sid = sessionId;
    if (sid == null) return;
    final ts = DateTime.now().millisecondsSinceEpoch;
    _addNotice(NoticeEntry(
      sid: sid,
      cwd: _cwd,
      path: _safeCurPath,
      name: sessionName,
      ts: ts,
    ));
    _settledAt[sid] = ts;
    _settledAborted[sid] = false;
    if (_markSeen(sid, settledAt: ts)) unawaited(_persistSeen());
  }

  /// 当前会话文件路径:仅当与 lastSession 一致(= 该 cwd 的恢复现场)才可信;
  /// 不一致说明 curPath 已过期,宁缺勿错(跳转退化为按 id 匹配)
  String? get _safeCurPath {
    final p = curPath;
    if (p == null || p.isEmpty) return null;
    return lastSession[_cwd] == p ? p : null;
  }

  /// 记一条(或合并到同会话条目):置顶、计数累加、持久化
  void _addNotice(NoticeEntry e) {
    final i = notices.indexWhere((n) => n.sid == e.sid);
    if (i >= 0) {
      final old = notices[i];
      notices[i] = NoticeEntry(
        sid: e.sid,
        cwd: e.cwd.isNotEmpty ? e.cwd : old.cwd,
        path: (e.path != null && e.path!.isNotEmpty) ? e.path : old.path,
        name: e.name.isNotEmpty ? e.name : old.name,
        count: old.count + e.count,
        ts: e.ts,
        aborted: e.aborted,
      );
      final bump = notices.removeAt(i);
      notices.insert(0, bump); // 置顶:最近完成的排最上
    } else {
      notices.insert(0, e);
      if (notices.length > noticeMax) {
        notices.removeRange(noticeMax, notices.length); // 丢最旧
      }
    }
    _notify();
    unawaited(_persistNotices());
  }

  /// 单条标记已读(面板左滑/后续交互):推进 seen(扫描不重报)+ 移出托盘
  void markNoticeRead(String sid, int ts) {
    if (_markSeen(sid, settledAt: ts)) unawaited(_persistSeen());
    if (!notices.any((n) => n.sid == sid)) return;
    notices.removeWhere((n) => n.sid == sid);
    _notify();
    unawaited(_persistNotices());
  }

  /// 全部已读:逐条推 seen 后清空托盘
  void markAllNoticesRead() {
    var dirty = false;
    for (final n in List.of(notices)) {
      if (_markSeen(n.sid, settledAt: n.ts)) dirty = true;
    }
    if (dirty) unawaited(_persistSeen());
    if (notices.isEmpty) return;
    notices.clear();
    _notify();
    unawaited(_persistNotices());
  }

  Future<void> _persistNotices() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('notices.${settings.serverUrl}', encodeNotices(notices));
  }

  /// 启动/切服务器后换载该服务器的托盘;加载途中已收到的内存条目按 sid 保留(较新);
  /// 同时载入未读账本并触发一次冷启动扫描(补出 App 关着时完成的任务)
  Future<void> _ensureNoticesLoaded() async {
    final url = settings.serverUrl;
    if (url.isEmpty || _noticesServer == url) return;
    _noticesServer = url;
    _unreadReady = false;
    final p = await SharedPreferences.getInstance();
    final stored = decodeNotices(p.getString('notices.$url'));
    final hadSeenKey = p.containsKey('seen.$url'); // 键不存在 = 首次:本轮扫描只建基线不报未读
    _seen
      ..clear()
      ..addAll(decodeSeen(p.getString('seen.$url')));
    if (_disposed) return;
    final mem = List<NoticeEntry>.of(notices);
    final sids = {for (final n in mem) n.sid};
    notices
      ..clear()
      ..addAll(mem)
      ..addAll([for (final n in stored) if (!sids.contains(n.sid)) n]);
    if (notices.length > noticeMax) {
      notices.removeRange(noticeMax, notices.length);
    }
    _unreadReady = true; // 账本就绪,扫描可以跑了
    _notify();
    unawaited(_sweepUnread(baseline: !hadSeenKey));
  }

  /// 冷启动/全局重连扫描:拉各工作区会话列表,凡 settledAt > seen[sid] 的会话
  /// 合并进托盘——这就是「App 关着时完成的任务」的唯一来源。
  /// [baseline] 为真(首次换载该服务器)时只把当前各会话的 settledAt 写进 seen 建基线,
  /// 不报未读:避免升级首日所有历史会话全部冒出来
  Future<void> _sweepUnread({bool baseline = false, bool force = false}) async {
    final api = this.api;
    if (api == null || _disposed || !_unreadReady || _sweeping) return;
    final gen = _sessGen;
    final now = DateTime.now().millisecondsSinceEpoch;
    // 节流只拦常规重连扫描;基线(首次建账)和测试 force 不受限——
    // 基线被节流掉会让空 seen 窗口把全部历史会话误报成未读
    if (!baseline && !force && now - _lastSweepAt < _sweepMinGapMs) return;
    _lastSweepAt = now;
    _sweeping = true;
    try {
      final cwds = <String>{
        if (settings.cwd.isNotEmpty) settings.cwd,
        ...recentCwds,
      };
      var dirty = false;
      for (final cwd in cwds.take(8)) {
        final List list;
        try {
          final r = await api.get('/api/sessions', {'cwd': cwd});
          list = (r['sessions'] ?? []) as List;
        } catch (_) {
          continue; // 单个工作区拉不到不影响其余
        }
        if (_disposed || gen != _sessGen) return;
        for (final s in list.cast<Map>()) {
          final sid = s['id'] as String?;
          final at = (s['settledAt'] ?? 0) as num;
          if (sid == null || sid.isEmpty || at <= 0) continue;
          final atMs = at.toInt();
          _settledAt[sid] = atMs;
          _settledAborted[sid] = s['settledAborted'] == true;
          if (baseline) {
            if (atMs > (_seen[sid] ?? 0)) {
              _seen[sid] = atMs;
              dirty = true;
            }
            continue; // 基线轮不报未读
          }
          if (atMs <= (_seen[sid] ?? 0)) continue; // 看过了
          if (s['running'] == true) continue; // 还在跑的不算「有结果没看过」(列表红点在管)
          // 托盘里已有同会话且不旧于此收尾的条目 → 不重复计数
          final old = notices.where((n) => n.sid == sid).firstOrNull;
          if (old != null && old.ts >= atMs) continue;
          _addNotice(NoticeEntry(
            sid: sid,
            cwd: (s['cwd'] ?? cwd) as String? ?? cwd,
            path: (s['path'] ?? '') as String? ?? '',
            name: (s['name'] ?? '') as String? ?? '',
            ts: atMs,
            aborted: _settledAborted[sid] ?? false,
          )); // _addNotice 自行落盘托盘;seen 不动(看过与否由进会话/task_done 事件推进)
        }
      }
      // 扫描尾部:当前会话若此刻在列表里查到了更晚的 settledAt,人正在里面看,直接推 seen
      final cur = sessionId;
      if (!baseline && cur != null) {
        final at = _settledAt[cur] ?? 0;
        if (at > (_seen[cur] ?? 0)) {
          _seen[cur] = at;
          dirty = true;
        }
      }
      if (dirty) unawaited(_persistSeen());
    } finally {
      _sweeping = false;
    }
  }

  /// 推进未读账本:settledAt 已知用服务端时钟;未知(如懒创建)不动,等扫描补齐。
  /// 返回是否真的推进了(供调用方决定是否落盘)
  bool _markSeen(String sid, {int? settledAt}) {
    final at = settledAt ?? _settledAt[sid] ?? 0;
    if (at <= 0 || at <= (_seen[sid] ?? 0)) return false;
    _seen[sid] = at;
    return true;
  }

  Future<void> _persistSeen() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('seen.${settings.serverUrl}', encodeSeen(_seen));
  }

  /// 测试入口:绕过节流立即扫描一次
  @visibleForTesting
  Future<void> debugSweepUnread() => _sweepUnread(force: true);

  void _subscribeSse() {
    // 订阅即开始暂存事件:hello 与快照之间不丢事件,快照对齐后按 seq 门统一应用
    _buffering = true;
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
    final gen = _sessGen;
    // 404 = 服务端可达但内存里没这个会话(重启/TTL 回收/另一端删除):第一级就按文件找回,不必空转两级;
    // 连接层失败 = 服务端不可达:探测也是白等(GET 最长 ~20s),直接退避重连
    final gone = err is SseHttpException && err.status == 404;
    final unreachable = err is SseUnreachable;
    final d = [2, 3, 5, 8, 13, 21, 30][rTries < 6 ? rTries : 6];
    rTimer = Timer(Duration(milliseconds: reconnectBackoffMs * d), () async {
      rTimer = null;
      if (_disposed || gen != _sessGen) return; // 排队期间切了会话:新会话自带订阅
      // 连不上但服务端可达:多为服务重启丢了内存会话 → 按文件找回
      if ((gone || (!unreachable && rTries >= 2)) && await _tryRevive()) return;
      if (_disposed || gen != _sessGen)
        return; // revive 期间切了会话:别给新会话 rTries++/重订阅
      rTries++;
      reconnect();
    });
  }

  /// 服务端丢了内存会话(重启/TTL 回收/另一端删除)时按 cwd+path 找回并重开。
  /// 进入时冻结代际与会话 id:每个 await 后检查,用户已切走就不再碰新会话的状态。
  /// 返回 true 让阶梯停手(已恢复,或新会话有自己的订阅);false 继续退避重连
  Future<bool> _tryRevive() async {
    final gen = _sessGen, sid = sessionId, cwd = _cwd, name = sessionName;
    if (sid == null) return false;
    bool stale() => _disposed || gen != _sessGen || sessionId != sid;
    try {
      final r = await api!.get('/api/sessions', {'cwd': cwd});
      if (stale()) return true;
      Map<String, dynamic>? hit;
      for (final s
          in ((r['sessions'] ?? []) as List).cast<Map<String, dynamic>>()) {
        if (s['id'] == sid) {
          // 用冻结的 sid:此刻 sessionId 可能已是用户刚切过去的新会话
          hit = s;
          break;
        }
      }
      if (hit == null) {
        error('会话已不在服务端（已删除或服务端已重启），请新建会话');
        sessionId = null;
        sessionName = '新会话';
        connected = false;
        busy = false;
        _clearTranscript();
        _notify();
        return true;
      }
      final nr = await api!.post('/api/sessions', {
        'cwd': cwd,
        'path': hit['path'],
      });
      if (stale()) return true;
      ErrorLog.add('服务端重启，已按文件恢复会话');
      await useSession(
        nr['id'] as String,
        name,
        running: nr['running'] == true,
        cwd: cwd,
        path: hit['path'] as String?,
      );
      return true;
    } catch (_) {
      return stale(); // 服务端仍不可达 → false 继续退避;已切走 → true 停阶梯
    }
  }

  void reconnect() {
    if (sessionId == null || connected || _disposed) return;
    sseSub?.cancel();
    cancelSse?.call();
    _subscribeSse();
  }

  /// 切回前台时若已断线,立即重连不等退避(会话流与全局流各看各的在线标志)
  void reconnectNow() {
    if (!connected && sessionId != null) {
      rTimer?.cancel();
      rTimer = null;
      reconnect();
    }
    if (!gConnected && api != null && !_disposed) {
      gRetry?.cancel();
      gRetry = null;
      _watchGlobal();
    }
  }

  bool _queueJustSynced = false; // 重连对齐后:首个队列事件只裁剪不落气泡(消息已在拉回的历史里)

  Timer? _resyncTimer; // 快照同步失败退避重试
  int _resyncTries = 0;

  /// 退避基值(毫秒):正式 2s 起步,测试可调小
  int resyncBackoffMs = 2000;

  /// 快照拉取失败后按 2/4/8/15s… 退避重拉,直到成功;代际门保证旧尝试自动作废。
  /// 背景:恢复期遇到本机 CPU 饥饿(如跑 flutter test)或弱网,10s 超时×重试一次
  /// 仍失败,历史会永远空白且无任何提示 —— 这里保证最终一致。
  void _scheduleResync() {
    _resyncTimer?.cancel();
    if (_disposed || sessionId == null) return;
    if (_resyncTries >= 6) {
      ErrorLog.add('快照同步失败,已停止重试(重新进入会话可恢复)');
      historyFailed = true;
      _notify();
      return;
    }
    final d = Duration(
      milliseconds: resyncBackoffMs << (_resyncTries < 5 ? _resyncTries : 5),
    );
    _resyncTries++;
    _resyncTimer = Timer(d, () {
      if (_disposed || sessionId == null) return;
      _buffering = true; // 重试拉取期间事件先暂存,拉到后按 seq 门统一应用,不丢窗口内事件
      unawaited(_syncSnapshot());
    });
  }

  /// 历史载入失败后手动重试:清零退避计数,重新拉快照(期间事件照旧暂存)
  void retryHistory() {
    if (sessionId == null || _syncInFlight > 0) return;
    historyFailed = false;
    _resyncTries = 0;
    _buffering = true;
    _notify();
    unawaited(_syncSnapshot());
  }

  void _drainBuffer() {
    _buffering = false;
    final buf = List<Map<String, dynamic>>.of(_buf);
    _buf.clear();
    for (final ev in buf) {
      onEvent(ev); // 复用 seq 门:快照已含的旧事件在此被丢弃
    }
  }

  /// 快照对齐(首次进入 + 重连共用):拉消息+lastSeq,暂存事件按 seq 门统一应用。
  /// 服务端先取 messages 再取 lastSeq → seq>lastSeq 的事件都可安全重放;
  /// 快照里正在流式的半截消息标回 streaming,后续 delta 续接不另起一条
  Future<void> _syncSnapshot() async {
    final gen = ++_syncGen;
    final myGen = _sessGen;
    final id = sessionId;
    if (id == null || api == null) {
      _drainBuffer();
      return;
    }
    _syncInFlight++;
    try {
      final r = await api!.get('/api/sessions/$id/messages');
      if (_disposed || myGen != _sessGen || gen != _syncGen) return; // 更新的同步接管
      // 排队中的消息未落盘,快照里看不到:先留着,等首个 queue 事件对齐裁剪
      final kept = List<String>.of(pendingQ);
      _clearTranscript();
      pendingQ.addAll(kept);
      loadHistory(r['messages'] as List);
      _lastSeq = ((r['lastSeq'] ?? 0) as num).toInt();
      // 决策卡快照:断线重连/重进会话恢复挂起的提问;读序在 lastSeq 之后,窗口内
      // 重复投递的 ui_request 由 SSE 重放路径按同 id 覆盖,内容一致不闪
      final pu = (r['pendingUi'] ?? const []) as List;
      pendingReq = pu.isNotEmpty && pu.first is Map
          ? UiRequest.fromJson((pu.first as Map).cast<String, dynamic>())
          : null;
      pendingReqLive = false; // 快照里的卡不是现场来的:剩余时间按 deadline 折算
      pendingReqHeld = false;
      _resyncTimer?.cancel();
      _resyncTries = 0;
      _snapshotOk = true;
      historyFailed = false;
      if (r['running'] == true) {
        for (final it in items.reversed) {
          if (it is AssistantMsg) {
            it.streaming = true; // 快照含当前轮半截消息:标回流式,delta 续接
            break;
          }
        }
      }
      _queueJustSynced = true;
      _notify();
    } catch (e) {
      // 快照拉不到(网络抖动/机器负载饿死事件循环):退化为按 hello 的 lastSeq
      // 直接放行暂存事件,并安排退避重试 —— 否则恢复阶段会静默空 transcript 且永不自愈。
      // 只给仍是当前代际的会话排重试:被更新一次同步接管的失败不该再排一次重建
      if (!_disposed && myGen == _sessGen && gen == _syncGen) _scheduleResync();
    } finally {
      _syncInFlight--;
    }
    if (_disposed || myGen != _sessGen || gen != _syncGen) return;
    _drainBuffer();
  }

  void onEvent(Map<String, dynamic> ev) {
    // 暂存窗口('_open' 除外,它要立即触发重连对齐):事件在快照后按 seq 门统一应用
    if (_buffering && ev['t'] != '_open') {
      _buf.add(ev);
      return;
    }
    try {
      _handleEvent(ev);
    } catch (e, st) {
      // 单条事件解析失败只记日志,不拖垮整条 SSE 订阅
      ErrorLog.add('事件处理失败 (${ev['t']}): $e\n$st');
    }
  }

  void _handleEvent(Map<String, dynamic> ev) {
    final t = ev['t'] as String;
    // seq 门:快照已含的旧事件(seq≤lastSeq)直接丢弃,重放/重复投递免疫
    final sq = ev['seq'];
    if (sq is num) {
      final s = sq.toInt();
      if (s <= _lastSeq) return;
      _lastSeq = s;
    }
    if (t == '_open') {
      final wasDown = !connected && seenOpen;
      connected = true;
      rTries = 0;
      rTimer?.cancel();
      rTimer = null;
      _notify();
      // 新连接 = 新的快照预算:之前离线期间耗尽的重试次数不该让这次对齐只剩一次机会
      _resyncTries = 0;
      if (wasDown) {
        ErrorLog.add('已重连');
        unawaited(_syncSnapshot()); // 订阅时已开暂存,对齐后统一应用
      } else if (!_snapshotOk && _syncInFlight == 0) {
        // 首连但快照还没对齐过(进会话时的快照预算已耗尽/仍在退避):借这次连接补拉,
        // 否则显示已连接却永久空 transcript。订阅时可能已放行过暂存,这里重新开暂存
        _buffering = true;
        unawaited(_syncSnapshot());
      }
      seenOpen = true;
      return;
    }
    if (t == 'hello') {
      // 重连时以服务端为准双向对齐:任务已结束(如断线期间完成)则解锁,仍在跑则切终止态
      final b = ev['busy'] == true;
      _syncQueue(((ev['queued'] ?? 0) as num).toInt());
      // 本订阅起点即序号基线:keepLocal(无快照)路径靠它挡旧事件
      final ls = (ev['lastSeq'] ?? 0) as num;
      if (ls.toInt() > _lastSeq) _lastSeq = ls.toInt();
      if (b != busy) {
        busy = b;
        _notify();
      }
    } else if (t == 'busy') {
      // 轮次真开始(服务端 runPrompt):修新会话首条消息 busy 被 useSession/hello 冲掉的窗口
      if (!busy) {
        busy = true;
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
        _notify();
      }
    } else if (t == 'delta') {
      final a = streamMsg();
      a.thinkOpen = false;
      a.text += ev['text'] as String;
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
      _notify();
    } else if (t == 'tool_end') {
      findTool(ev['id'] as String)?.running = false;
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
      final now = DateTime.now().millisecondsSinceEpoch;
      // 轮终点走服务端时间轴(起点 ts + 模型耗时),老服务端没带 durationMs 就用客户端钟
      // 加已估的钟差兜底
      final mTs = m['ts'];
      final mDur = m['durationMs'];
      int endTs;
      if (mTs is num && mDur is num) {
        endTs = mTs.toInt() + mDur.toInt();
        _estimateSkew(endTs);
      } else {
        endTs = now + serverSkewMs;
      }
      a
        ..text = text
        ..thinking = thinking
        ..thinkOpen = false
        ..usage = (ev['usage'] ?? m['usage']) as Map<String, dynamic>?
        ..endTs = endTs
        ..streaming = false;
      _applyStopNote(a, m);
      // tool calls from the final message (dedupe vs toolcall_end events)
      _toolsFromMsg(a, m, dedupe: true);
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
      _applyToolResult(
        m,
        hostOf: () =>
            _streamingTurn() ??
            (items.isNotEmpty && items.last is AssistantMsg
                ? items.last as AssistantMsg
                : _defaultToolHost()),
      );
      _notify();
    } else if (t == 'queue') {
      // followUp 队列变化:轮到的挂起消息开跑,此刻才落进气泡
      _syncQueue(((ev['n'] ?? 0) as num).toInt());
    } else if (t == 'user') {
      _onUserEcho(ev);
    } else if (t == 'ui_request') {
      // 决策卡:快照+重放可能同 id 重复投递,同 id 直接覆盖,内容一致无闪烁
      final req = ev['req'];
      if (req is Map) {
        final same = pendingReq?.id == req['id'];
        pendingReq = UiRequest.fromJson(req.cast<String, dynamic>());
        if (!same) {
          pendingReqLive = true; // 现场到达:倒计时从满格起
          pendingReqHeld = false;
        }
        _notify();
      }
    } else if (t == 'ui_hold') {
      // 服务端撤了这张卡的倒计时(本机/另一端碰卡):一起转手动,不再自己到期应答
      if (pendingReq != null && ev['id'] == pendingReq!.id && !pendingReqHeld) {
        pendingReqHeld = true;
        _notify();
      }
    } else if (t == 'ui_resolve') {
      // 唯一终态摘卡:选项/自定义 value、取消、24h 兕底、生命周期 settle 都走这里;
      // 非本卡的 resolve(跨会话/迟到旧卡)直接忽略,reqId 免疫旧回调
      if (pendingReq != null && ev['id'] == pendingReq!.id) {
        if (ev['auto'] == true && pendingReqLive) {
          // 服务端倒计时到点:卡上推荐项闪一下再收(让用户看见选了哪个);非现场/其他端直接摘
          final gone = pendingReq!.id;
          Future<void>.delayed(const Duration(milliseconds: 450), () {
            if (_disposed || pendingReq?.id != gone) return;
            pendingReq = null;
            _notify();
          });
        } else {
          pendingReq = null;
        }
        _notify();
      }
    } else if (t == 'done') {
      _recordSelfDone(); // 不在前台时也记入通知托盘
      _finishTurn();
    } else if (t == 'error') {
      // 轮次级失败:按收尾收敛(队列还有活时保持运行态),不再粗暴 busy=false
      items.add(ErrorMsg('${ev['message']}'));
      _finishTurn();
    }
  }

  /// 应答决策卡(选项/自定义文本):乐观摘卡,失败按语义恢复。
  /// 410 静默:已被应答/已过期/会话已重开 —— 摘卡本身就是正确终态;
  /// 其他错误恢复卡片可重试。reqId 快照在闭包里,恢复时不会误写新卡
  /// [auto] = 卡上倒计时到点的兜底应答(服务端通常已先到期 → 410 静默)
  Future<void> answerUi(String value, {bool auto = false}) =>
      _answerUi(value: value, auto: auto);

  /// 取消决策卡(✕):同链路,cancelled:true
  Future<void> cancelUi() => _answerUi(cancelled: true);

  /// 转手动:撤掉服务端倒计时,卡继续挂着等用户。不摘卡;
  /// 410 静默(服务端已到期应答,ui_resolve 马上到);其他失败只提示,卡不动
  Future<void> manualUi() async {
    final req = pendingReq;
    final sid = sessionId;
    if (req == null || sid == null || api == null || pendingReqHeld) return;
    pendingReqHeld = true; // 乐观:先停表,失败再提示
    _notify();
    try {
      await _chain(
        () => api!.post('/api/sessions/$sid/ui_response', {
          'id': req.id,
          'manual': true,
        }),
      );
    } on ApiException catch (e) {
      if (_disposed || sessionId != sid || e.status == 410) return;
      notice = AppNotice('改为手动失败（HTTP ${e.status}），倒计时可能仍会继续');
      _notify();
    } catch (e) {
      if (_disposed || sessionId != sid) return;
      notice = AppNotice('改为手动失败，倒计时可能仍会继续');
      _notify();
    }
  }

  Future<void> _answerUi({
    String? value,
    bool cancelled = false,
    bool auto = false,
  }) async {
    final req = pendingReq;
    final sid = sessionId;
    if (req == null || sid == null || api == null) return;
    final body = <String, dynamic>{
      'id': req.id,
      // AC-08:首尾空格自动 trim 后提交
      if (cancelled) 'cancelled': true else 'value': value!.trim(),
      if (auto) 'auto': true,
    };
    pendingReq = null; // 乐观摘卡:发请求前先摘,失败再恢复
    _notify();
    try {
      await _chain(() => api!.post('/api/sessions/$sid/ui_response', body));
    } on ApiException catch (e) {
      if (_disposed || sessionId != sid) return;
      if (e.status == 410) return; // 已被应答/已过期:另一端已处理,静默
      pendingReq = req;
      notice = AppNotice('决策卡提交失败（HTTP ${e.status}），请重试');
      _notify();
    } catch (e) {
      if (_disposed || sessionId != sid) return;
      pendingReq = req;
      notice = AppNotice('决策卡提交失败，请重试');
      _notify();
    }
  }

  // ---- sending ----

  /// 返回 false 表示缺服务器配置,UI 应回退到设置页
  Future<bool> send({bool steer = false}) async {
    final sk = selectedSkill;
    final text = input.text.trim();
    final imgs = List<PendingImage>.of(pendingImages);
    final files = List<PendingFile>.of(pendingFiles);
    final quotes = List<Quote>.of(pendingQuotes);
    // 有 skill tag 时 skill 本身就是内容:空参数也放行,发送键可用的前提
    if (text.isEmpty &&
        imgs.isEmpty &&
        files.isEmpty &&
        sk == null &&
        quotes.isEmpty) {
      return true; // 忙时不拦:发送=排队插队
    }
    if (api == null) return false;
    // skill tag → /skill:name 前缀;SDK 按第一个空格切命令与参数
    // (agent-session.js _expandSkillCommand),args 内可含换行,客户端不发结构化数据
    final cmd = sk == null ? '' : '/skill:${sk.name}';
    // 附件(图片/文件)各占一行 `[附件] <服务器绝对路径>`:图片 AI 用 read 直接看,
    // 其它文件按扩展名选工具读;前缀让 AI 一眼分清附件与正文,气泡也据此渲染
    final body = [
      if (text.isNotEmpty) text,
      for (final p in imgs) '$attachMark ${p.serverPath}',
      for (final f in files) '$attachMark ${f.serverPath}',
    ].join('\n');
    // 引用块在最前(块后自带空行),再正文,再附件行;只有引用时不留尾部空行
    final rest = quotes.isEmpty
        ? body
        : '${serializeQuotes(quotes)}$body'.trimRight();
    final full = cmd.isEmpty
        ? rest
        : rest.isEmpty
        ? cmd
        : '$cmd $rest';
    if (sk != null &&
        text.isEmpty &&
        imgs.isEmpty &&
        files.isEmpty &&
        quotes.isEmpty) {
      notice = AppNotice('已按 ${sk.name} 的指令执行'); // 空参数发出有轻提示,消息不拦
    }
    // SSE 已断时先试探重连(HTTP 可能仍通,POST 会成功,流靠重连补回)
    if (sessionId != null && !connected) {
      rTimer?.cancel();
      rTimer = null;
      reconnect();
    }
    // 草稿键在清空前定格:懒创建期间回调跑的时候 sessionId 可能已变成新 id,
    // 否则 draft.new / draft.temp 删不掉,下次新会话又冒出来
    final draftKey = temp ? 'temp' : (sessionId ?? 'new');
    input.clear();
    // 发出即清草稿(文本 + skill tag + 引用 chip 同步清)
    unawaited(
      SharedPreferences.getInstance().then((p) {
        p
          ..remove('draft.$draftKey')
          ..remove('skill.$draftKey')
          ..remove('quotes.$draftKey');
      }),
    );
    pendingImages.clear();
    pendingFiles.clear();
    pendingQuotes.clear();
    selectedSkill = null;
    // 排队消息不进消息体:先挂到输入栏上方的待发队列,轮到它开跑才落进气泡(插话/首发不受影响)
    // 懒创建在途(_creating)时后续消息也按排队处理:等链轮到它时才有会话可发。
    // 同步段置位:命令链的微任务可能还没跑,后续 send 的同步段就要看到它
    if (sessionId == null) {
      _creating = true;
    }
    final hold = !steer && busy && (sessionId != null || _creating);
    UserMsg? bubble;
    if (hold) {
      pendingQ.add(full);
    } else {
      bubble = UserMsg(full, ts: DateTime.now().millisecondsSinceEpoch)
        ..steered = steer;
      items.add(bubble);
    }
    final wasBusy = busy;
    if (!busy) {
      busy = true;
    }
    // 网络段进命令链：捕获发送瞬间的会话目标，链执行时再解析——懒创建期间的
    // 后续发送到链时能拿到刚建好的会话 id，严格保序、绝不发错会话
    final sessAtSend = sessionId;
    final cwdAtSend = _cwd;
    _notify();
    await _chain(() async {
      try {
        if (sessionId == null) {
          // 执行时再看:前序链项可能已把会话建好,别重复建
          // 先快照用户选择(useSession 普通路径会清 pending;keepLocal 下也统一由这里接管)
          final pm = pendingModel;
          final pt = pendingThink;
          final r = await api!.post('/api/sessions', {'cwd': cwdAtSend});
          final newId = r['id'] as String;
          if (_disposed) {
            sessionId ??= newId; // 已切走:只保证消息进刚建的会话,不再抢写 UI
          } else {
            // keepLocal:不清本地 transcript(刚加的用户气泡不闪没),不拉空历史,不 restoreDraft
            final label = text.isNotEmpty
                ? text
                : (files.isNotEmpty
                      ? files.first.name
                      : '图片'); // 纯附件首发:用文件名当会话名
            await useSession(
              newId,
              temp
                  ? '临时会话'
                  : (label.length > 20 ? '${label.substring(0, 20)}…' : label),
              running: true,
              keepLocal: true,
              path: r['sessionFile'] as String?,
            );
            pendingModel = null;
            pendingThink = null;
            if (pm != null) {
              try {
                await api!.post('/api/sessions/$newId/model', {'id': pm});
                if (!_disposed) {
                  curModel = pm;
                  _notify();
                }
              } catch (_) {}
            }
            if (pt != null) {
              try {
                await api!.post('/api/sessions/$newId/thinking', {'level': pt});
              } catch (_) {}
            }
          }
        }
        _creating = false;
        final target = sessionId; // 链执行时解析:前序懒创建刚建好的会话
        if (target == null) return;
        final r = await api!.post('/api/sessions/$target/message', {
          'text': full,
          if (steer) 'steer': true,
        });
        if (_disposed) return;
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
        _creating = false;
        if (_disposed) return;
        final sameView = sessAtSend == null || sessionId == sessAtSend;
        if (!sameView) {
          ErrorLog.add('发送失败(已切走): $e');
          return;
        }
        // 单条失败:只标记这条+报错,不当掉整个会话运行态(有别于 error())
        if (bubble != null) bubble.failed = true;
        if (hold && pendingQ.isNotEmpty && pendingQ.last == full) {
          pendingQ.removeLast();
        }
        commandError('发送失败: $e');
        if (!wasBusy) busy = false; // 没有其它任务在跑:别把会话卡在运行态
        if (input.text.isEmpty) {
          // 输入框还空着:还原这条消息,可直接改后重发
          if (sk != null && selectedSkill == null) selectedSkill = sk;
          if (pendingImages.isEmpty && imgs.isNotEmpty) {
            pendingImages.addAll(imgs);
          }
          if (pendingFiles.isEmpty && files.isNotEmpty) {
            pendingFiles.addAll(files);
          }
          if (pendingQuotes.isEmpty && quotes.isNotEmpty) {
            pendingQuotes.addAll(quotes);
          }
          input.text = text;
          input.selection = TextSelection.collapsed(offset: input.text.length);
          _onDraftChanged();
        }
        _notify();
      }
    });
    return true;
  }

  Future<void> stop() async {
    if (sessionId == null) return;
    final sid = sessionId!;
    try {
      // 进命令链:中止与并发发送串行,防住 abort 先到、消息后到的乱序
      final r = await _chain(() => api!.post('/api/sessions/$sid/abort'));
      if (_disposed || sessionId != sid) return;
      final requeued = ((r['requeued'] ?? 0) as num).toInt();
      if (requeued > 0) {
        // 服务端已把排队的消息重新入队续跑:保持运行态,等 queue 事件对齐气泡
        _syncQueue(requeued);
      } else {
        _finishTurn(); // 队列还有活时它只换状态；真结束才收敛(done 再到也幂等)
      }
    } catch (e) {
      commandError('终止失败： $e'); // 不再误置 busy=false
    }
  }

  /// 撤回第 i 条排队消息:从服务端 followUp 队列摘除,文本放回输入框(可编辑重发)
  /// 先摘本地再调接口:期间到达的 queue 事件按 FIFO 头对齐,不会把后面的消息误弹进气泡;
  /// 接口失败则回填原 index(恢复与服务端队列对齐)并报错
  Future<void> unqueue(int i) async {
    if (sessionId == null || i < 0 || i >= pendingQ.length) return;
    final sid = sessionId!;
    final text = pendingQ.removeAt(i);
    // 排队原文若带 /skill: 前缀,撤回时还原成 tag,参数文本放回输入框
    SkillInfo? qSkill;
    var body = text;
    final m = _skillCmdRe.firstMatch(text);
    if (m != null) {
      qSkill = _skillByName(m.group(1)!) ?? SkillInfo(name: m.group(1)!);
      body = m.group(2) ?? '';
    }
    _notify();
    try {
      // 进命令链:撤回与发送/中止串行,防服务端队列与并发命令交错
      await _chain(() => api!.delete('/api/sessions/$sid/queue?index=$i'));
    } catch (e) {
      pendingQ.insert(i > pendingQ.length ? pendingQ.length : i, text);
      _notify();
      commandError('$e'); // 撤回失败只报错,不打断正在跑的任务
      return;
    }
    // 先装 tag 再写文本:input 监听器捕获两者,草稿一次写对
    if (qSkill != null) selectedSkill = qSkill;
    restoreToInput(body, append: true); // 引用块拆回 chip,其余文字回输入框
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
      _notify();
      return;
    }
    _syncQueue(0); // 防御:漏掉最后一次 queue 事件也不留挂起尾巴
    busy = false;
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

  // ---- 用户消息回显对齐 ----

  static final _skillCmdRe = RegExp(r'^/skill:(\S+)(?:\s([\s\S]*))?$');
  static final _skillBlockRe = RegExp(
    r'^<skill\b[^>]*\bname="([^"]+)"[^>]*>[\s\S]*?</skill\s*>(?:\s+([\s\S]*))?$',
    caseSensitive: false,
  );

  /// 回显对齐用的归一键:原始命令 `/skill:name 参数` 与 SDK 展开后的
  /// `<skill …>…</skill>\n\n参数` 都归一成 (name, 参数),其余文本按全文比
  static (String, String) _echoKey(String text) {
    final m = _skillCmdRe.firstMatch(text) ?? _skillBlockRe.firstMatch(text);
    if (m == null) return ('', text.trim());
    return (m.group(1)!, (m.group(2) ?? '').trim());
  }

  /// 服务端回显用户消息(SDK 落盘的最终文本):本地气泡在发出时/排队转正时落的是
  /// 原文(`/skill:x 参数`),此刻换成回显文本 → 发出即见 skill 折叠,与重载后一致。
  /// 按 (skill 名, 参数) 归一匹配而不按位置:插话与排队交错时回显次序 ≠ 气泡次序;
  /// 对不上(另一端发的消息、扩展改写过)就不动,维持现状等快照对齐
  void _onUserEcho(Map<String, dynamic> ev) {
    final m = ev['message'];
    if (m is! Map) return;
    final text = (m['text'] ?? '') as String;
    if (text.isEmpty) return;
    final key = _echoKey(text);
    for (var i = items.length - 1; i >= 0; i--) {
      final it = items[i];
      if (it is UserMsg &&
          !it.echoed &&
          !it.failed &&
          _echoKey(it.text) == key) {
        it
          ..text =
              text // 换新实例:气泡缓存按 text 身份判变
          ..ts = m['ts'] is num ? (m['ts'] as num).toInt() : it.ts
          ..echoed = true;
        // 回显与服务端打时间戳几乎同时到达:顺手估钟差(活表起点在服务端时间轴上)
        if (m['ts'] is num) _estimateSkew((m['ts'] as num).toInt());
        _notify();
        return;
      }
    }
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
      commandError('切换失败: $e'); // 弹窗里选模型失败只报错,不打断正在跑的任务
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
      commandError('切换失败: $e');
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

  void removePendingFile(int i) {
    pendingFiles.removeAt(i);
    _notify();
  }

  /// 历史列表里删掉了当前会话 → 回到空态
  void clearAfterDelete() {
    _sessGen++;
    _syncGen++;
    _snapshotOk = false;
    _lastSeq = 0;
    _resyncTimer?.cancel();
    _resyncTries = 0;
    _buf.clear();
    _buffering = false;
    sessionId = null;
    openCwd = null;
    sessionName = '新会话';
    connected = false;
    busy = false;
    _clearTranscript();
    _notify();
  }
}
