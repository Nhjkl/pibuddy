import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'models.dart';

/// 桌面小组件(Android AppWidget / OriginOS 原子风格卡片)的数据快照。
/// 与原生 `WidgetStore.kt` 共享同一份 JSON 字段约定。
class WidgetAsk {
  final String sid;
  final String reqId;
  final String sessionName;
  final String cwd;
  final String path;
  final String title;
  final List<String> options;
  final int recommended;
  final int? deadline;

  const WidgetAsk({
    required this.sid,
    required this.reqId,
    required this.sessionName,
    required this.cwd,
    required this.path,
    required this.title,
    required this.options,
    this.recommended = 0,
    this.deadline,
  });

  Map<String, dynamic> toJson() => {
    'sid': sid,
    'reqId': reqId,
    'sessionName': sessionName,
    'cwd': cwd,
    'path': path,
    'title': title,
    'options': options,
    'recommended': recommended,
    if (deadline != null) 'deadline': deadline,
  };
}

class WidgetSnapshot {
  /// 'unconfigured' | 'ask' | 'running' | 'idle' | 'offline'
  final String status;
  final String cwd;
  final String workspaceName;
  final String sessionId;
  final String sessionName;
  final String sessionPath;
  final int runningCount;
  final int unreadCount;
  final int askCount;
  final WidgetAsk? ask;
  final int updatedAt;

  const WidgetSnapshot({
    required this.status,
    required this.cwd,
    required this.workspaceName,
    required this.sessionId,
    required this.sessionName,
    required this.sessionPath,
    required this.runningCount,
    required this.unreadCount,
    required this.askCount,
    this.ask,
    required this.updatedAt,
  });

  /// 不含时间戳的内容签名:用于去重,避免流式输出期间反复推送同一份状态
  String contentSignature() => jsonEncode({
    'status': status,
    'cwd': cwd,
    'workspaceName': workspaceName,
    'sessionId': sessionId,
    'sessionName': sessionName,
    'sessionPath': sessionPath,
    'runningCount': runningCount,
    'unreadCount': unreadCount,
    'askCount': askCount,
    'ask': ask?.toJson(),
  });

  Map<String, dynamic> toJson() => {
    'status': status,
    'cwd': cwd,
    'workspaceName': workspaceName,
    'sessionId': sessionId,
    'sessionName': sessionName,
    'sessionPath': sessionPath,
    'runningCount': runningCount,
    'unreadCount': unreadCount,
    'askCount': askCount,
    if (ask != null) 'ask': ask!.toJson(),
    'updatedAt': updatedAt,
  };
}

/// 从路径取末段目录名(作为工作区短名)
String workspaceLabel(String cwd) {
  final trimmed = cwd.replaceAll(RegExp(r'/+$'), '');
  if (trimmed.isEmpty) return '工作区';
  final i = trimmed.lastIndexOf('/');
  return i >= 0 && i < trimmed.length - 1 ? trimmed.substring(i + 1) : trimmed;
}

/// 纯函数:将控制器当前状态折叠成桌面小组件快照。
/// 优先级:未配置 → 待决策(当前会话优先,其次后台会话)→ 运行中 → 空闲 / 离线。
WidgetSnapshot buildWidgetSnapshot({
  required bool configured,
  required bool connected,
  required bool gConnected,
  required bool busy,
  required String cwd,
  required String? sessionId,
  required String sessionName,
  required String? sessionPath,
  required UiRequest? pendingReq,
  required Map<String, String> bgAsks,
  required Map<String, Map<String, String>> bgAskMeta,
  required int unreadCount,
  required int nowMs,
}) {
  final wsName = workspaceLabel(cwd);
  if (!configured) {
    return WidgetSnapshot(
      status: 'unconfigured',
      cwd: cwd,
      workspaceName: wsName,
      sessionId: '',
      sessionName: '',
      sessionPath: '',
      runningCount: 0,
      unreadCount: 0,
      askCount: 0,
      updatedAt: nowMs,
    );
  }

  // 统计挂起决策卡:当前会话的 pendingReq + 其他后台会话的 bgAsks(按 sid 去重)
  final askIds = <String>{...bgAsks.keys};
  if (pendingReq != null && sessionId != null && sessionId.isNotEmpty) {
    askIds.add(sessionId);
  }
  final askCount = askIds.length;

  WidgetAsk? activeAsk;
  if (pendingReq != null && sessionId != null && sessionId.isNotEmpty) {
    activeAsk = WidgetAsk(
      sid: sessionId,
      reqId: pendingReq.id,
      sessionName: sessionName,
      cwd: cwd,
      path: sessionPath ?? '',
      title: pendingReq.title,
      options: pendingReq.options,
      recommended: pendingReq.recommended,
      deadline: pendingReq.deadline,
    );
  } else if (bgAsks.isNotEmpty) {
    final first = bgAsks.entries.first;
    final sid = first.key;
    final meta = bgAskMeta[sid] ?? const <String, String>{};
    final askCwd = (meta['cwd'] ?? '').isNotEmpty ? meta['cwd']! : cwd;
    activeAsk = WidgetAsk(
      sid: sid,
      reqId: meta['reqId'] ?? '',
      sessionName: workspaceLabel(askCwd),
      cwd: askCwd,
      path: meta['path'] ?? '',
      title: first.value,
      options: const [], // 原生小组件发现桌面有实例且选项为空时自行补拉完整选项
      recommended: 0,
    );
  }

  final online = connected || gConnected;
  final String status;
  if (activeAsk != null) {
    status = 'ask';
  } else if (busy) {
    status = 'running';
  } else if (online) {
    status = 'idle';
  } else {
    status = 'offline';
  }

  return WidgetSnapshot(
    status: status,
    cwd: activeAsk?.cwd ?? cwd,
    workspaceName: workspaceLabel(activeAsk?.cwd ?? cwd),
    sessionId: activeAsk?.sid ?? (sessionId ?? ''),
    sessionName: activeAsk?.sessionName ?? sessionName,
    sessionPath: activeAsk?.path ?? (sessionPath ?? ''),
    runningCount: busy ? 1 : 0,
    unreadCount: unreadCount,
    askCount: askCount,
    ask: activeAsk,
    updatedAt: nowMs,
  );
}

/// Flutter → Android 桌面小组件桥接(`pibuddy/widget` 通道)。
/// 非 Android 平台或通道未注册(如 widget test)一律静默 no-op。
class WidgetSync {
  static const _ch = MethodChannel('pibuddy/widget');

  static bool get _supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static String? _lastConfigSig;
  static String? _lastSnapSig;

  /// 同步服务器连接配置给原生小组件(供小组件独立刷新/直答决策卡)
  static void syncConfig({
    required String serverUrl,
    required String token,
    required String cwd,
  }) {
    if (!_supported) return;
    final sig = '$serverUrl|$token|$cwd';
    if (sig == _lastConfigSig) return;
    _lastConfigSig = sig;
    unawaited(
      _ch
          .invokeMethod<void>('syncConfig', {
            'serverUrl': serverUrl,
            'token': token,
            'cwd': cwd,
          })
          .catchError((Object _) {}),
    );
  }

  /// 状态变更时同步小组件快照;内容签名未变时不触发通道调用
  static void syncSnapshot({
    required bool configured,
    required bool connected,
    required bool gConnected,
    required bool busy,
    required String cwd,
    required String? sessionId,
    required String sessionName,
    required String? sessionPath,
    required UiRequest? pendingReq,
    required Map<String, String> bgAsks,
    required Map<String, Map<String, String>> bgAskMeta,
    required int unreadCount,
  }) {
    if (!_supported) return;
    final snap = buildWidgetSnapshot(
      configured: configured,
      connected: connected,
      gConnected: gConnected,
      busy: busy,
      cwd: cwd,
      sessionId: sessionId,
      sessionName: sessionName,
      sessionPath: sessionPath,
      pendingReq: pendingReq,
      bgAsks: bgAsks,
      bgAskMeta: bgAskMeta,
      unreadCount: unreadCount,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );

    final sig = snap.contentSignature();
    if (sig == _lastSnapSig) return;
    _lastSnapSig = sig;
    unawaited(
      _ch
          .invokeMethod<void>('syncSnapshot', jsonEncode(snap.toJson()))
          .catchError((Object _) {}),
    );
  }

  /// 查询当前桌面已放置的小组件实例数(非 Android 或通道未注册返回 0)
  static Future<int> widgetCount() async {
    if (!_supported) return 0;
    try {
      return await _ch.invokeMethod<int>('widgetCount') ?? 0;
    } catch (_) {
      return 0;
    }
  }

  /// 尝试请求桌面固定小组件(Android 8+;部分国产 ROM 对未上架应用会静默忽略)
  static Future<({bool supported, bool requested})> requestPin() async {
    if (!_supported) return (supported: false, requested: false);
    try {
      final m = await _ch.invokeMapMethod<String, dynamic>('requestPin');
      return (
        supported: m?['supported'] == true,
        requested: m?['requested'] == true,
      );
    } catch (_) {
      return (supported: false, requested: false);
    }
  }
}
