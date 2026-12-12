import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// 决策卡后台提醒(Android):挂起提问时通过原生 AskNotifier 弹带操作按钮与直接回复的
/// 交互通知(不进 App 即可点选或文字回复),点击主体直跳对应会话。初始化/发送失败一律静默。
class Notifier {
  static FlutterLocalNotificationsPlugin? _p;
  static bool _androidReady = false;
  static const _widgetCh = MethodChannel('pibuddy/widget');
  static const _idMask = 0x7fffffff; // 通知 id 要求非负 int:sessionId.hashCode 取正

  /// 通知点击回跳回调:controller 就绪后注入(load()),参数为 payload
  static void Function(String payload)? onOpen;

  /// 冷启动由通知拉起时的 payload:太早没人接,存下等 controller ready 后 consumeLaunch()
  static String? launchPayload;

  static Future<void> init() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    _androidReady = true;
    try {
      final p = FlutterLocalNotificationsPlugin();
      final launch = await p.getNotificationAppLaunchDetails();
      if (launch?.didNotificationLaunchApp ?? false) {
        launchPayload = launch?.notificationResponse?.payload;
      }
      final ok = await p.initialize(
        const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        ),
        onDidReceiveNotificationResponse: (r) => onOpen?.call(r.payload ?? ''),
      );
      await p
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.requestNotificationsPermission(); // Android 13+ 运行时授权
      if (ok ?? false) _p = p;
    } catch (_) {} // 通知不可用不影响聊天
  }

  /// controller 就绪后消费冷启动 payload,回跳到待答会话
  static Future<void> consumeLaunch() async {
    final payload = launchPayload;
    launchPayload = null;
    if (payload != null && payload.isNotEmpty) {
      onOpen?.call(payload); // openAsk 自吞错误,这里不必等
    }
  }

  /// 挂起决策卡后台提醒:app 在前台时不打扰(界面决策卡/AppBar 警示点已足够)。
  /// Android 优先走原生 AskNotifier(带直接选项按钮与 RemoteInput 快捷文字回复),
  /// 其余路径静默忽略。
  static void showAsk({
    required String sessionKey,
    required String title,
    required String payload,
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
      _widgetCh
          .invokeMethod<void>('showAskNotification', {
            'sid': sessionKey,
            'reqId': reqId,
            'title': title,
            'hint': hint,
            'cwd': cwd,
            'path': path,
            'options': options,
            'recommended': recommended,
          })
          .catchError((Object _) {
            _post(sessionKey.hashCode & _idMask, 'PiBuddy 等待你的选择', title, (
              'ask',
              '决策卡提醒',
              '其他会话的 ask_user 提问待回答时提醒',
            ), payload: payload);
          }),
    );
  }

  /// 提问已解决(本端回答/另一端回答/任务收尾):精准撤掉对应会话的通知
  static Future<void> cancelAsk(String sessionKey) async {
    await _p?.cancel(sessionKey.hashCode & _idMask);
    if (_androidReady) {
      try {
        await _widgetCh.invokeMethod<void>('cancelAskNotification', sessionKey);
      } catch (_) {}
    }
  }

  /// 项目快捷按钮运行结束的后台提醒(app 在前台时不打扰,由界面 toast 承担);
  /// payload 不路由,点开 app 后顶部浮条/会话内即是结果
  static void showRunDone({required String title, required String body}) =>
      _post(
        title.hashCode & _idMask,
        '项目快捷按钮',
        body.isEmpty ? title : '$title\n$body',
        ('runs', '快捷按钮结果', '项目快捷按钮(发版/构建等)运行结束的结果提醒'),
      );

  /// 两条提醒共用:app 在前台不打扰;通道一律高优先级。ch = (通道 id, 通道名, 通道说明)
  static void _post(
    int id,
    String title,
    String body,
    (String, String, String) ch, {
    String? payload,
  }) {
    if (_p == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      return;
    }
    final (chId, chName, chDesc) = ch;
    _p?.show(
      id,
      title,
      body,
      NotificationDetails(
        android: AndroidNotificationDetails(
          chId,
          chName,
          channelDescription: chDesc,
          importance: Importance.high,
          priority: Priority.high,
        ),
      ),
      payload: payload,
    );
  }
}
