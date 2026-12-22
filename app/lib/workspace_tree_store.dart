import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'chat_controller.dart';
import 'load_gate.dart';
import 'models.dart';
import 'util.dart';

/// 弹层关闭后仍保留的数据缓存:内存级,按 serverUrl 隔离;打开先渲染缓存
/// 再后台静默刷新
class TreeCache {
  final String apiIdent;
  String home = '';
  List<WorkspaceInfo> items = [];
  List<String> pins = [];
  final Map<String, List<SessionInfo>> sessions = {};
  final Map<String, String> wsErr = {};

  /// worktree 列表,key = repoTop(GET /api/worktrees?repo=);仅 repo 工作区拉
  final Map<String, List<WorktreeInfo>> worktrees = {};

  /// worktree 拉取失败文案,key = repoTop(行内可重试)
  final Map<String, String> wtErr = {};
  final Set<String> expanded = {};

  /// 已展开的 worktree 折叠组,key = wt.path(树行 tap 切换;reload 自动展开当前
  /// 所在树时也写这里)
  final Set<String> expandedWt = {};
  TreeCache({required this.apiIdent});
}

/// 工作区树弹层的数据与加载状态(不含 UI)。ChangeNotifier,弹层 State 用
/// ListenableBuilder 订阅;store 只读控制器的连接信息与目录状态,不调它的命令。
/// 弹层关闭后在途请求照常落缓存(下次打开直接可用);代际门保证只有最新
/// 一轮请求写状态,晚到响应一律丢弃
class WorkspaceTreeStore extends ChangeNotifier {
  WorkspaceTreeStore(this.c);

  final ChatController c;

  static TreeCache? _cache;
  static bool get _hasCache => _cache != null && _cache!.items.isNotEmpty;

  /// 按 serverUrl 隔离缓存;[Api] 在构造时快照连接参数,读它的快照才准
  String get apiIdent => c.api!.serverUrl;

  TreeCache get _c => _cache ??= TreeCache(apiIdent: apiIdent);

  // ---- 数据(缓存在弹层关闭后仍保留) ----
  String get home => _c.home;
  set home(String v) => _c.home = v;
  List<WorkspaceInfo> get items => _c.items;
  set items(List<WorkspaceInfo> v) => _c.items = v;
  List<String> get pins => _c.pins;
  set pins(List<String> v) => _c.pins = v;
  Map<String, List<SessionInfo>> get sessions => _c.sessions;
  Map<String, String> get wsErr => _c.wsErr;
  Map<String, List<WorktreeInfo>> get worktrees => _c.worktrees;
  Map<String, String> get wtErr => _c.wtErr;
  Set<String> get expanded => _c.expanded;
  Set<String> get expandedWt => _c.expandedWt;

  // ---- 加载状态(单轮生命周期,随 store 新建) ----
  bool loading = true;
  String? error;
  bool refreshing = false;
  List<WorkspaceInfo> ordered = [];

  /// 正在拉子列表的工作区 cwd(只用于去重/排查,行内转圈由 sessions/wsErr 驱动)
  final Set<String> loadingWs = {};

  final LoadGate reloadGate = LoadGate();
  final LoadGateMap sessionsGate = LoadGateMap();

  String get cur => c.cwdPath;

  static bool isTemp(String cwd) => cwd == ChatController.tempCwd;

  /// cwd 落在某棵自管树里时的 repoTop:依赖服务端命名约定——自管树一律在
  /// `<repoTop>-wt/<name>/`(worktrees.mjs 的 wtRootOf 保证),取 '-wt/' 前
  /// 的那段即 repoTop;非树路径(主检出/普通目录)回 null
  static String? repoTopOfWt(String p) =>
      p.contains('-wt/') ? p.substring(0, p.indexOf('-wt/')) : null;

  /// cwd 命中已拉到列表的某棵自管树(含其子路径)→ 工作区行不渲染,由该树的
  /// 折叠组承载。树列表没拉到(未展开 repo/拉取失败/断网)一律 false:回退平铺
  /// 显示,不丢当前会话入口
  bool hiddenByWorktree(String cwd) {
    if (!cwd.contains('-wt/')) return false;
    for (final wts in worktrees.values) {
      for (final wt in wts) {
        if (wt.path == cwd || cwd.startsWith('${wt.path}/')) return true;
      }
    }
    return false;
  }

  static List<String> strs(Map r, String k) =>
      ((r[k] as List?) ?? const []).cast<String>();

  /// 通知订阅者;同一同步块里改完多个字段再调一次即可
  void notify() => notifyListeners();

  /// 临时会话伪工作区节点(列表里排在最后;当前是临时会话时排最前)
  WorkspaceInfo get tempWs {
    final list = _c.sessions[ChatController.tempCwd] ?? const <SessionInfo>[];
    return WorkspaceInfo(
      cwd: ChatController.tempCwd,
      name: '临时会话',
      parent: '/tmp',
      sessionCount: list.length,
      running: list.where((s) => s.running).length,
    );
  }

  /// 弹层打开时的启动:换了服务端连接旧缓存作废退回骨架屏冷加载;缓存直接
  /// 可用时先摆好列表再静默刷新,并后台重拉展开着的子列表
  void bootstrap() {
    if (_cache != null && _cache!.apiIdent != apiIdent) _cache = null;
    loading = !_hasCache;
    final warm = _hasCache;
    if (warm) rerank();
    reload(silent: warm);
    loadTemp();
    if (warm) {
      for (final cwd in expanded.toList()) {
        if (!isTemp(cwd)) loadSessions(cwd, force: true);
      }
      // 上次展开过的 worktree 折叠组同样重拉会话(树列表本身由下面的 worktrees 循环重拉)
      for (final p in expandedWt.toList()) {
        loadSessions(p, force: true);
      }
      // 已拉过的 worktree 列表同样后台重拉(展开态的节点渲染缓存数据)
      for (final repo in worktrees.keys.toList()) {
        loadWorktrees(repo, force: true);
      }
    }
  }

  SessionInfo _mk(Map j, {bool temp = false}) =>
      SessionInfo.fromMap(j, temp: temp, cwdFallback: c.settings.cwd);

  /// 工作区排序:置顶(按 pins 顺序)→ 最近切换 → 其余按最近会话时间倒序
  void rerank() => ordered = orderWorkspaces(items, pins, c.recentCwds);

  /// [silent] = 有缓存在展示,失败时保留旧数据不弹整屏错误
  Future<void> reload({bool silent = false}) async {
    final g = reloadGate.begin();
    try {
      final r = await c.api!.get('/api/workspaces', {
        'recent': jsonEncode(c.recentCwds),
      });
      if (!reloadGate.isCurrent(g)) return; // 过期响应:丢弃,不写状态也不报错
      final home = (r['home'] ?? '') as String;
      pins = strs(r, 'pins');
      this.home = home;
      if (home.isNotEmpty && home != c.serverHome) {
        c.serverHome = home;
        c.refresh();
      }
      // 临时目录不算工作区,只由末尾「临时会话」伪节点承载;旧服务端的 recent
      // 兜底没排除 tempCwd 时会把它回显成普通工作区行,这里兜底滤掉
      items = [
        for (final j in ((r['workspaces'] as List?) ?? const []))
          if (!isTemp((j['cwd'] ?? '') as String))
            WorkspaceInfo.fromJson((j as Map).cast<String, dynamic>()),
      ];
      // 当前目录刚切过去还没会话时,服务端派生列表里没有它:补一个占位节点
      // (临时目录不算工作区:settings.cwd 残留为 tempCwd 时不补;「临时会话」伪节点仅在 c.temp 或已有临时会话时显示)
      final cur = this.cur;
      if (!c.temp && !isTemp(cur) && !items.any((w) => w.cwd == cur)) {
        final cut = cur.lastIndexOf('/');
        items = [
          WorkspaceInfo(
            cwd: cur,
            name: cut < 0 ? cur : cur.substring(cut + 1),
            parent: cut < 0 ? '' : cur.substring(0, cut),
            fromRecent: true,
          ),
          ...items,
        ];
      }
      rerank();
      expanded.add(cur);
      loading = false;
      notify();
      // 当前目录落在某棵自管树里:重拉该 repo 的树列表,命中树经 _autoExpandCurIn
      // 自动展开并首拉会话;expanded.add(cur) 保留(列表拉不到时回退平铺仍要用)
      final wtTop = WorkspaceTreeStore.repoTopOfWt(cur);
      if (wtTop != null) loadWorktrees(wtTop);
      if (!isTemp(cur)) loadSessions(cur);
    } catch (e) {
      if (!reloadGate.isCurrent(g)) {
        return; // 过期错误同样丢弃(loading 归最新一轮所有)
      }
      if (silent && items.isNotEmpty) return; // 静默刷新失败:继续用缓存
      loading = false;
      error = '$e';
      notify();
    }
  }

  /// 拉单个工作区的会话列表;[force] = 已有缓存也重拉(展开/手动刷新)
  Future<void> loadSessions(String cwd, {bool force = false}) async {
    if (!force && sessions.containsKey(cwd)) return;
    final g = sessionsGate.begin(cwd);
    loadingWs.add(cwd);
    try {
      final r = await c.api!.get('/api/sessions', {'cwd': cwd});
      if (!sessionsGate.isCurrent(cwd, g)) return;
      final list = [
        for (final j in ((r['sessions'] as List?) ?? const [])) _mk(j),
      ];
      sessions[cwd] = list;
      wsErr.remove(cwd);
      notify();
    } catch (e) {
      // 失败写行内错误:节点显示可重试,不清缓存
      wsErr[cwd] = '$e';
      notify();
    } finally {
      // 只在最新一次完成时摘,被超越不摘(行内转圈由 sessions/wsErr 驱动)
      if (sessionsGate.isCurrent(cwd, g)) loadingWs.remove(cwd);
    }
  }

  /// cur 落在本 repo 的某棵自管树里 → 展开该树并首拉它的会话(折叠组直接呈现
  /// 当前所在位置)。列表已缓存时也要补(cur 换树后重开弹层的场景),
  /// 故拉取成功与缓存早退两条路都调它
  void _autoExpandCurIn(String repoTop) {
    final cur = this.cur;
    for (final wt in worktrees[repoTop] ?? const <WorktreeInfo>[]) {
      if (wt.path == cur || cur.startsWith('${wt.path}/')) {
        expandedWt.add(wt.path);
        loadSessions(wt.path); // 已缓存时内部早退,不重复发请求
      }
    }
  }

  /// 拉单个 repo 的 worktree 列表;失败写 [wtErr](行内可重试),不清缓存。
  /// [force] = 已有缓存也重拉(新建成功后刷新)
  Future<void> loadWorktrees(String repoTop, {bool force = false}) async {
    if (!force && worktrees.containsKey(repoTop)) {
      _autoExpandCurIn(repoTop);
      return;
    }
    final g = sessionsGate.begin('wt:$repoTop');
    try {
      final r = await c.api!.get('/api/worktrees', {'repo': repoTop});
      if (!sessionsGate.isCurrent('wt:$repoTop', g)) return;
      worktrees[repoTop] = [
        for (final j in ((r['worktrees'] as List?) ?? const []))
          WorktreeInfo.fromJson((j as Map).cast<String, dynamic>()),
      ];
      wtErr.remove(repoTop);
      _autoExpandCurIn(repoTop);
      notify();
    } catch (e) {
      if (!sessionsGate.isCurrent('wt:$repoTop', g)) return;
      wtErr[repoTop] = '$e';
      notify();
    }
  }

  /// 临时会话 = tempCwd 下的 + 早期直接落在 /tmp 的,合并按时间倒序。
  /// 任一请求失败都算失败:保留旧列表,只写 [wsErr] 交错误行重试(吞成空列表
  /// 会让节点显示「还没有临时会话」,断网时是误导)
  Future<void> loadTemp() async {
    Future<(Map<String, dynamic>?, String?)> one(String cwd) async {
      try {
        return (await c.api!.get('/api/sessions', {'cwd': cwd}), null);
      } catch (e) {
        return (null, '$e');
      }
    }

    final g = sessionsGate.begin(ChatController.tempCwd);
    final rs = await Future.wait([one(ChatController.tempCwd), one('/tmp')]);
    if (!sessionsGate.isCurrent(ChatController.tempCwd, g)) return;
    final errs = [for (final (_, e) in rs) ?e];
    if (errs.isNotEmpty) {
      wsErr[ChatController.tempCwd] = errs.first;
      notify();
      return;
    }
    final list = [
      for (final (r, _) in rs)
        for (final j in ((r?['sessions'] as List?) ?? const []))
          _mk(j, temp: true),
    ];
    list.sort((a, b) => b.modified.compareTo(a.modified));
    sessions[ChatController.tempCwd] = list;
    wsErr.remove(ChatController.tempCwd);
    notify();
  }

  /// 手动刷新:重拉工作区 + 所有已加载的子列表 + 临时会话,期间按钮转圈
  Future<void> refresh() async {
    if (refreshing) return;
    Haptics.light();
    refreshing = true;
    error = null;
    notify();
    final cwds = [
      for (final cwd in sessions.keys)
        if (!isTemp(cwd)) cwd,
    ];
    await Future.wait<void>([
      reload(silent: true),
      for (final cwd in cwds) loadSessions(cwd, force: true),
      for (final repo in worktrees.keys.toList())
        loadWorktrees(repo, force: true),
      loadTemp(),
    ]);
    refreshing = false;
    notify();
  }

  @visibleForTesting
  static void clearCache() => _cache = null;
}
