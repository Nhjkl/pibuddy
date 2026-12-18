import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:pibuddy_app/error_log.dart';
import 'package:pibuddy_app/main.dart' show buildTheme;
import 'package:pibuddy_app/prefs.dart';
import 'package:pibuddy_app/settings.dart';
import 'package:pibuddy_app/store.dart';
import 'package:pibuddy_app/tokens.dart';
import 'package:pibuddy_app/widget_sync.dart';
import 'package:pibuddy_app/widgets/server_edit_page.dart';
import 'package:pibuddy_app/widgets/settings_screen.dart';

import 'support/fake_server.dart';
import 'support/prefs.dart';

void main() {
  setUp(() {
    initTestEnv();
    ErrorLog.entries.clear();
    SettingsScreen.clearSummaryCache();
    WidgetSync.resetDedupeForTest();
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

  Widget wrap(Widget child) =>
      MaterialApp(theme: buildTheme(Brightness.dark), home: child);

  /// 预置服务器到 MemStore:ServerRegistry.load 时从这里读
  /// (真源已在 registry,测试只负责种子数据)
  Future<void> seedServers(List<ServerProfile> list, String activeId) async {
    final mem = Store.instance as MemStore;
    await mem.setString(
      K.servers,
      jsonEncode(list.map((s) => s.toJson()).toList()),
    );
    await mem.setString(K.activeServerId, activeId);
  }

  Future<void> settleAsync(WidgetTester tester) async {
    for (var i = 0; i < 15; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  testWidgets('单台服务器展示四大分组、无底部保存栏，主题/触感实时保存', (tester) async {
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
    await seedServers([s1], 'srv_1');
    final settings = Settings(
      serverUrl: srv.baseUrl,
      token: 'tok',
      cwd: s1.cwd,
    );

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
    expect(find.text('Pi 包管理'), findsNothing);
    expect(find.text('外观与交互'), findsOneWidget);

    // 切换主题为浅色：即时落盘（测试默认视口高 600px，先滚到可见）
    await tester.ensureVisible(find.byKey(const ValueKey('theme-toggle-浅色模式')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('theme-toggle-浅色模式')));
    await tester.pumpAndSettle();
    expect(Prefs.instance.mode, ThemeMode.light);
    expect((Store.instance as MemStore)[K.themeMode], 'light');

    // 开启简洁模式：即时落盘并同步到 Settings
    await tester.ensureVisible(find.text('简洁模式'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('简洁模式'));
    await tester.pumpAndSettle();
    expect(settings.compact, isTrue);
    expect(await Store.instance.getBool(K.compact), isTrue);

    // 滚动到底部看诊断与版本（无更新时不显示顶部横幅）
    await tester.drag(find.byType(ListView), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(find.text('诊断与关于'), findsOneWidget);
    expect(find.text('正常'), findsOneWidget);
    expect(find.text('已是最新版本'), findsOneWidget);
    expect(find.textContaining('发现新版本'), findsNothing);
  });

  testWidgets('多台服务器进入管理页切换即时生效，并同步到 Settings 与存储', (tester) async {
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
    await seedServers([s1, s2], 'srv_1');
    final settings = Settings(
      serverUrl: srv.baseUrl,
      token: 'tok1',
      cwd: s1.cwd,
    );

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

  testWidgets('切换配色主题与明暗模式：即时落盘', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('pibuddy/widget'), (
          call,
        ) async {
          if (call.method == 'widgetCount') return 1;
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
    await seedServers([s1], 'srv_1');
    final settings = Settings(
      serverUrl: srv.baseUrl,
      token: 'tok',
      cwd: s1.cwd,
    );

    await tester.pumpWidget(wrap(SettingsScreen(settings: settings)));
    await settleAsync(tester);

    // 滚到「外观与交互」组，两套配色均可见，点「苔原松绿」即时落盘
    await tester.drag(find.byType(ListView), const Offset(0, -350));
    await tester.pumpAndSettle();
    expect(find.text('静谧深空'), findsOneWidget);
    expect(find.text('苔原松绿'), findsOneWidget);

    await tester.tap(find.text('苔原松绿'));
    await tester.pumpAndSettle();
    expect(Prefs.instance.color, AppColorTheme.tundra);
    expect((Store.instance as MemStore)[K.colorTheme], 'tundra');

    // 切换明暗模式为浅色
    await tester.ensureVisible(find.byKey(const ValueKey('theme-toggle-浅色模式')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('theme-toggle-浅色模式')));
    await tester.pumpAndSettle();
    expect(Prefs.instance.mode, ThemeMode.light);
    expect((Store.instance as MemStore)[K.themeMode], 'light');

    // 再切回「静谧深空」
    await tester.ensureVisible(find.text('静谧深空'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('静谧深空'));
    await tester.pumpAndSettle();
    expect(Prefs.instance.color, AppColorTheme.deepSpace);
    expect((Store.instance as MemStore)[K.colorTheme], 'deep_space');
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('有新版本置顶横幅 + 错误计数 + Android 桌面小组件子页', (tester) async {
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
    srv.routes['GET /api/version'] = (req, _) =>
        FakeServer.json(req, {'latest': '1.3.0', 'apk': 'PiBuddy-v1.3.0.apk'});

    final s1 = ServerProfile(
      id: 'srv_1',
      name: '主力机',
      serverUrl: srv.baseUrl,
      token: 'tok',
      cwd: '/work',
    );
    await seedServers([s1], 'srv_1');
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
    expect(find.text('通知与后台保活'), findsOneWidget);
    expect(find.text('自启动'), findsNothing); // 清单默认收起
    expect(find.text('小组件诊断'), findsOneWidget);

    // 展开清单
    await tester.tap(find.text('通知与后台保活'));
    await tester.pumpAndSettle();
    expect(find.text('自启动'), findsOneWidget);
    expect(find.text('多任务锁定'), findsOneWidget);
    expect(find.text('收起清单'), findsOneWidget);

    // 点开诊断弹窗可看到内容与复制按钮
    await tester.ensureVisible(find.text('小组件诊断'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('小组件诊断'));
    await tester.pumpAndSettle();
    expect(find.text('ok-line-1'), findsOneWidget);
    expect(find.text('复制'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Pi 扩展异步摘要显示计数/异常/可更新，切服后自动更新', (tester) async {
    final srvA = (await tester.runAsync(() => FakeServer.start()))!;
    final srvB = (await tester.runAsync(() => FakeServer.start()))!;
    addTearDown(() async {
      await tester.runAsync(() => srvA.close());
      await tester.runAsync(() => srvB.close());
    });

    // 服务器 A:3/4 skill 启用,2 个 MCP,1 个插件 + 1 个报错
    srvA.routes['GET /api/version'] = (req, _) => FakeServer.json(req, {
      'latest': '1.2.100',
      'apk': 'PiBuddy-v1.2.100.apk',
    });
    srvA.routes['GET /api/overview'] = (req, _) => FakeServer.json(req, {
      'skills': {'total': 4, 'enabled': 3, 'diagnostics': 0},
      'mcp': {'count': 2},
      'extensions': {'count': 1, 'errors': 1},
    });
    // 服务器 B:全部启用 2 个 skill,0 MCP,3 插件无错
    srvB.routes['GET /api/version'] = (req, _) => FakeServer.json(req, {
      'latest': '1.2.100',
      'apk': 'PiBuddy-v1.2.100.apk',
    });
    srvB.routes['GET /api/overview'] = (req, _) => FakeServer.json(req, {
      'skills': {'total': 2, 'enabled': 2, 'diagnostics': 0},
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
    await seedServers([s1, s2], 'srv_a');
    final settings = Settings(
      serverUrl: srvA.baseUrl,
      token: 'tok',
      cwd: s1.cwd,
    );

    await tester.pumpWidget(wrap(SettingsScreen(settings: settings)));
    await settleAsync(tester);

    expect(find.text('3/4 启用'), findsOneWidget);
    expect(find.text('2 个'), findsOneWidget); // MCP 2 个
    expect(find.text('1 个报错'), findsOneWidget);
    // 切换到服务器 B 后,三项摘要切到 B 的结果
    await tester.tap(find.text('切换或管理服务器'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('机器 B'));
    await settleAsync(tester);
    await tester.pageBack();
    await settleAsync(tester);

    expect(find.text('2 个'), findsOneWidget); // Skill 2/2 启用
    expect(find.text('未配置'), findsOneWidget); // MCP 0
    expect(find.text('3 个'), findsOneWidget); // 插件 3
  });

  testWidgets('编辑服务器子页:URL 校验拦截测试与浏览、测试成功/失败与改字段重置状态', (tester) async {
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
    ServerProfile? savedResult;

    await tester.pumpWidget(
      wrap(
        Builder(
          builder: (ctx) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  savedResult = await Navigator.push<ServerProfile>(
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

    // 保存时名称为空自动取 host 回填;copyWith 出新对象回传,原 profile 不再被原地改
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(savedResult?.name, '127.0.0.1');
    expect(savedResult?.serverUrl, srv.baseUrl);
    expect(savedResult?.token, 'bad-tok');
    expect(savedResult?.cwd, '/work');
    expect(identical(savedResult, profile), isFalse);
  });

  testWidgets('Pi 扩展摘要含子代理计数(overview 的 agents 域)', (tester) async {
    final srv = (await tester.runAsync(() => FakeServer.start()))!;
    addTearDown(() async => await tester.runAsync(() => srv.close()));
    srv.routes['GET /api/version'] = (req, _) => FakeServer.json(req, {
      'latest': '1.2.100',
      'apk': 'PiBuddy-v1.2.100.apk',
    });
    srv.routes['GET /api/overview'] = (req, _) => FakeServer.json(req, {
      'skills': {'total': 1, 'enabled': 1, 'diagnostics': 0},
      'agents': {'count': 3, 'enabled': 2},
      'mcp': {'count': 0},
      'extensions': {'count': 0, 'errors': 0},
    });
    await seedServers([
      ServerProfile(
        id: 's',
        name: '本机',
        serverUrl: srv.baseUrl,
        token: 'tok',
        cwd: '/work',
      ),
    ], 's');
    final settings = Settings(
      serverUrl: srv.baseUrl,
      token: 'tok',
      cwd: '/work',
    );
    await tester.pumpWidget(wrap(SettingsScreen(settings: settings)));
    await settleAsync(tester);

    expect(find.text('2/3 启用'), findsOneWidget);
  });
}
