import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:pibuddy_app/error_log.dart';
import 'package:pibuddy_app/main.dart' show buildTheme;
import 'package:pibuddy_app/settings.dart';
import 'package:pibuddy_app/store.dart';
import 'package:pibuddy_app/tokens.dart';
import 'package:pibuddy_app/util.dart';
import 'package:pibuddy_app/widgets/settings_screen.dart';

import 'support/fake_server.dart';
import 'support/prefs.dart';

void main() {
  setUp(() {
    initTestEnv();
    ErrorLog.entries.clear();
    appThemeMode.value = ThemeMode.dark;
    Haptics.enabled = true;
    PackageInfo.setMockInitialValues(
      appName: 'PiBuddy',
      packageName: 'dev.sean.pibuddy_app',
      version: '1.2.100',
      buildNumber: '100',
      buildSignature: '',
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('pibuddy/widget'), null);
  });

  Widget wrap(Widget child) => MaterialApp(
    theme: buildTheme(Brightness.dark),
    home: child,
  );

  Future<void> settleAsync(WidgetTester tester) async {
    for (var i = 0; i < 15; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  testWidgets('单台服务器展示四大分组、无底部保存栏，主题/触感实时保存', (
    tester,
  ) async {
    final srv = (await tester.runAsync(() => FakeServer.start()))!;
    addTearDown(() async => await tester.runAsync(() => srv.close()));
    srv.routes['GET /api/version'] = (req, _) => FakeServer.json(req, {
      'latest': '1.2.100',
      'apk': 'PiBuddy-v1.2.100.apk',
    });

    final s1 = ServerProfile(
      id: 'srv_1',
      name: '办公室主机',
      serverUrl: srv.baseUrl,
      token: 'tok',
      cwd: '/home/sean/repo',
    );
    await ServerProfile.save([s1], 'srv_1');
    final settings = Settings(serverUrl: srv.baseUrl, token: 'tok', cwd: s1.cwd);

    await tester.pumpWidget(wrap(SettingsScreen(settings: settings)));
    await settleAsync(tester);

    expect(find.text('保存配置'), findsNothing);
    expect(find.text('连接'), findsOneWidget);
    expect(find.text('办公室主机'), findsOneWidget);
    expect(find.text('使用中'), findsOneWidget);
    expect(find.text('添加服务器'), findsOneWidget);
    expect(find.text('切换或管理服务器'), findsNothing);
    expect(find.text('Pi 扩展'), findsOneWidget);
    expect(find.text('Skill 管理'), findsOneWidget);
    expect(find.text('Pi 包管理'), findsOneWidget);
    expect(find.text('外观与交互'), findsOneWidget);

    // 切换主题为浅色：即时落盘（测试默认视口高 600px，先滚到可见）
    await tester.ensureVisible(find.text('浅色'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('浅色'));
    await tester.pumpAndSettle();
    expect(appThemeMode.value, ThemeMode.light);
    expect((Store.instance as MemStore)[K.themeMode], 'light');

    // 关闭触感反馈：即时落盘
    await tester.ensureVisible(find.text('触感反馈'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('触感反馈'));
    await tester.pumpAndSettle();
    expect(Haptics.enabled, isFalse);
    expect((Store.instance as MemStore)[K.haptics], 'off');

    // 滚动到底部看诊断与版本（无更新时不显示顶部横幅）
    await tester.drag(find.byType(ListView), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(find.text('诊断与关于'), findsOneWidget);
    expect(find.text('正常'), findsOneWidget);
    expect(find.text('已是最新版本'), findsOneWidget);
    expect(find.textContaining('发现新版本'), findsNothing);
  });

  testWidgets('多台服务器进入管理页切换即时生效，并同步到 Settings 与存储', (
    tester,
  ) async {
    final srv = (await tester.runAsync(() => FakeServer.start()))!;
    addTearDown(() async => await tester.runAsync(() => srv.close()));
    srv.routes['GET /api/version'] = (req, _) => FakeServer.json(req, {
      'latest': '1.2.100',
      'apk': 'PiBuddy-v1.2.100.apk',
    });

    final s1 = ServerProfile(
      id: 'srv_1',
      name: '办公室',
      serverUrl: srv.baseUrl,
      token: 'tok1',
      cwd: '/work/a',
    );
    final s2 = ServerProfile(
      id: 'srv_2',
      name: '家里 NAS',
      serverUrl: 'http://192.168.1.99:8788',
      token: 'tok2',
      cwd: '/work/b',
    );
    await ServerProfile.save([s1, s2], 'srv_1');
    final settings = Settings(serverUrl: srv.baseUrl, token: 'tok1', cwd: s1.cwd);

    await tester.pumpWidget(wrap(SettingsScreen(settings: settings)));
    await settleAsync(tester);

    expect(find.text('切换或管理服务器'), findsOneWidget);
    expect(find.text('共 2 台'), findsOneWidget);

    await tester.tap(find.text('切换或管理服务器'));
    await tester.pumpAndSettle();
    expect(find.text('服务器管理'), findsOneWidget);

    // 切换到第二台服务器
    await tester.tap(find.text('家里 NAS'));
    await tester.pumpAndSettle();

    expect(settings.serverUrl, 'http://192.168.1.99:8788');
    expect(settings.token, 'tok2');
    expect(settings.cwd, '/work/b');
    expect((Store.instance as MemStore)[K.activeServerId], 'srv_2');

    // 返回设置主页后，连接主卡已更新为「家里 NAS」
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('家里 NAS'), findsOneWidget);
  });

  testWidgets(
    '有新版本置顶横幅 + 错误计数 + Android 桌面小组件子页',
    (tester) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('pibuddy/widget'), (
            call,
          ) async {
            if (call.method == 'widgetCount') return 2;
            if (call.method == 'diag') return 'ok-line-1';
            return null;
          });

      final srv = (await tester.runAsync(() => FakeServer.start()))!;
      addTearDown(() async => await tester.runAsync(() => srv.close()));
      srv.routes['GET /api/version'] = (req, _) => FakeServer.json(req, {
        'latest': '1.3.0',
        'apk': 'PiBuddy-v1.3.0.apk',
      });

      final s1 = ServerProfile(
        id: 'srv_1',
        name: '主力机',
        serverUrl: srv.baseUrl,
        token: 'tok',
        cwd: '/work',
      );
      await ServerProfile.save([s1], 'srv_1');
      ErrorLog.entries.addAll(['err1', 'err2', 'err3']);
      final settings = Settings(
        serverUrl: srv.baseUrl,
        token: 'tok',
        cwd: s1.cwd,
      );

      await tester.pumpWidget(wrap(SettingsScreen(settings: settings)));
      await settleAsync(tester);

      // 顶部高亮更新横幅
      expect(find.text('发现新版本 v1.3.0'), findsOneWidget);

      // 滚到底部看桌面小组件计数、错误计数和版本行
      await tester.drag(find.byType(ListView), const Offset(0, -600));
      await tester.pumpAndSettle();
      expect(find.text('已添加 2 个'), findsOneWidget);
      expect(find.text('3 条'), findsOneWidget);
      expect(find.text('v1.2.100 → v1.3.0 可用'), findsOneWidget);

      // 进入桌面小组件与后台子页
      await tester.ensureVisible(find.text('桌面小组件与后台'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('桌面小组件与后台'));
      await tester.pumpAndSettle();
      expect(find.text('通知与后台保活清单'), findsOneWidget);
      expect(find.text('小组件诊断'), findsOneWidget);

      // 点开诊断弹窗可看到内容与复制按钮
      await tester.ensureVisible(find.text('小组件诊断'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('小组件诊断'));
      await tester.pumpAndSettle();
      expect(find.text('ok-line-1'), findsOneWidget);
      expect(find.text('复制'), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
