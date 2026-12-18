import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'models.dart';
import 'notify.dart';

/// 全局事件流(/api/events)之上的两样东西:
/// - 后台决策卡:其他会话挂起提问 → bgAsks 徽标(AppBar 警示铃铛)+ 系统通知,
///   resolve/收尾摘除;
/// - 连线状态:gConnected 供切回前台时立即重连,不等固定退避。
///
/// 任务完成的提醒不在这里:系统通知与桌面小组件的未读计数都由原生小组件轮询
/// (PiBuddyWidgetProvider.reconcileEdges → AskNotifier.showDone)承担。
class NoticeLedger extends ChangeNotifier {
  NoticeLedger({
    required this.api,
    required this.sessionId,
    required this.onSkillsChanged,
  });

  final Api? Function() api;
  final String? Function() sessionId; // 当前会话的卡不计入(人正看着)
  final void Function() onSkillsChanged; // skills_changed 事件(skill 启停后列表重拉)

  final Map<String, String> bgAsks = {}; // 后台会话待答提醒(sessionId→标题):AppBar 警示点数据源
  final Map<String, Map<String, String>> bgAskMeta =
      {}; // 同上会话的回跳凭据(sessionId→{reqId,cwd,path}):通知 payload 用
  final Map<String, UiRequest> bgAskDetails =
      {}; // 同上会话的选项/推荐/提示/倒计时:桌面小组件与通知按钮直用
  bool gConnected =
      false; // 全局事件流在线(hello 起、断开止):reconnectNow 据此立即重连,不等 10s 固定退避
  bool _gSawHello = false; // 进程内收到过 hello:重连对齐补回的"新"卡才弹通知,首连只补徽标
  StreamSubscription? _sub;
  void Function()? _cancel;
  Timer? _retry;
  bool _disposed = false;

  // 全局流断开后固定 10s 再试:后台提醒流不值得指数退避的复杂度,固定间隔足够;
  // 切回前台走 reconnectNow 立即重连,不等这个间隔
  static const _rewatchDelay = Duration(seconds: 10);

  /// 全局事件流:hello 对齐后台决策卡;ui_request/ui_resolve/task_done 维护徽标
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
          return;
        }
        if (ev['t'] == 'skills_changed') {
          onSkillsChanged(); // 设置页/别的客户端启停了 skill:/ 联想列表作废重拉
          return;
        }
        final gid = ev['id'];
        final cur = sessionId();
        if (ev['t'] == 'ui_request' && gid is String && gid != cur) {
          final req = UiRequest.fromEvent(ev);
          if (bgAsks[gid] != req.title ||
              bgAskDetails[gid]?.sameContent(req) != true) {
            bgAsks[gid] = req.title;
            bgAskDetails[gid] = req;
            bgAskMeta[gid] = {
              'reqId': (ev['reqId'] ?? '') as String,
              'cwd': (ev['cwd'] ?? '') as String,
              'path': (ev['path'] ?? '') as String,
            };
            _notifyAsk(gid);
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
          notifyListeners();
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
    _retry = Timer(_rewatchDelay, watch);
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
      final req = UiRequest.fromEvent(a);
      if (bgAsks[id] == req.title &&
          bgAskMeta.containsKey(id) &&
          bgAskDetails[id]?.sameContent(req) == true) {
        continue;
      }
      final isNew = !bgAsks.containsKey(id);
      bgAsks[id] = req.title;
      bgAskDetails[id] = req;
      bgAskMeta[id] = {
        'reqId': (a['reqId'] ?? '') as String,
        'cwd': (a['cwd'] ?? '') as String,
        'path': (a['path'] ?? '') as String,
      };
      if (isNew && _gSawHello) {
        // 重连补回的卡才弹通知;首连 hello 只补徽标(启动时静默)
        _notifyAsk(id);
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

  /// 后台决策卡弹系统通知(payload 供点击回跳;bgAsks/bgAskMeta[gid] 已先入账)
  void _notifyAsk(String gid) {
    final meta = bgAskMeta[gid]!;
    final req = bgAskDetails[gid]!;
    Notifier.showAsk(
      sessionKey: gid,
      title: req.title,
      reqId: meta['reqId']!,
      cwd: meta['cwd']!,
      path: meta['path']!,
      hint: (req.message ?? '').trim(),
      options: req.options,
      recommended: req.recommended,
    );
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
