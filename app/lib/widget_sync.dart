import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/services.dart';

import 'models.dart';
import 'tokens.dart' show AppColorTheme, colorThemeKey, themeModeKey;

/// 桌面小组件(Android AppWidget / OriginOS 原子风格卡片)的数据快照。
/// 与原生 `WidgetStore.kt` 共享同一份 JSON 字段约定。
class WidgetAsk {
  final String sid;
  final String reqId;
  final String sessionName;
  final String cwd;
  final String path;
  final String title;
  final String hint;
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
    this.hint = '',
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
    if (hint.isNotEmpty) 'hint': hint,
    'options': options,
    'recommended': recommended,
    if (deadline != null) 'deadline': deadline,
  };
}

class WidgetSession {
  final String id;

  /// 会话标题(主标题)
  final String name;

  /// 用户最后一条指令(副标题)
  final String lastUser;
  final String cwd;
  final String path;
  final int queued;

  const WidgetSession({
    required this.id,
    required this.name,
    this.lastUser = '',
    required this.cwd,
    required this.path,
    this.queued = 0,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    if (lastUser.isNotEmpty) 'lastUser': lastUser,
    'cwd': cwd,
    'path': path,
    if (queued > 0) 'queued': queued,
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

  /// 当前会话的用户最后一条指令(单会话卡片副标题)
  final String lastUser;

  /// 空闲/已完成态的 AI 回答单行摘要(让桌面直接看到结论)
  final String answer;

  /// 运行态排队中的后续指令数
  final int queuedCount;
  final int runningCount;
  final List<WidgetSession> runningSessions;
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
    this.lastUser = '',
    this.answer = '',
    this.queuedCount = 0,
    required this.runningCount,
    this.runningSessions = const [],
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
    'lastUser': lastUser,
    'answer': answer,
    'queuedCount': queuedCount,
    'runningCount': runningCount,
    'runningSessions': [for (final s in runningSessions) s.toJson()],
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
    if (lastUser.isNotEmpty) 'lastUser': lastUser,
    if (answer.isNotEmpty) 'answer': answer,
    if (queuedCount > 0) 'queuedCount': queuedCount,
    'runningCount': runningCount,
    'runningSessions': [for (final s in runningSessions) s.toJson()],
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

/// 从最近一条用户消息提取可读短标题(剥离 `[附件]` 路径与换行,最多 40 字)
String summarizeUserPrompt(List<ChatItem> items) {
  for (var i = items.length - 1; i >= 0; i--) {
    final it = items[i];
    if (it is! UserMsg) continue;
    final clean = parseAttachments(it.text).text
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (clean.isEmpty) continue;
    return clean.length > 40 ? '${clean.substring(0, 40)}…' : clean;
  }
  return '';
}

/// 从最近一条已完成 AI 回复提取单行结论摘要(去 Markdown 语法,最多 [maxLen] 字)
String summarizeAssistantAnswer(List<ChatItem> items, {int maxLen = 120}) {
  for (var i = items.length - 1; i >= 0; i--) {
    final it = items[i];
    if (it is! AssistantMsg || it.streaming) continue;
    final clean = it.text
        .replaceAll(RegExp(r'```[\s\S]*?```'), ' [代码] ')
        .replaceAll(RegExp(r'```[^\n]*'), ' ')
        .replaceAllMapped(RegExp(r'`([^`]+)`'), (m) => m.group(1) ?? '')
        .replaceAllMapped(RegExp(r'!\[([^\]]*)\]\([^)]*\)'), (m) => m.group(1) ?? '')
        .replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]*\)'), (m) => m.group(1) ?? '')
        .replaceAll(RegExp(r'^\s{0,3}(?:#{1,6}\s+|>\s+|[-*+]\s+|\d+\.\s+)', multiLine: true), '')
        .replaceAll(RegExp(r'[*_~]+'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (clean.isEmpty) continue;
    return clean.length > maxLen ? '${clean.substring(0, maxLen)}…' : clean;
  }
  return '';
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
  String fallbackTitle = '',
  String lastUserPrompt = '',
  String lastAnswer = '',
  int queuedCount = 0,
  required UiRequest? pendingReq,
  required Map<String, String> bgAsks,
  required Map<String, Map<String, String>> bgAskMeta,
  Map<String, UiRequest> bgAskDetails = const {},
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

  final effectiveName = sessionName.trim().isNotEmpty
      ? sessionName.trim()
      : fallbackTitle.trim();

  WidgetAsk? activeAsk;
  if (pendingReq != null && sessionId != null && sessionId.isNotEmpty) {
    activeAsk = WidgetAsk(
      sid: sessionId,
      reqId: pendingReq.id,
      sessionName: effectiveName,
      cwd: cwd,
      path: sessionPath ?? '',
      title: pendingReq.title,
      hint: (pendingReq.message ?? '').trim(),
      options: pendingReq.options,
      recommended: pendingReq.recommended,
      deadline: pendingReq.deadline,
    );
  } else if (bgAsks.isNotEmpty) {
    final first = bgAsks.entries.first;
    final sid = first.key;
    final meta = bgAskMeta[sid] ?? const <String, String>{};
    final detail = bgAskDetails[sid];
    final askCwd = (meta['cwd'] ?? '').isNotEmpty ? meta['cwd']! : cwd;
    activeAsk = WidgetAsk(
      sid: sid,
      reqId: meta['reqId'] ?? '',
      sessionName: workspaceLabel(askCwd),
      cwd: askCwd,
      path: meta['path'] ?? '',
      title: first.value,
      hint: (detail?.message ?? '').trim(),
      options: detail?.options ?? const [],
      recommended: detail?.recommended ?? 0,
      deadline: detail?.deadline,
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

  final trimmedLastUser = lastUserPrompt.trim();
  final safeQueued = busy && queuedCount > 0 ? queuedCount : 0;
  final runningList = <WidgetSession>[
    if (busy && sessionId != null && sessionId.isNotEmpty)
      WidgetSession(
        id: sessionId,
        name: effectiveName,
        lastUser: trimmedLastUser,
        cwd: cwd,
        path: sessionPath ?? '',
        queued: safeQueued,
      ),
  ];

  return WidgetSnapshot(
    status: status,
    cwd: activeAsk?.cwd ?? cwd,
    workspaceName: workspaceLabel(activeAsk?.cwd ?? cwd),
    sessionId: activeAsk?.sid ?? (sessionId ?? ''),
    sessionName: activeAsk?.sessionName ?? effectiveName,
    sessionPath: activeAsk?.path ?? (sessionPath ?? ''),
    lastUser: (activeAsk == null || activeAsk.sid == sessionId)
        ? trimmedLastUser
        : '',
    answer: status == 'idle' ? lastAnswer.trim() : '',
    queuedCount: safeQueued,
    runningCount: runningList.length,
    runningSessions: runningList,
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
  static String? _lastThemeSig;

  @visibleForTesting
  static void resetDedupeForTest() {
    _lastConfigSig = null;
    _lastSnapSig = null;
    _lastThemeSig = null;
  }

  /// 同步外观配色与深浅模式给 Android 桌面小组件及原生派活/决策浮层
  static void syncTheme({
    required AppColorTheme colorTheme,
    required ThemeMode themeMode,
  }) {
    if (!_supported) return;
    final ct = colorThemeKey(colorTheme);
    final tm = themeModeKey(themeMode);
    final sig = '$ct|$tm';
    if (sig == _lastThemeSig) return;
    _lastThemeSig = sig;
    unawaited(
      _ch
          .invokeMethod<void>('syncTheme', {'colorTheme': ct, 'themeMode': tm})
          .catchError((Object _) {}),
    );
  }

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
    String fallbackTitle = '',
    String lastUserPrompt = '',
    String lastAnswer = '',
    int queuedCount = 0,
    required UiRequest? pendingReq,
    required Map<String, String> bgAsks,
    required Map<String, Map<String, String>> bgAskMeta,
    Map<String, UiRequest> bgAskDetails = const {},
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
      fallbackTitle: fallbackTitle,
      lastUserPrompt: lastUserPrompt,
      lastAnswer: lastAnswer,
      queuedCount: queuedCount,
      pendingReq: pendingReq,
      bgAsks: bgAsks,
      bgAskMeta: bgAskMeta,
      bgAskDetails: bgAskDetails,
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

  /// App 退到后台时触发小组件静默对齐服务端最新多会话列表(原生侧 2s 节流且无小组件即跳过)
  static void refreshNow() {
    if (!_supported) return;
    unawaited(_ch.invokeMethod<void>('refreshNow').catchError((Object _) {}));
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

  /// 小组件原生侧诊断日志(后台异常、拉取失败原因、系统事件;非 Android 或通道未注册返回空串)
  static Future<String> diagText() async {
    if (!_supported) return '';
    try {
      return await _ch.invokeMethod<String>('diag') ?? '';
    } catch (_) {
      return '';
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
