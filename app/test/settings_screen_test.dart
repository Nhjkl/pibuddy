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
import 'package:pibuddy_app/widget_sync.dart';
import 'package:pibuddy_app/widgets/settings_screen.dart';

import 'support/fake_server.dart';
import 'support/prefs.dart';

void main() {
  setUp(() {
    initTestEnv();
    ErrorLog.entries.clear();
    SettingsScreen.clearSummaryCache();
    appThemeMode.value = ThemeMode.dark;
    appColorTheme.value = AppColorTheme.deepSpace;
    WidgetSync.resetDedupeForTest();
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
    final srv2 = (await tester.runAsync(() => FakeServer.start()))!;
    addTearDown(() async {
      await tester.runAsync(() => srv.close());
      await tester.runAsync(() => srv2.close());
    });
    srv.routes['GET /api/version'] = (req, _) => FakeServer.json(req, {
      'latest': '1.2.100',
      'apk': 'PiBuddy-v1.2.100.apk',
    });
    srv2.routes['GET /api/version'] = (req, _) => FakeServer.json(req, {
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
      serverUrl: srv2.baseUrl,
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
    await settleAsync(tester);

    expect(settings.serverUrl, srv2.baseUrl);
    expect(settings.token, 'tok2');
    expect(settings.cwd, '/work/b');
    expect((Store.instance as MemStore)[K.activeServerId], 'srv_2');

    // 返回设置主页后，连接主卡已更新为「家里 NAS」
    await tester.pageBack();
    await settleAsync(tester);
    expect(find.text('家里 NAS'), findsOneWidget);
  });

  testWidgets(
    '切换配色主题与明暗模式：即时落盘并同步 Android 桌面小组件',
    (tester) async {
      final themeCalls = <Map<Object?, Object?>>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('pibuddy/widget'), (
            call,
          ) async {
            if (call.method == 'widgetCount') return 1;
            if (call.method == 'syncTheme') {
              themeCalls.add(call.arguments as Map<Object?, Object?>);
            }
            return null;
          });

      final srv = (await tester.runAsync(() => FakeServer.start()))!;
      addTearDown(() async => await tester.runAsync(() => srv.close()));
      srv.routes['GET /api/version'] = (req, _) => FakeServer.json(req, {
        'latest': '1.2.100',
        'apk': 'PiBuddy-v1.2.100.apk',
      });

      final s1 = ServerProfile(
        id: 'srv_1',
        name: '主力机',
        serverUrl: srv.baseUrl,
        token: 'tok',
        cwd: '/work',
      );
      await ServerProfile.save([s1], 'srv_1');
      final settings = Settings(
        serverUrl: srv.baseUrl,
        token: 'tok',
        cwd: s1.cwd,
      );

      await tester.pumpWidget(wrap(SettingsScreen(settings: settings)));
      await settleAsync(tester);

      // 滚到「外观与交互」组，四套配色均可见，点「石墨信号」即时落盘并触发 syncTheme
      await tester.drag(find.byType(ListView), const Offset(0, -350));
      await tester.pumpAndSettle();
      expect(find.text('静谧深空'), findsOneWidget);
      expect(find.text('石墨信号'), findsOneWidget);
      expect(find.text('松烟青瓷'), findsOneWidget);
      expect(find.text('工坊纸墨'), findsOneWidget);

      await tester.tap(find.text('石墨信号'));
      await tester.pumpAndSettle();
      expect(appColorTheme.value, AppColorTheme.graphite);
      expect((Store.instance as MemStore)[K.colorTheme], 'graphite');
      expect(themeCalls.last, {'colorTheme': 'graphite', 'themeMode': 'dark'});

      // 切换明暗模式为浅色 → 也带最新配色同步给桌面小组件
      await tester.ensureVisible(find.text('浅色'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('浅色'));
      await tester.pumpAndSettle();
      expect(appThemeMode.value, ThemeMode.light);
      expect(themeCalls.last, {'colorTheme': 'graphite', 'themeMode': 'light'});

      // 再切「工坊纸墨」
      await tester.ensureVisible(find.text('工坊纸墨'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('工坊纸墨'));
      await tester.pumpAndSettle();
      expect(appColorTheme.value, AppColorTheme.atelier);
      expect((Store.instance as MemStore)[K.colorTheme], 'atelier');
      expect(themeCalls.last, {'colorTheme': 'atelier', 'themeMode': 'light'});
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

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

  testWidgets('Pi 扩展异步摘要显示计数/异常/可更新，切服后自动更新', (tester) async {
    final srvA = (await tester.runAsync(() => FakeServer.start()))!;
    final srvB = (await tester.runAsync(() => FakeServer.start()))!;
    addTearDown(() async {
      await tester.runAsync(() => srvA.close());
      await tester.runAsync(() => srvB.close());
    });

    // 服务器 A:3/4 skill 启用,2 个包(查更新时有 1 个可更新),2 个 MCP,1 个插件 + 1 个报错
    srvA.routes['GET /api/version'] = (req, _) => FakeServer.json(req, {
      'latest': '1.2.100',
      'apk': 'PiBuddy-v1.2.100.apk',
    });
    srvA.routes['GET /api/overview'] = (req, _) => FakeServer.json(req, {
      'skills': {'total': 4, 'enabled': 3, 'diagnostics': 0},
      'packages': {'total': 2, 'failures': 0},
      'mcp': {'count': 2},
      'extensions': {'count': 1, 'errors': 1},
    });
    // Pi 包管理页仍走 /api/packages(列表 + updates=1 查更新)
    srvA.routes['GET /api/packages'] = (req, _) {
      final hasUpd = req.uri.queryParameters['updates'] == '1';
      return FakeServer.json(req, {
        'packages': [
          {
            'source': 'npm:pkg-a',
            'name': 'pkg-a',
            'scope': 'user',
            'installed': true,
            'version': '1.0.0',
            'skills': 1,
            'extensions': 0,
            if (hasUpd) 'update': {'displayName': 'pkg-a@1.1.0'},
          },
          {
            'source': 'npm:pkg-b',
            'name': 'pkg-b',
            'scope': 'user',
            'installed': true,
            'version': '2.0.0',
            'skills': 0,
            'extensions': 1,
          },
        ],
        'failures': [],
        'offline': false,
        'cwd': '/work/a',
      });
    };

    // 服务器 B:全部启用 2 个 skill,0 包 + 1 异常,0 MCP,3 插件无错
    srvB.routes['GET /api/version'] = (req, _) => FakeServer.json(req, {
      'latest': '1.2.100',
      'apk': 'PiBuddy-v1.2.100.apk',
    });
    srvB.routes['GET /api/overview'] = (req, _) => FakeServer.json(req, {
      'skills': {'total': 2, 'enabled': 2, 'diagnostics': 0},
      'packages': {'total': 0, 'failures': 1},
      'mcp': {'count': 0},
      'extensions': {'count': 3, 'errors': 0},
    });

    final s1 = ServerProfile(
      id: 'srv_a',
      name: '机器 A',
      serverUrl: srvA.baseUrl,
      token: 'tok',
      cwd: '/work/a',
    );
    final s2 = ServerProfile(
      id: 'srv_b',
      name: '机器 B',
      serverUrl: srvB.baseUrl,
      token: 'tok',
      cwd: '/work/b',
    );
    await ServerProfile.save([s1, s2], 'srv_a');
    final settings = Settings(
      serverUrl: srvA.baseUrl,
      token: 'tok',
      cwd: s1.cwd,
    );

    await tester.pumpWidget(wrap(SettingsScreen(settings: settings)));
    await settleAsync(tester);

    expect(find.text('3/4 启用'), findsOneWidget);
    expect(find.text('2 个'), findsNWidgets(2)); // Pi 包 2 个 + MCP 2 个
    expect(find.text('1 个报错'), findsOneWidget);
    // 默认打开设置页不得自动发 updates=1 联网查更新
    expect(
      srvA.hits.where((h) => h.contains('updates=1')),
      isEmpty,
    );

    // 进 Pi 包管理页手动点「检查更新」,返回后「Pi 包管理」行应显示「1 个可更新」胶囊
    await tester.tap(find.text('Pi 包管理'));
    await settleAsync(tester);
    await tester.tap(find.byTooltip('检查更新'));
    await settleAsync(tester);
    await tester.pageBack();
    await settleAsync(tester);
    expect(find.text('1 个可更新'), findsOneWidget);

    // 切换到服务器 B 后,四项摘要切到 B 的结果
    await tester.tap(find.text('切换或管理服务器'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('机器 B'));
    await settleAsync(tester);
    await tester.pageBack();
    await settleAsync(tester);

    expect(find.text('2 个'), findsOneWidget); // Skill 2/2 启用
    expect(find.text('1 个异常'), findsOneWidget); // Pi 包 failure
    expect(find.text('未配置'), findsOneWidget); // MCP 0
    expect(find.text('3 个'), findsOneWidget); // 插件 3
    expect(find.text('1 个可更新'), findsNothing);
  });

  testWidgets('编辑服务器子页:URL 校验拦截测试与浏览、测试成功/失败与改字段重置状态', (
    tester,
  ) async {
    final srv = (await tester.runAsync(() => FakeServer.start()))!;
    addTearDown(() async => await tester.runAsync(() => srv.close()));
    var failHealth = false;
    srv.routes['GET /api/health'] = (req, _) {
      if (failHealth) {
        return FakeServer.json(req, {'error': 'unauthorized'}, status: 401);
      }
      return FakeServer.json(req, {'ok': true});
    };

    final profile = ServerProfile(
      id: 'srv_new',
      name: '',
      serverUrl: 'not-a-url',
      token: 'tok',
      cwd: '/work',
    );
    bool? savedResult;

    await tester.pumpWidget(
      wrap(
        Builder(
          builder: (ctx) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  savedResult = await Navigator.push<bool>(
                    ctx,
                    MaterialPageRoute(
                      builder: (_) =>
                          ServerEditPage(profile: profile, isNew: true),
                    ),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('添加服务器'), findsOneWidget);
    expect(find.text('连接信息'), findsOneWidget);
    expect(find.text('默认工作目录'), findsOneWidget);

    // 非法地址点「测试」先走内联校验,不发请求
    await tester.tap(find.text('测试'));
    await tester.pumpAndSettle();
    expect(find.text('地址需以 http:// 或 https:// 开头'), findsOneWidget);
    expect(srv.hitsOf('GET', '/api/health'), 0);

    // 非法地址点「浏览服务器目录」也拦截,不进目录页
    await tester.ensureVisible(find.text('浏览服务器目录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('浏览服务器目录'));
    await tester.pumpAndSettle();
    expect(find.text('添加服务器'), findsOneWidget);

    // 改为合法地址并测试连接 → 显示「连接成功」与耗时胶囊
    final urlField = find.widgetWithText(TextField, '服务器地址');
    await tester.ensureVisible(urlField);
    await tester.enterText(urlField, srv.baseUrl);
    await tester.pumpAndSettle();
    expect(find.text('地址需以 http:// 或 https:// 开头'), findsNothing);

    await tester.tap(find.text('测试'));
    await settleAsync(tester);
    expect(find.text('连接成功'), findsOneWidget);
    expect(find.textContaining('ms'), findsOneWidget);
    expect(find.text('重测'), findsOneWidget);

    // 修改令牌后,旧的「连接成功」自动重置回空闲态
    final tokenField = find.widgetWithText(TextField, '访问令牌 (Token)');
    await tester.enterText(tokenField, 'bad-tok');
    await tester.pumpAndSettle();
    expect(find.text('连接成功'), findsNothing);
    expect(find.text('测试连接'), findsOneWidget);

    // 令牌错误 → 显示友好报错与「重试」
    failHealth = true;
    await tester.tap(find.text('测试'));
    await settleAsync(tester);
    expect(find.text('连接失败'), findsOneWidget);
    expect(find.textContaining('令牌校验失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);

    // 保存时名称为空自动取 host 回填
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(savedResult, isTrue);
    expect(profile.name, '127.0.0.1');
    expect(profile.serverUrl, srv.baseUrl);
    expect(profile.token, 'bad-tok');
    expect(profile.cwd, '/work');
  });
}
