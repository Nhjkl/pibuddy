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

import 'api.dart';
import 'deeplink.dart';
import 'error_log.dart';
import 'models.dart';
import 'notices.dart';
import 'notify.dart';
import 'scripts.dart';
import 'notice_ledger.dart';
import 'session_link.dart';
import 'skill_info.dart';
import 'skill_prefs.dart';
import 'transcript.dart';
import 'util.dart';
import 'widget_sync.dart';
import '../store.dart';
import 'settings.dart';

export 'skill_info.dart'; // SkillInfo 随门面一起对外(联想面板/管理页只 import 这里)

part 'chat_commands.dart';
part 'chat_events.dart';

/// 聊天业务逻辑:会话生命周期 / SSE 流与重连 / 发送中止 / 草稿 / 模型与思考等级。
/// UI 层(chat_screen 等)通过 ListenableBuilder 监听 rebuild。
/// 注:类本体只留状态字段、生命周期与门面转发,方法按职责拆到同 library 的两个
/// extension(part):chat_commands.dart(ChatCommands)/ chat_events.dart(ChatEvents);
/// extension 成员不能被 override、对 dynamic 调用不可见、调用方必须 import 本文件才看得见,
/// 所以测试要 override 的 send()/useSession(),以及测试经 dynamic 或只 import fake_server.dart
/// 就调用的 refresh()/pickModel()/pickThink()/unqueue(),留在类本体。
/// 事件 → 气泡的转录归约不依赖本类,单独在 transcript.dart(Transcript)
/// 折叠条锚点:列表坐标系里的位置(列表懒加载,滑远后元素卸载,靠缓存值判断)
class RunStripAnchor {
  final GlobalKey key = GlobalKey();
  double? top; // 折叠条顶部在列表内容中的位置(scroll.pixels 同系)
  double height = 40;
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

  /// 草稿/技能/引用的存储键:懒创建期 sessionId 可能为 null。延迟回调里要
  /// 先取值定格再用,不要存 getter 本身( sessionId 会变)
  String get draftKey => temp ? 'temp' : (sessionId ?? 'new');

  /// 转录归约(事件/快照 → 气泡 + 待发队列):列表状态在 Transcript,这里只留门面与通知
  final Transcript transcript = Transcript();
  List<ChatItem> get items => transcript.items;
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
  Map<String, SkillUsage> skillUsage = const {}; // key -> 本机 Pi 会话里的用量(/ 面板排序、详情「用过几次」)
  DateTime? skillUsageAt; // 60s TTL;与 skills 分开计时——启停 skill 不改变历史用量
  bool busy = false; // a run is streaming
  // 服务端时钟 − 客户端时钟(ms):由用户消息回显/轮结束事件顺手估,折叠条活表用它换算,
  // 手机与 PC 钟差几秒时收敛值不会跳;估不出来按 0
  int serverSkewMs = 0;
  static const _skewLimitMs = 3600 * 1000;

  /// 转录归约不读时钟:落气泡用的时间戳由这里取了传入
  static int _nowMs() => DateTime.now().millisecondsSinceEpoch;

  int queueN = 0; // followUp 排队中的消息数(忙时可继续发)
  /// 排队消息原文:不进气泡,轮到开跑才落盘 UI(items / pendingQ 都是 Transcript 内的
  /// 同一个 List,UI 与测试可直接改)
  List<String> get pendingQ => transcript.pendingQ;
  final Map<UserMsg, RunStripAnchor> strips = {}; // 折叠条定位:缓存列表坐标,滑远卸载后仍可判断
  List<Map<String, String>> models = []; // {id, name, provider}
  final Map<String, int> modelCw = {}; // id -> contextWindow(tokens)
  String? curModel; // active session's model
  String? pendingModel; // model chosen before a session exists
  List<String> thinkLevels = []; // available thinking levels for current model
  String? curThink; // active session's thinking level
  String? pendingThink; // thinking chosen before a session exists
  bool needsSetup = false; // 缺服务器配置,UI 应弹出设置页
  bool _disposed = false;
  int _sessGen = 0; // 会话代际:useSession 的后续异步步骤只在仍是最新代际时生效,防切走后旧会话抢写 UI
  // 会话事件流的生命周期(订阅/重连/找回/快照对齐)在 SessionLink;下面只留 UI 与测试要读写的量
  late final SessionLink link = SessionLink(
    api: () => api!,
    cwd: () => _cwd,
    onChange: _notify,
    onEvent: onEvent,
    onSnapshot: _applySnapshot,
    onGone: _onSessionGone,
    onRevived: (nr, path) => unawaited(
      useSession(
        nr['id'] as String,
        sessionName,
        running: nr['running'] == true,
        cwd: _cwd,
        path: path,
      ),
    ),
  );
  bool get connected => link.connected;
  set connected(bool v) => link.connected = v;
  bool get historyFailed => link.historyFailed;
  // 进入已有会话/重连补拉时历史快照还没到:此时 transcript 为空,UI 用骨架屏占位,
  // 而不是停在"新会话"空态(新会话 sessionId 为空;懒创建首发 keepLocal 本地即真相,都为 false);
  // 重试已耗尽就不再"在载入",交给失败横幅
  bool get loadingHistory =>
      sessionId != null && !link.snapshotOk && !link.historyFailed;
  int get reconnectBackoffMs => link.reconnectBackoffMs;
  set reconnectBackoffMs(int v) => link.reconnectBackoffMs = v;
  int get resyncBackoffMs => link.resyncBackoffMs;
  set resyncBackoffMs(int v) => link.resyncBackoffMs = v;
  bool _creating = false; // 懒创建在途:窗口内的后续发送按排队处理,链轮到时才发
  Future<void> _cmdChain = Future.value(); // 会话命令链:发送/终止/撤回按调用顺序串行,前序失败不阻塞后续
  AppNotice? notice; // 站内轻提示(技能加载失败/引用上限等),由 ChatScreen 消费后置 null

  /// 通知托盘 + 未读账本 + 后台决策卡徽标 + 全局事件流(/api/events),详见 notice_ledger.dart
  late final NoticeLedger ledger = NoticeLedger(
    api: () => api!,
    sessionId: () => sessionId,
    cwd: () => _cwd,
    sweepCwds: () => [if (settings.cwd.isNotEmpty) settings.cwd, ...recentCwds],
    serverUrl: () => settings.serverUrl,
    gen: () => _sessGen,
    onScriptsChanged: () => _refreshScripts(force: true),
    // 管理页刚启停了 skill(或别的客户端改了 settings):联想列表立即重拉,过期时间作废
    onSkillsChanged: () {
      invalidateSkills();
      ensureSkills();
    },
    onPackageProgress: (ev) {
      if (!_disposed) _pkgProgress.add(ev);
    },
  );
  final StreamController<Map<String, dynamic>> _pkgProgress =
      StreamController<Map<String, dynamic>>.broadcast();

  /// 包更新实时进度流(转发自全局 SSE package_progress),供 Pi 包管理页订阅
  Stream<Map<String, dynamic>> get packageProgress => _pkgProgress.stream;
  List<NoticeEntry> get notices => ledger.notices;
  int get noticeTotal => ledger.noticeTotal;

  String? curPath; // 当前会话文件路径(useSession 收到时记录),_safeCurPath 判可信

  // ---- 决策卡(ask_user)状态 ----
  UiRequest? pendingReq; // 当前会话挂起的决策卡(服务端 sequential,至多一张)
  // true = 这张卡是 SSE 现场收到的:倒计时从满格起;false = 快照恢复的,按服务端 deadline 折算剩余
  bool pendingReqLive = false;
  // true = 服务端已撤掉这张卡的倒计时(本机或另一端碰了卡):所有端一起停表转手动
  bool pendingReqHeld = false;
  Map<String, String> get bgAsks =>
      ledger.bgAsks; // 后台会话待答提醒(sessionId→标题):AppBar 警示点数据源
  Map<String, Map<String, String>> get bgAskMeta =>
      ledger.bgAskMeta; // 回跳凭据(sessionId→{reqId,cwd,path}):通知 payload 用
  bool get gConnected => ledger.gConnected; // 全局事件流在线:reconnectNow 据此立即重连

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
    ledger.addListener(_notify);
  }

  /// 项目快捷按钮(.agents/scripts 规范):列表 + 运行流;UI 用 ScriptButton(底行 + 键左侧 ▷ 钮)
  final scripts = ScriptController();
  String get cwdPath => _cwd;

  @override
  void dispose() {
    _disposed = true;
    link.dispose();
    _draftTimer?.cancel();
    ledger.dispose();
    unawaited(_pkgProgress.close());
    input.dispose();
    uploading.dispose();
    scripts.dispose();
    super.dispose();
  }

  bool _notifPending = false;

  /// SSE 事件常一批到达多条;微任务里合并成一次通知,
  /// 避免一帧内整屏 setState/重建多次(合并后 UI 至少每事件批刷一次)
  void _notify() {
    if (_disposed || _notifPending) return;
    _notifPending = true;
    scheduleMicrotask(() {
      _notifPending = false;
      if (!_disposed) {
        notifyListeners();
        _syncWidget();
      }
    });
  }

  /// 将当前运行态/决策卡状态同步给 Android 桌面小组件(签名未变时内部 no-op)
  void _syncWidget() {
    // 会话标题作主标题,最后一条用户指令作副标题(未命名时也作标题兜底)
    final lastPrompt = summarizeUserPrompt(items);
    WidgetSync.syncSnapshot(
      configured: settings.serverUrl.isNotEmpty && settings.token.isNotEmpty,
      connected: connected,
      gConnected: gConnected,
      busy: busy,
      cwd: _cwd,
      sessionId: sessionId,
      sessionName: sessionName,
      sessionPath: _safeCurPath,
      fallbackTitle: sessionName.trim().isEmpty ? lastPrompt : '',
      lastUserPrompt: lastPrompt,
      lastAnswer: busy ? '' : summarizeAssistantAnswer(items),
      queuedCount: pendingQ.length,
      pendingReq: pendingReq,
      bgAsks: bgAsks,
      bgAskMeta: bgAskMeta,
      bgAskDetails: ledger.bgAskDetails,
      unreadCount: noticeTotal,
    );
  }

  /// 立即同步通知一次(不走 [_notify] 的微任务合并)。extension 不是子类,
  /// 拿不到 @protected 的 notifyListeners;UI 在直接改字段(如 items 里的展开态)
  /// 后也经这里触发刷新
  void refresh() => notifyListeners();

  /// 会话命令链:把网络命令(发送/终止/撤回)按调用顺序串行执行。
  /// 前序失败不阻塞后续;调用方仍 await 自己这环拿到结果
  Future<T> _chain<T>(Future<T> Function() run) {
    final p = _cmdChain.then((_) => run());
    _cmdChain = p.then((_) {}, onError: (_) {});
    return p;
  }

  // ---- 版本更新检查(/api/version 由 dl 目录文件名自动推导) ----
  String? latestVer; // 服务端最新版,设置页展示
  String? latestApk; // 下载文件名
  bool updateAvail = false; // 齿轮红点

  /// restoreLast:启动进入当前工作区时默认恢复最近活跃会话(设置页保存不走这分支)
  String? _apiIdent; // 已应用的 url|token,用于识别“换了服务器”
  String? _appliedCwd; // 已应用的工作目录:识别「只改了 cwd」的场景

  // ---- transcript 门面(归约逻辑在 transcript.dart,这里只留转发与通知) ----

  ToolItem? findTool(String id) => transcript.findTool(id);

  void loadHistory(List<dynamic> messages) => transcript.loadHistory(messages);

  /// 清空当前会话内容(消息/队列/锚点/工具索引/决策卡),换会话/重置统一走这里
  void _clearTranscript() {
    transcript.clear();
    strips.clear();
    pendingReq = null; // 决策卡属于会话,切走即清(重进由快照 pendingUi 恢复)
    pendingReqLive = false;
    pendingReqHeld = false;
  }

  Timer? _draftTimer;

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
    sessionId = id;
    sessionName = name;
    link.attach(id); // 订阅即开始暂存事件:hello 与快照之间不丢事件
    if (path != null && path.isNotEmpty) curPath = path;
    ledger.enterSession(id, settledAt: settledAt); // 人已点进来:它的未读通知就地清掉
    if (!keepLocal) {
      // 进入已有会话:丢弃新会话期暂存的选择,以会话自身的模型/思考为准
      pendingModel = null;
      pendingThink = null;
      _clearTranscript();
    }
    busy = running; // 进入即对齐真实运行状态,不赌 hello 时序
    _notify();
    // 先订阅(attach 已开暂存)再拉快照,快照后按 seq 门统一应用:订阅→快照间隙不再丢事件
    if (!keepLocal) {
      await link.sync();
    } else {
      // 懒创建首发:本地 transcript 即真相,不拉快照;hello 的 lastSeq 作序号基线。
      // 首个 _open 也不补拉:此刻服务端可能还没落盘刚发的用户消息,拉了反而抹掉气泡
      link.syncLocal();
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

  /// 当前会话文件路径:仅当与 lastSession 一致(= 该 cwd 的恢复现场)才可信;
  /// 不一致说明 curPath 已过期,宁缺勿错(跳转退化为按 id 匹配)
  String? get _safeCurPath {
    final p = curPath;
    if (p == null || p.isEmpty) return null;
    return lastSession[_cwd] == p ? p : null;
  }

  /// 测试入口:绕过节流立即扫描一次未读
  @visibleForTesting
  Future<void> debugSweepUnread() => ledger.debugSweepUnread();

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
    // 面板选 tag 或手打 /skill:name 都算用过,驱动 / 面板「最近使用」排序与详情「上次用」
    final usedSkill = sk?.name ?? Transcript.skillCmdRe.firstMatch(text)?.group(1);
    if (usedSkill != null && usedSkill.isNotEmpty) {
      unawaited(SkillPrefs.instance.markUsed(usedSkill));
    }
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
    if (sessionId != null && !connected) link.reconnectNow();
    // 草稿键在清空前定格:懒创建期间回调跑的时候 sessionId 可能已变成新 id,
    // 否则 draft.new / draft.temp 删不掉,下次新会话又冒出来
    final draftKey = this.draftKey;
    input.clear();
    // 发出即清草稿(文本 + skill tag + 引用 chip 同步清)
    final p = Store.instance;
    unawaited(p.remove(K.draft(draftKey)));
    unawaited(p.remove(K.skill(draftKey)));
    unawaited(p.remove(K.quotes(draftKey)));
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
            sessionId ??= newId; // 已切走:只保证消息进刚建的会话,不抢写 UI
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
    final m = Transcript.skillCmdRe.firstMatch(text);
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

  /// 最近一条已完成轮次的 usage(流式中的不算)
  Map<String, dynamic>? _lastDoneUsage() {
    for (final it in items.reversed) {
      if (it is AssistantMsg && it.usage != null && !it.streaming) {
        return it.usage!;
      }
    }
    return null;
  }

  Map<String, dynamic>? lastUsage() => _lastDoneUsage();

  /// 最近一轮 usage(下一轮输入≈input+cacheRead+cacheWrite+output)
  int? ctxUsed() {
    final u = _lastDoneUsage();
    if (u == null) return null;
    return ((u['input'] ?? 0) as num).toInt() +
        ((u['cacheRead'] ?? 0) as num).toInt() +
        ((u['cacheWrite'] ?? 0) as num).toInt() +
        ((u['output'] ?? 0) as num).toInt();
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
}
