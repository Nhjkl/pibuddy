import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'notices.dart';
import 'notify.dart';
import '../store.dart';

/// 全局事件流(/api/events)之上的三样东西,都是"人不在场时发生了什么"的账:
/// - 通知托盘:后台会话收尾 → 未读条目(notices),点开即清;
/// - 未读账本:sid → 已看到的收尾时钟(seen),跨 App 关闭判定「有结果没看过」,
///   冷启动/重连时扫各工作区会话列表补出 App 关着时完成的任务;
/// - 后台决策卡:其他会话挂起提问 → bgAsks 徽标 + 系统通知,resolve/收尾摘除。
///
/// 持久化键按服务器地址分(notices.地址 / seen.地址),切服务器换载各自的账。
/// 后台决策卡的选项与提示详情(供桌面小组件与交互通知直接展示选项,不污染 bgAskMeta 凭据表)
typedef BgAskDetail = ({
  List<String> options,
  int recommended,
  String hint,
  int? deadline,
});

BgAskDetail _parseAskDetail(Map<String, dynamic> m) {
  final rawOpts = m['options'];
  final opts = rawOpts is List
      ? [
          for (final o in rawOpts)
            if (o != null && o.toString().trim().isNotEmpty)
              o.toString().trim(),
        ]
      : const <String>[];
  final rec = m['recommended'] is num ? (m['recommended'] as num).toInt() : 0;
  final hint = (m['message'] ?? '').toString().trim();
  final dl = m['deadline'] is num ? (m['deadline'] as num).toInt() : null;
  return (options: opts, recommended: rec, hint: hint, deadline: dl);
}

bool _sameAskDetail(BgAskDetail? a, BgAskDetail b) =>
    a != null &&
    a.recommended == b.recommended &&
    a.hint == b.hint &&
    a.deadline == b.deadline &&
    listEquals(a.options, b.options);

class NoticeLedger extends ChangeNotifier {
  NoticeLedger({
    required this.api,
    required this.sessionId,
    required this.cwd,
    required this.sweepCwds,
    required this.serverUrl,
    required this.gen,
    required this.onScriptsChanged,
    required this.onSkillsChanged,
    this.onPackageProgress,
  });

  final Api? Function() api;
  final String? Function() sessionId; // 当前会话的卡/收尾不计入(人正看着)
  final String Function() cwd; // 缺省工作目录
  final List<String> Function() sweepCwds; // 未读扫描的工作区范围
  final String Function() serverUrl; // 持久化键后缀
  final int Function() gen; // 会话代际:切了会话就作废在途扫描
  final void Function() onScriptsChanged; // scripts_changed 事件
  final void Function() onSkillsChanged; // skills_changed 事件(skill 启停后列表重拉)
  final void Function(Map<String, dynamic> ev)? onPackageProgress; // package_progress 事件(包更新实时进度)

  final List<NoticeEntry> notices = [];
  String? _noticesServer;
  final Map<String, int> _seen = {};
  final Map<String, int> _settledAt = {}; // 最近一次列表扫描得到的各会话 settledAt 缓存
  final Map<String, bool> _settledAborted = {}; // 同上,收尾是否被中止
  bool _unreadReady = false; // seen 账本已从存储载入:扫描只能在载入后跑,否则空账本会被误判成首次基线
  bool _sweeping = false; // 扫描去重(重连风暴时只留一个在飞)
  int _lastSweepAt = 0; // 节流:hello 每次重连都触发,5s 内不重复扫
  static const _sweepMinGapMs = 5000;
  bool _disposed = false;

  final Map<String, String> bgAsks = {}; // 后台会话待答提醒(sessionId→标题):AppBar 警示点数据源
  final Map<String, Map<String, String>> bgAskMeta =
      {}; // 同上会话的回跳凭据(sessionId→{reqId,cwd,path}):通知 payload 用
  final Map<String, BgAskDetail> bgAskDetails =
      {}; // 同上会话的选项/推荐/提示/倒计时:桌面小组件与通知按钮直用
  bool gConnected =
      false; // 全局事件流在线(hello 起、断开止):reconnectNow 据此立即重连,不等 10s 固定退避
  bool _gSawHello = false; // 进程内收到过 hello:重连对齐补回的"新"卡才弹通知,首连只补徽标
  StreamSubscription? _sub;
  void Function()? _cancel;
  Timer? _retry;

  /// 未读完成总数(同会话多次跑完合并,角标按次数累加)
  int get noticeTotal => notices.fold(0, (a, n) => a + n.count);

  /// 启动/切服务器后换载该服务器的托盘;加载途中已收到的内存条目按 sid 保留(较新);
  /// 同时载入未读账本并触发一次冷启动扫描(补出 App 关着时完成的任务)
  Future<void> ensureLoaded() async {
    final url = serverUrl();
    if (url.isEmpty || _noticesServer == url) return;
    _noticesServer = url;
    _unreadReady = false;
    final p = Store.instance;
    final stored = decodeNotices(await p.getString(K.notices(url)));
    final hadSeenKey = await p.containsKey(
      K.seen(url),
    ); // 键不存在 = 首次:本轮扫描只建基线不报未读
    _seen
      ..clear()
      ..addAll(decodeSeen(await p.getString(K.seen(url))));
    if (_disposed) return;
    final mem = List<NoticeEntry>.of(notices);
    final sids = {for (final n in mem) n.sid};
    notices
      ..clear()
      ..addAll(mem)
      ..addAll([
        for (final n in stored)
          if (!sids.contains(n.sid)) n,
      ]);
    if (notices.length > noticeMax) {
      notices.removeRange(noticeMax, notices.length);
    }
    _unreadReady = true; // 账本就绪,扫描可以跑了
    notifyListeners();
    unawaited(_sweepUnread(baseline: !hadSeenKey));
  }

  /// 进入会话 = 看过了:推进 seen 并清掉它的未读通知。seen 取三者最大值——列表行 settledAt、
  /// 扫描缓存、托盘条目自身时钟;托盘时钟作地板,列表拿不到 settledAt(老服务端/标记缺失)时
  /// 点过的条目也不会被下次扫描捞回来
  void enterSession(String id, {int? settledAt}) {
    var at = settledAt ?? 0;
    final cached = _settledAt[id] ?? 0;
    if (cached > at) at = cached;
    for (final n in notices) {
      if (n.sid == id && n.ts > at) at = n.ts;
    }
    if (_markSeen(id, settledAt: at)) unawaited(_persistSeen());
    if (notices.any((n) => n.sid == id)) {
      notices.removeWhere((n) => n.sid == id);
      notifyListeners();
      unawaited(_persistNotices());
    }
  }

  /// 会话收尾(其他会话的 task_done / 当前会话的 done):缓存 settledAt 并推进 seen,
  /// 这一步与是否入托盘无关——前台亲眼看着跑完的会话若不推 seen,切走后的下一次扫描
  /// 会把它再报成未读。[ts] 服务端收尾时钟(与 jsonl 标记行同源);
  /// [tray] 为真才记托盘(人不在场时才需要提醒)
  void recordSettled({
    required String sid,
    required String cwd,
    String? path,
    String name = '',
    required int ts,
    bool aborted = false,
    bool tray = true,
  }) {
    if (tray) {
      _addNotice(
        NoticeEntry(
          sid: sid,
          cwd: cwd,
          path: path,
          name: name,
          ts: ts,
          aborted: aborted,
        ),
      );
    }
    _settledAt[sid] = ts;
    _settledAborted[sid] = aborted;
    if (_markSeen(sid, settledAt: ts)) unawaited(_persistSeen());
  }

  /// 后台(或其他工作区)会话收尾(task_done 事件):记入通知托盘,不弹 SnackBar。
  /// 老服务端不带 name:按会话列表反查(仅打开过的会话拿得到)
  Future<void> recordTaskDone(
    String id, {
    String? name,
    String? cwd,
    String? path,
    bool aborted = false,
    int? at,
  }) async {
    var n = (name != null && name.isNotEmpty) ? name : '';
    if (n.isEmpty) {
      try {
        final r = await api()?.get('/api/sessions', {'cwd': cwd ?? this.cwd()});
        final hit = ((r?['sessions'] ?? []) as List)
            .where((s) => s['id'] == id)
            .firstOrNull;
        if (hit?['name'] != null) n = hit!['name'] as String;
      } catch (_) {}
    }
    if (_disposed) return;
    recordSettled(
      sid: id,
      cwd: (cwd != null && cwd.isNotEmpty) ? cwd : this.cwd(),
      path: path,
      name: n,
      ts: at ?? DateTime.now().millisecondsSinceEpoch,
      aborted: aborted,
    );
  }

  /// 单条标记已读(面板左滑/后续交互):推进 seen(扫描不重报)+ 移出托盘
  void markNoticeRead(String sid, int ts) {
    if (_markSeen(sid, settledAt: ts)) unawaited(_persistSeen());
    if (!notices.any((n) => n.sid == sid)) return;
    notices.removeWhere((n) => n.sid == sid);
    notifyListeners();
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
    notifyListeners();
    unawaited(_persistNotices());
  }

  /// 全局事件流:hello 对齐后台决策卡 + 触发重连扫描;ui_request/ui_resolve/task_done 维护徽标与托盘
  void watch() {
    _sub?.cancel();
    _cancel?.call();
    _retry?.cancel();
    gConnected = false;
    final a = api();
    if (a == null) return;
    final g = a.globalEvents();
    _cancel = g.cancel;
    _sub = g.events.listen(
      (ev) {
        if (ev['t'] == 'hello') {
          gConnected = true;
          // 重连/首连对齐:hello 带各会话仍待答的决策卡快照(旧服务端不带 asks → 跳过)
          if (ev.containsKey('asks')) _reconcileBgAsks(ev['asks'] as List);
          unawaited(_sweepUnread()); // 重连扫描:补出断线(App 关着/后台被杀)期间收尾的任务
          return;
        }
        if (ev['t'] == 'scripts_changed') {
          onScriptsChanged(); // AI 刚写了 / 用户改了 .agents/scripts:按钮菜单自动刷新(服务端已按签名去重)
          return;
        }
        if (ev['t'] == 'skills_changed') {
          onSkillsChanged(); // 设置页/别的客户端启停了 skill:/ 联想列表作废重拉
          return;
        }
        if (ev['t'] == 'package_progress') {
          onPackageProgress?.call(ev); // Pi 包更新进度事件:转发给包管理页
          return;
        }
        final gid = ev['id'];
        final cur = sessionId();
        if (ev['t'] == 'ui_request' && gid is String && gid != cur) {
          final title = (ev['title'] ?? '') as String;
          final detail = _parseAskDetail(ev);
          if (bgAsks[gid] != title || !_sameAskDetail(bgAskDetails[gid], detail)) {
            bgAsks[gid] = title;
            bgAskDetails[gid] = detail;
            final meta = bgAskMeta[gid] = {
              'reqId': (ev['reqId'] ?? '') as String,
              'cwd': (ev['cwd'] ?? '') as String,
              'path': (ev['path'] ?? '') as String,
            };
            Notifier.showAsk(
              sessionKey: gid,
              title: title,
              reqId: meta['reqId']!,
              cwd: meta['cwd']!,
              path: meta['path']!,
              hint: detail.hint,
              options: detail.options,
              recommended: detail.recommended,
              payload: [
                gid,
                meta['reqId'],
                meta['cwd'],
                meta['path'],
              ].join('|'),
            );
            notifyListeners();
          }
          return;
        }
        if (ev['t'] == 'ui_resolve' && gid is String) {
          if (bgAsks.remove(gid) != null) {
            bgAskMeta.remove(gid);
            bgAskDetails.remove(gid);
            Notifier.cancelAsk(gid);
            notifyListeners();
          }
          return;
        }
        if (ev['t'] == 'task_done' && gid is String && gid != cur) {
          bgAsks.remove(gid); // 任务收尾时卡必然已解决(模型不答不继续),警示点同步摘除
          bgAskDetails.remove(gid);
          if (bgAskMeta.remove(gid) != null) Notifier.cancelAsk(gid);
          final at = (ev['at'] ?? 0) as num;
          unawaited(
            recordTaskDone(
              gid,
              name: ev['name'] as String?,
              cwd: ev['cwd'] as String?,
              path: ev['path'] as String?,
              aborted: ev['aborted'] == true,
              at: at > 0 ? at.toInt() : null,
            ),
          );
        }
      },
      onError: (_) => _retryWatch(),
      onDone: _retryWatch,
    );
  }

  void _retryWatch() {
    if (_disposed) return;
    gConnected = false;
    _sub?.cancel();
    _cancel?.call();
    _retry?.cancel();
    _retry = Timer(const Duration(seconds: 10), watch);
  }

  /// 全局流已断则立即重连,不等 10s 固定退避(切回前台时)
  void reconnectNow() {
    if (!gConnected && !_disposed) {
      _retry?.cancel();
      _retry = null;
      watch();
    }
  }

  /// 全局流(重)连后按服务端快照对齐后台决策卡:断线期间错过的 ui_request 补上、
  /// 错过的 ui_resolve/task_done 摘掉。当前会话的卡走自身事件流,不计入徽标
  void _reconcileBgAsks(List asks) {
    final seen = <String>{};
    var changed = false;
    for (final a in asks.cast<Map<String, dynamic>>()) {
      final id = a['id'];
      if (id is! String || id == sessionId()) continue;
      seen.add(id);
      final title = (a['title'] ?? '') as String;
      final detail = _parseAskDetail(a);
      if (bgAsks[id] == title &&
          bgAskMeta.containsKey(id) &&
          _sameAskDetail(bgAskDetails[id], detail)) {
        continue;
      }
      final isNew = !bgAsks.containsKey(id);
      bgAsks[id] = title;
      bgAskDetails[id] = detail;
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
          reqId: meta['reqId']!,
          cwd: meta['cwd']!,
          path: meta['path']!,
          hint: detail.hint,
          options: detail.options,
          recommended: detail.recommended,
          payload: [id, meta['reqId'], meta['cwd'], meta['path']].join('|'),
        );
      }
      changed = true;
    }
    for (final id in bgAsks.keys.toList()) {
      if (seen.contains(id)) continue;
      bgAsks.remove(id);
      bgAskMeta.remove(id);
      bgAskDetails.remove(id);
      Notifier.cancelAsk(id);
      changed = true;
    }
    _gSawHello = true;
    if (changed) notifyListeners();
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
    notifyListeners();
    unawaited(_persistNotices());
  }

  Future<void> _persistNotices() async =>
      Store.instance.setString(K.notices(serverUrl()), encodeNotices(notices));

  /// 冷启动/全局重连扫描:拉各工作区会话列表,凡 settledAt > seen[sid] 的会话
  /// 合并进托盘——这就是「App 关着时完成的任务」的唯一来源。
  /// [baseline] 为真(首次换载该服务器)时只把当前各会话的 settledAt 写进 seen 建基线,
  /// 不报未读:避免升级首日所有历史会话全部冒出来
  Future<void> _sweepUnread({bool baseline = false, bool force = false}) async {
    final a = api();
    if (a == null || _disposed || !_unreadReady || _sweeping) return;
    final myGen = gen();
    final now = DateTime.now().millisecondsSinceEpoch;
    // 节流只拦常规重连扫描;基线(首次建账)和测试 force 不受限——
    // 基线被节流掉会让空 seen 窗口把全部历史会话误报成未读
    if (!baseline && !force && now - _lastSweepAt < _sweepMinGapMs) return;
    _lastSweepAt = now;
    _sweeping = true;
    try {
      final cwds = sweepCwds().toSet().take(8);
      var dirty = false;
      for (final cwd in cwds) {
        final List list;
        try {
          final r = await a.get('/api/sessions', {'cwd': cwd});
          list = (r['sessions'] ?? []) as List;
        } catch (_) {
          continue; // 单个工作区拉不到不影响其余
        }
        if (_disposed || myGen != gen()) return;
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
          _addNotice(
            NoticeEntry(
              sid: sid,
              cwd: (s['cwd'] ?? cwd) as String? ?? cwd,
              path: (s['path'] ?? '') as String? ?? '',
              name: (s['name'] ?? '') as String? ?? '',
              ts: atMs,
              aborted: _settledAborted[sid] ?? false,
            ),
          ); // _addNotice 自行落盘托盘;seen 不动(看过与否由进会话/task_done 事件推进)
        }
      }
      // 扫描尾部:当前会话若此刻在列表里查到了更晚的 settledAt,人正在里面看,直接推 seen
      final cur = sessionId();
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

  Future<void> _persistSeen() async =>
      Store.instance.setString(K.seen(serverUrl()), encodeSeen(_seen));

  /// 测试入口:绕过节流立即扫描一次(ChatController.debugSweepUnread 转发)。
  /// 先等在途扫描结束:启动/重连触发的扫描若仍在飞,直接调会被 _sweeping 拆掉,测试拿到空结果
  Future<void> debugSweepUnread() async {
    while (_sweeping) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    await _sweepUnread(force: true);
  }

  @override
  void dispose() {
    _disposed = true;
    _sub?.cancel();
    _cancel?.call();
    _retry?.cancel();
    super.dispose();
  }
}
