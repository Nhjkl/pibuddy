import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_local_notifications_platform_interface/flutter_local_notifications_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/notify.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const ch = MethodChannel('dexterous.com/flutter/local_notifications');
  final calls = <MethodCall>[];
  var restore = () {};

  setUp(() {
    calls.clear();
    final orig = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    orig.setMockMethodCallHandler(ch, (call) async {
      calls.add(call);
      if (call.method == 'initialize') return true;
      return true;
    });
    restore = () { orig.setMockMethodCallHandler(ch, null); };
  });

  tearDown(restore);

  test('Android 初始化成功后可发通知', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    // 纯 Dart 测试环境没有插件注册(instance 是 late final 未初始化),直接挂 Android 实现
    FlutterLocalNotificationsPlatform.instance = AndroidFlutterLocalNotificationsPlugin();
    await Notifier.init();
  });

  test('前台(resumed)不通知,后台才通知', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    FlutterLocalNotificationsPlatform.instance = AndroidFlutterLocalNotificationsPlugin();
    final binding = TestWidgetsFlutterBinding.instance;

    // 前台:不应调用插件 show
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    Notifier.notifyIfHidden('任务完成');
    expect(calls.where((c) => c.method == 'show'), isEmpty);

    // 后台:应调用插件 show 且带正确标题/正文
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    Notifier.notifyIfHidden('测试会话 · 回复完成');
    final show = calls.where((c) => c.method == 'show').toList();
    expect(show, hasLength(1));
    expect(show.first.arguments, isA<Map>().having((a) => a['title'], 'title', 'PiBuddy').having((a) => a['body'], 'body', '测试会话 · 回复完成'));
  });
}
