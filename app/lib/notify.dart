import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// 决策卡后台提醒(Android):其他会话的 ask_user 提问挂起时弹通知,
/// 点击回跳到该会话回答。初始化/发送失败一律静默——通知不可用不影响聊天。
class Notifier {
  static FlutterLocalNotificationsPlugin? _p;
  static const _idMask = 0x7fffffff; // 通知 id 要求非负 int:sessionId.hashCode 取正

  /// 通知点击回跳回调:controller 就绪后注入(load()),参数为 payload
  static void Function(String payload)? onOpen;

  /// 冷启动由通知拉起时的 payload:太早没人接,存下等 controller ready 后 consumeLaunch()
  static String? launchPayload;

  static Future<void> init() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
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
    if (payload != null && payload.isNotEmpty) onOpen?.call(payload); // openAsk 自吞错误,这里不必等
  }

  /// 后台会话挂起提问:弹通知。app 在前台时不打扰(AppBar 警示点已足够)
  static void showAsk({
    required String sessionKey,
    required String title,
    required String payload,
  }) {
    if (_p == null) return;
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      return;
    }
    _p?.show(
      sessionKey.hashCode & _idMask,
      'PiBuddy 等待你的选择',
      title,
      const NotificationDetails(
        android: AndroidNotificationDetails(
          'ask',
          '决策卡提醒',
          channelDescription: '其他会话的 ask_user 提问待回答时提醒',
          importance: Importance.high,
          priority: Priority.high,
        ),
      ),
      payload: payload,
    );
  }

  /// 提问已解决(本端回答/另一端回答/任务收尾):撤掉对应通知
  static Future<void> cancelAsk(String sessionKey) async {
    await _p?.cancel(sessionKey.hashCode & _idMask);
  }

  /// 项目快捷按钮运行结束的后台提醒(app 在前台时不打扰,由界面 toast 承担);
  /// payload 不路由,点开 app 后顶部浮条/会话内即是结果
  static void showRunDone({required String title, required String body}) {
    if (_p == null) return;
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      return;
    }
    _p?.show(
      title.hashCode & _idMask,
      '项目快捷按钮',
      body.isEmpty ? title : '$title\n$body',
      const NotificationDetails(
        android: AndroidNotificationDetails(
          'runs',
          '快捷按钮结果',
          channelDescription: '项目快捷按钮(发版/构建等)运行结束的结果提醒',
          importance: Importance.high,
          priority: Priority.high,
        ),
      ),
    );
  }
}
