import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 外部派活与直跳入口(Android):小V/快捷指令/浏览器/分享面板/桌面小组件拉起 app。
/// - 形态一 `pibuddy://run?text=<prompt>&cwd=<工作目录>`(派发任务);
/// - 形态二 `pibuddy://open?sid=<id>&cwd=<工作目录>&path=<会话文件>`(直跳指定会话,供桌面小组件用);
/// - 形态三 ACTION_SEND / ACTION_PROCESS_TEXT 的纯文本(通道上以 `share:` 前缀区分)。
/// 初始化失败一律静默——入口不可用不影响聊天。
class Deeplinker {
  static const _ch = MethodChannel('pibuddy/links');

  /// controller 就绪后注入(load()),参数为派发正文与可选工作区
  static Future<void> Function(String text, {String? cwd})? onDispatch;

  /// controller 就绪后注入(load()),直跳目标会话(桌面小组件点击决策卡/运行态)
  static Future<void> Function(SessionTarget target)? onOpenSession;

  /// controller 就绪前收到的派发/直跳(冷启动 initial / 过早 onLink):攒着等 consume()
  static final List<Dispatch> _cold = [];
  static final List<SessionTarget> _coldOpen = [];

  /// 冷启动已带直跳会话目标(如桌面小组件点具体会话):跳过默认恢复上次会话,避免两者竞态抢写
  static bool get hasPendingOpen => _coldOpen.isNotEmpty;

  static Future<void> init() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      // 冷启动 intent:Activity 带着目标 intent 起来,原生侧直接回当前 payload
      final cold = await _ch.invokeMethod<String>('initial');
      if (cold != null) _stashOrEmit(cold, emitNow: false);
      _ch.setMethodCallHandler((call) async {
        if (call.method != 'onLink') return;
        _stashOrEmit(call.arguments as String? ?? '', emitNow: true);
      });
    } catch (_) {} // 通道不可用不影响聊天
  }

  static void _stashOrEmit(String raw, {required bool emitNow}) {
    final open = SessionTarget.parse(raw);
    if (open != null) {
      if (emitNow) {
        _emitOpen(open);
      } else {
        _coldOpen.add(open);
      }
      return;
    }
    final d = Dispatch.parse(raw);
    if (d != null) {
      if (emitNow) {
        _emit(d);
      } else {
        _cold.add(d);
      }
    }
  }

  static void _emit(Dispatch d) {
    final cb = onDispatch;
    if (cb == null) {
      _cold.add(d);
      return;
    }
    // 顺序消费;单条失败不影响后续,也不让异常沿通道抛回原生
    unawaited(
      Future<void>.sync(() => cb(d.text, cwd: d.cwd)).catchError((Object _) {}),
    );
  }

  static void _emitOpen(SessionTarget t) {
    final cb = onOpenSession;
    if (cb == null) {
      _coldOpen.add(t);
      return;
    }
    unawaited(Future<void>.sync(() => cb(t)).catchError((Object _) {}));
  }

  /// controller 就绪后消费攒下的直跳与派发(load() 里调,时序见 Deeplinker.consume)
  static Future<void> consume() async {
    final openCb = onOpenSession;
    if (openCb != null && _coldOpen.isNotEmpty) {
      final list = List<SessionTarget>.of(_coldOpen);
      _coldOpen.clear();
      for (final t in list) {
        try {
          await openCb(t);
        } catch (_) {} // 单个冷启动回调异常不中断其余待派发项,余项继续派
      }
    }
    final cb = onDispatch;
    if (cb != null && _cold.isNotEmpty) {
      final list = List<Dispatch>.of(_cold);
      _cold.clear();
      for (final d in list) {
        try {
          await cb(d.text, cwd: d.cwd);
        } catch (_) {} // 同上:单项派活失败不拦后续派发
      }
    }
  }
}

/// 桌面小组件等外部入口直跳指定会话的目标:cwd 必有,sid/path 至少一个非空
class SessionTarget {
  final String sid;
  final String cwd;
  final String? path;
  const SessionTarget({required this.sid, required this.cwd, this.path});

  /// 解析 `pibuddy://open?sid=&cwd=&path=`;非 open 链接或缺少必要字段返回 null
  static SessionTarget? parse(String raw) {
    final Uri u;
    try {
      u = Uri.parse(raw);
    } on FormatException {
      return null;
    }
    if (u.scheme != 'pibuddy' || u.host != 'open') return null;
    final sid = (u.queryParameters['sid'] ?? '').trim();
    final cwd = (u.queryParameters['cwd'] ?? '').trim();
    final path = (u.queryParameters['path'] ?? '').trim();
    if (cwd.isEmpty || (sid.isEmpty && path.isEmpty)) return null;
    return SessionTarget(sid: sid, cwd: cwd, path: path.isEmpty ? null : path);
  }
}

/// 一条待派发的任务:text 必有(空即不派),cwd 可选(先切工作区再发)
class Dispatch {
  final String text;
  final String? cwd;
  const Dispatch(this.text, {this.cwd});

  /// 解析 `pibuddy://run?text=&cwd=` 链接或 `share:` 前缀的分享文本;
  /// 无法派发(无正文/非 pibuddy scheme)返回 null
  static Dispatch? parse(String raw) {
    if (raw.startsWith('share:')) {
      final t = raw.substring(6).trim();
      return t.isEmpty ? null : Dispatch(t);
    }
    final Uri u;
    try {
      u = Uri.parse(raw);
    } on FormatException {
      return null;
    }
    if (u.scheme != 'pibuddy') return null;
    final t = (u.queryParameters['text'] ?? '').trim();
    if (t.isEmpty) return null;
    final cwd = (u.queryParameters['cwd'] ?? '').trim();
    return Dispatch(t, cwd: cwd.isEmpty ? null : cwd);
  }
}
