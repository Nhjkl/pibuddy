import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// 决策卡与快捷按钮的后台提醒,单一产线:全部经 MethodChannel(pibuddy/widget)落到
/// 原生 AskNotifier(Android),不再引入 flutter_local_notifications。
/// 初始化/发送失败一律静默;通知点击主体走 pibuddy:// 深链(deeplink.dart),不经这里。
class Notifier {
  static const _widgetCh = MethodChannel('pibuddy/widget');

  /// 通知点击回跳回调:controller 就绪后注入(load()),参数为 payload(深链 URL)
  static void Function(String payload)? onOpen;

  static bool get _androidReady =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Android 13+ 通知运行时授权由原生发起(requestNotifPermission;须 Activity 上下文)。
  /// 首次冷启动授权弹窗与深链取 initial intent 并行,互不阻塞。
  static Future<void> init() async {
    if (!_androidReady) return;
    try {
      // 超时保险:首帧前的原生调用绝不允许无限挂起(原生分支漏回 result 就是黑屏)
      await _widgetCh
          .invokeMethod<void>('requestNotifPermission')
          .timeout(const Duration(seconds: 3));
    } catch (_) {} // 通知不可用不影响聊天
  }

  /// 挂起决策卡后台提醒:app 在前台时不打扰(界面决策卡/AppBar 警示点已足够)。
  /// 原生 AskNotifier 弹带选项按钮与 RemoteInput 文字回复的交互通知;
  /// 原生侧 markAskSeenIfNew 与小组件轮询补弹去重,同一条决策卡不弹两次。
  static void showAsk({
    required String sessionKey,
    required String title,
    String reqId = '',
    String cwd = '',
    String path = '',
    String hint = '',
    List<String> options = const [],
    int recommended = 0,
  }) {
    if (!_androidReady ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      return;
    }
    unawaited(
      _widgetCh.invokeMethod<void>('showAskNotification', {
        'sid': sessionKey,
        'reqId': reqId,
        'title': title,
        'hint': hint,
        'cwd': cwd,
        'path': path,
        'options': options,
        'recommended': recommended,
      }).catchError((Object _) {}),
    );
  }

  /// 提问已解决(本端回答/另一端回答/任务收尾):精准撤掉对应会话的通知
  static Future<void> cancelAsk(String sessionKey) async {
    if (!_androidReady) return;
    try {
      await _widgetCh.invokeMethod<void>('cancelAskNotification', sessionKey);
    } catch (_) {}
  }

  /// 项目快捷按钮运行结束的后台提醒(app 在前台时不打扰,由界面 toast 承担);
  /// 不路由会话,点开 App 后顶部浮条/运行卡即是结果
  static void showRunDone({required String title, required String body}) {
    if (!_androidReady ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      return;
    }
    unawaited(
      _widgetCh
          .invokeMethod<void>('showRunDone', {'title': title, 'body': body})
          .catchError((Object _) {}),
    );
  }
}
