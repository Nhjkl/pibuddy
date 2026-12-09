import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 外部派活入口(Android):小V/快捷指令/浏览器/分享面板把任务派给 app。
/// 形态一 `pibuddy://run?text=<prompt>&cwd=<工作目录>`(ACTION_VIEW,URL 编码);
/// 形态二 ACTION_SEND / ACTION_PROCESS_TEXT 的纯文本(通道上以 `share:` 前缀区分)。
/// 初始化失败一律静默——派活入口不可用不影响聊天。
class Deeplinker {
  static const _ch = MethodChannel('pibuddy/links');

  /// controller 就绪后注入(load()),参数为派发正文与可选工作区
  static Future<void> Function(String text, {String? cwd})? onDispatch;

  /// controller 就绪前收到的派发(冷启动 initial / 过早 onLink):攒着等 consume()
  static final List<Dispatch> _cold = [];

  static Future<void> init() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      // 冷启动 intent:Activity 带着目标 intent 起来,原生侧直接回当前 payload
      final cold = await _ch.invokeMethod<String>('initial');
      if (cold != null) {
        final d = Dispatch.parse(cold);
        if (d != null) _cold.add(d);
      }
      _ch.setMethodCallHandler((call) async {
        if (call.method != 'onLink') return;
        final d = Dispatch.parse(call.arguments as String? ?? '');
        if (d != null) _emit(d);
      });
    } catch (_) {} // 通道不可用不影响聊天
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

  /// controller 就绪后消费攒下的派发(load() 里调,时序同 Notifier.consumeLaunch)
  static Future<void> consume() async {
    final cb = onDispatch;
    if (cb == null) return;
    for (final d in _cold) {
      try {
        await cb(d.text, cwd: d.cwd);
      } catch (_) {}
    }
    _cold.clear();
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
