import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// 后台完成通知(Android);初始化失败不影响聊天
class Notifier {
  static FlutterLocalNotificationsPlugin? _p;

  static Future<void> init() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      final p = FlutterLocalNotificationsPlugin();
      final ok = await p.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        ),
      );
      await p
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.requestNotificationsPermission();
      if (ok ?? false) _p = p;
    } catch (_) {} // 通知不可用不影响聊天
  }

  /// app 在前台时不打扰
  static void notifyIfHidden(String body) {
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed)
      return;
    _p?.show(
      id: 1,
      title: 'PiBuddy',
      body: body,
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          'pibuddy',
          '任务完成',
          importance: Importance.high,
          priority: Priority.high,
        ),
      ),
    );
  }
}
