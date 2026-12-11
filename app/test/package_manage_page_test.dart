import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/settings.dart';
import 'package:pibuddy_app/widgets/package_manage_page.dart';

import 'support/fake_server.dart';

Map<String, dynamic> _pkg({
  required String source,
  required String name,
  String scope = 'user',
  bool filtered = false,
  bool installed = true,
  String? installedPath = '/home/u/.pi/agent/npm/node_modules/x',
  String? version = '1.0.0',
  int skills = 1,
  int extensions = 0,
  String? updateDisplayName,
}) => {
  'source': source,
  'name': name,
  'scope': scope,
  'filtered': filtered,
  'installed': installed,
  'installedPath': installedPath,
  'version': version,
  'skills': skills,
  'extensions': extensions,
  'update': updateDisplayName == null
      ? null
      : {'displayName': updateDisplayName},
};

Widget _wrap(Widget child) => MaterialApp(home: child);

void main() {
  testWidgets('列表分组、版本、贡献计数与本地包不显示更新按钮', (t) async {
    final api = FakeApi()
      ..onGetQ = (path, q) => {
        'packages': [
          _pkg(
            source: 'npm:pi-foo',
            name: 'pi-foo',
            version: '1.2.3',
            skills: 2,
            extensions: 1,
          ),
          _pkg(
            source: 'git:github.com/a/b',
            name: 'a/b',
            scope: 'project',
            version: '0.5.0',
            skills: 0,
            extensions: 1,
          ),
          _pkg(
            source: '/home/u/my-local',
            name: 'my-local',
            version: '0.1.0',
            skills: 1,
            extensions: 0,
          ),
        ],
        'failures': [],
        'offline': false,
        'cwd': '/proj',
      };
    await t.pumpWidget(
      _wrap(
        PackageManagePage(
          settings: Settings(cwd: '/proj'),
          api: api,
        ),
      ),
    );
    await t.pumpAndSettle();

    expect(find.text('全局包 (2)'), findsOneWidget);
    expect(find.text('本项目包 (1)'), findsOneWidget);
    expect(find.text('pi-foo'), findsOneWidget);
    expect(find.text('v1.2.3'), findsOneWidget);
    expect(find.textContaining('2 Skill · 1 插件'), findsOneWidget);
    expect(find.text('a/b'), findsOneWidget);
    expect(find.text('my-local'), findsOneWidget);
    // 远程包有更新按钮,本地包无
    expect(find.byKey(const ValueKey('pkg-update-npm:pi-foo')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('pkg-update-git:github.com/a/b')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('pkg-update-/home/u/my-local')),
      findsNothing,
    );
  });

  testWidgets('检查更新 → 单包更新实时进度回显 → 升版本且保留其余包待更新徽标', (t) async {
    final progress = StreamController<Map<String, dynamic>>.broadcast();
    final updDone = Completer<Map<String, dynamic>>();
    final postedBodies = <Map<String, dynamic>?>[];

    final api = FakeApi()
      ..onGetQ = (path, q) {
        final check = q?['updates'] == '1';
        return {
          'packages': [
            _pkg(
              source: 'npm:pi-foo',
              name: 'pi-foo',
              version: '1.0.0',
              updateDisplayName: check ? 'pi-foo' : null,
            ),
            _pkg(
              source: 'npm:pi-bar',
              name: 'pi-bar',
              version: '2.0.0',
              updateDisplayName: check ? 'pi-bar' : null,
            ),
          ],
          'failures': [],
          'offline': false,
          'cwd': '/proj',
        };
      }
      ..onPost = (path, body) {
        postedBodies.add(body);
        return updDone.future;
      };

    await t.pumpWidget(
      _wrap(
        PackageManagePage(
          settings: Settings(cwd: '/proj'),
          api: api,
          progressStream: progress.stream,
        ),
      ),
    );
    await t.pumpAndSettle();

    // 点右上角检查更新
    await t.tap(find.byKey(const ValueKey('pkg-check-updates')));
    await t.pumpAndSettle();
    expect(api.getQueries.last?['updates'], '1');
    expect(find.text('共 2 个包 · 2 个可更新'), findsOneWidget);
    expect(find.text('有更新'), findsNWidgets(2));

    // 点 pi-foo 的单包更新
    await t.tap(find.byKey(const ValueKey('pkg-update-npm:pi-foo')));
    await t.pump();
    expect(find.byKey(const ValueKey('pkg-progress-card')), findsOneWidget);
    expect(find.text('正在更新 pi-foo…'), findsOneWidget);

    // 推实时 SSE 进度
    progress.add({
      't': 'package_progress',
      'source': 'npm:pi-foo',
      'action': 'update',
      'type': 'start',
      'message': 'Updating npm:pi-foo...',
    });
    await t.pump();
    expect(find.text('Updating npm:pi-foo...'), findsOneWidget);

    // 服务端返回新列表(不带 update 字段)
    updDone.complete({
      'ok': true,
      'packages': [
        _pkg(source: 'npm:pi-foo', name: 'pi-foo', version: '1.5.0'),
        _pkg(source: 'npm:pi-bar', name: 'pi-bar', version: '2.0.0'),
      ],
      'failures': [],
      'offline': false,
      'cwd': '/proj',
    });
    await t.pumpAndSettle();

    expect(postedBodies, [
      {'source': 'npm:pi-foo'},
    ]);
    expect(find.byKey(const ValueKey('pkg-progress-card')), findsNothing);
    expect(find.text('v1.5.0'), findsOneWidget);
    expect(find.text('已更新: pi-foo 1.0.0 → 1.5.0'), findsOneWidget);
    // pi-bar 没动,保留之前查出的「有更新」徽标
    expect(find.text('有更新'), findsOneWidget);
    expect(find.text('共 2 个包 · 1 个可更新'), findsOneWidget);

    await progress.close();
  });

  testWidgets('离线模式:展示离线横幅、禁用检查与更新操作', (t) async {
    final api = FakeApi()
      ..onGetQ = (_, _) => {
        'packages': [_pkg(source: 'npm:pi-foo', name: 'pi-foo')],
        'failures': [],
        'offline': true,
        'cwd': '/proj',
      };
    await t.pumpWidget(
      _wrap(
        PackageManagePage(
          settings: Settings(cwd: '/proj'),
          api: api,
        ),
      ),
    );
    await t.pumpAndSettle();

    expect(find.byKey(const ValueKey('pkg-offline-banner')), findsOneWidget);
    expect(find.byKey(const ValueKey('pkg-update-npm:pi-foo')), findsNothing);
    final btn = t.widget<IconButton>(
      find.byKey(const ValueKey('pkg-check-updates')),
    );
    expect(btn.onPressed, isNull);
    final allBtn = t.widget<FilledButton>(
      find.byKey(const ValueKey('pkg-update-all')),
    );
    expect(allBtn.onPressed, isNull);
  });

  testWidgets('409 / 500 更新报错解析 error 字段且不卡死;failures 可展开', (t) async {
    final api = FakeApi();
    api.onGetQ = (_, _) => {
      'packages': [_pkg(source: 'npm:pi-foo', name: 'pi-foo')],
      'failures': [
        {'source': 'git:bad/repo', 'scope': 'user', 'message': 'auth failed'},
      ],
      'offline': false,
      'cwd': '/proj',
    };
    api.onPost = (_, _) =>
        throw ApiException(409, '{"code":409,"error":"已有更新在跑"}');

    await t.pumpWidget(
      _wrap(
        PackageManagePage(
          settings: Settings(cwd: '/proj'),
          api: api,
        ),
      ),
    );
    await t.pumpAndSettle();

    // 展开失败提示
    expect(find.text('1 个包解析/安装失败'), findsOneWidget);
    await t.tap(find.text('1 个包解析/安装失败'));
    await t.pumpAndSettle();
    expect(find.text('git:bad/repo: auth failed'), findsOneWidget);

    // 触发更新 → 409
    await t.tap(find.byKey(const ValueKey('pkg-update-all')));
    await t.pumpAndSettle();
    expect(find.text('更新失败: 已有更新在跑'), findsOneWidget);
    // 复位后仍可再点
    final allBtn = t.widget<FilledButton>(
      find.byKey(const ValueKey('pkg-update-all')),
    );
    expect(allBtn.onPressed, isNotNull);
  });

  testWidgets('点击包行弹出详情底单并可触发更新', (t) async {
    final posted = <Map<String, dynamic>?>[];
    final api = FakeApi();
    api.onGetQ = (_, _) => {
      'packages': [
        _pkg(
          source: 'npm:pi-foo',
          name: 'pi-foo',
          installedPath: '/home/u/.pi/agent/npm/node_modules/pi-foo',
          filtered: true,
        ),
      ],
      'failures': [],
      'offline': false,
      'cwd': '/proj',
    };
    api.onPost = (_, body) {
      posted.add(body);
      return {
        'ok': true,
        'packages': [
          _pkg(source: 'npm:pi-foo', name: 'pi-foo', version: '1.0.1'),
        ],
        'failures': [],
        'offline': false,
        'cwd': '/proj',
      };
    };

    await t.pumpWidget(
      _wrap(
        PackageManagePage(
          settings: Settings(cwd: '/proj'),
          api: api,
        ),
      ),
    );
    await t.pumpAndSettle();

    await t.tap(find.text('pi-foo'));
    await t.pumpAndSettle();
    expect(
      find.text('/home/u/.pi/agent/npm/node_modules/pi-foo'),
      findsOneWidget,
    );
    expect(find.text('settings 中启用了部分过滤'), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('pkg-detail-update')));
    await t.pumpAndSettle();
    expect(posted, [
      {'source': 'npm:pi-foo'},
    ]);
    expect(find.text('v1.0.1'), findsOneWidget);
  });

  testWidgets('空列表与初始加载失败重试', (t) async {
    var fail = true;
    final api = FakeApi()
      ..onGetQ = (_, _) {
        if (fail) throw ApiException(500, '{"error":"boom"}');
        return {
          'packages': [],
          'failures': [],
          'offline': false,
          'cwd': '/proj',
        };
      };
    await t.pumpWidget(
      _wrap(
        PackageManagePage(
          settings: Settings(cwd: '/proj'),
          api: api,
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('加载失败'), findsOneWidget);
    expect(find.text('boom'), findsOneWidget);

    fail = false;
    await t.tap(find.text('重试'));
    await t.pumpAndSettle();
    expect(find.text('暂无已配置的 Pi 包'), findsOneWidget);
    expect(find.byKey(const ValueKey('pkg-install-empty')), findsOneWidget);
  });

  testWidgets('安装底单:格式校验、重复拦截、范围选择 → POST install → 进度卡 → 列表多出新包', (t) async {
    final progress = StreamController<Map<String, dynamic>>.broadcast();
    final posted = <Map<String, dynamic>?>[];
    final installDone = Completer<Map<String, dynamic>>();
    var installed = false;
    final api = FakeApi();
    api.onGetQ = (_, _) => {
      'packages': [
        if (installed)
          _pkg(
            source: 'npm:pi-bar',
            name: 'pi-bar',
            scope: 'project',
            version: '1.0.0',
            skills: 3,
          ),
      ],
      'failures': [],
      'offline': false,
      'cwd': '/proj',
    };
    api.onPost = (path, body) {
      if (!path.startsWith('/api/packages/install')) return {};
      posted.add(body);
      installed = true;
      return installDone.future;
    };
    Map<String, dynamic> catalog() => {
      'ok': true,
      'events': [],
      'packages': [
        _pkg(
          source: 'npm:pi-bar',
          name: 'pi-bar',
          scope: 'project',
          version: '1.0.0',
          skills: 3,
        ),
      ],
      'failures': [],
      'offline': false,
      'cwd': '/proj',
    };

    await t.pumpWidget(
      _wrap(
        PackageManagePage(
          settings: Settings(cwd: '/proj'),
          api: api,
          progressStream: progress.stream,
        ),
      ),
    );
    await t.pumpAndSettle();

    // 空态按钮打开底单
    await t.tap(find.byKey(const ValueKey('pkg-install-empty')));
    await t.pumpAndSettle();
    expect(find.text('安装 Pi 包'), findsOneWidget);
    expect(
      t
          .widget<FilledButton>(
            find.byKey(const ValueKey('pkg-install-submit')),
          )
          .onPressed,
      isNull,
    );

    // 打错前缀:格式提示,仍不可提交
    await t.enterText(
      find.byKey(const ValueKey('pkg-install-source')),
      'nmp:pi-bar',
    );
    await t.pumpAndSettle();
    expect(find.textContaining('格式不对'), findsOneWidget);
    expect(
      t
          .widget<FilledButton>(
            find.byKey(const ValueKey('pkg-install-submit')),
          )
          .onPressed,
      isNull,
    );

    // 正确写法:识别为 npm 包,可提交;选「本项目」范围
    await t.enterText(
      find.byKey(const ValueKey('pkg-install-source')),
      'npm:pi-bar',
    );
    await t.pumpAndSettle();
    expect(find.text('npm 包'), findsOneWidget);
    await t.tap(find.text('本项目'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('pkg-install-submit')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400)); // 等底单退场动画

    // 请求挂着时进度卡在;POST 带上 scope
    expect(find.text('安装 Pi 包'), findsNothing);
    expect(find.byKey(const ValueKey('pkg-progress-card')), findsOneWidget);
    expect(find.text('正在安装 npm:pi-bar…'), findsOneWidget);
    expect(posted, [
      {'source': 'npm:pi-bar', 'scope': 'project'},
    ]);

    installDone.complete(catalog());
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('pkg-progress-card')), findsNothing);
    expect(find.text('已安装: pi-bar'), findsOneWidget);
    expect(find.text('v1.0.0'), findsOneWidget);
    expect(find.textContaining('3 Skill'), findsOneWidget);

    // 已配置的包再装:底单里直接拦
    await t.tap(find.byKey(const ValueKey('pkg-install')));
    await t.pumpAndSettle();
    await t.enterText(
      find.byKey(const ValueKey('pkg-install-source')),
      'npm:pi-bar',
    );
    await t.pumpAndSettle();
    expect(find.textContaining('已经配置过 pi-bar'), findsNothing); // 全局范围没配过
    await t.tap(find.text('本项目'));
    await t.pumpAndSettle();
    expect(find.textContaining('已经配置过 pi-bar'), findsOneWidget);
    expect(
      t
          .widget<FilledButton>(
            find.byKey(const ValueKey('pkg-install-submit')),
          )
          .onPressed,
      isNull,
    );

    await progress.close();
  });

  testWidgets(
    '详情底单卸载:确认框 → DELETE /api/packages?source&scope → 列表移除 + 结果横幅;取消不发请求',
    (t) async {
      final deletes = <String>[];
      final api = FakeApi();
      api.onGetQ = (_, _) => {
        'packages': [
          _pkg(source: 'npm:pi-foo', name: 'pi-foo', skills: 2),
          _pkg(source: '/home/u/my-local', name: 'my-local', scope: 'project'),
        ],
        'failures': [],
        'offline': false,
        'cwd': '/proj',
      };
      api.onDelete = (path) {
        deletes.add(path);
        return {
          'ok': true,
          'removed': true,
          'events': [],
          'packages': [
            _pkg(
              source: '/home/u/my-local',
              name: 'my-local',
              scope: 'project',
            ),
          ],
          'failures': [],
          'offline': false,
          'cwd': '/proj',
        };
      };

      await t.pumpWidget(
        _wrap(
          PackageManagePage(
            settings: Settings(cwd: '/proj'),
            api: api,
          ),
        ),
      );
      await t.pumpAndSettle();

      // 取消
      await t.tap(find.text('pi-foo'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('pkg-detail-remove')));
      await t.pumpAndSettle();
      expect(find.text('卸载 pi-foo?'), findsOneWidget);
      expect(find.textContaining('2 个 Skill'), findsOneWidget);
      await t.tap(find.text('取消'));
      await t.pumpAndSettle();
      expect(deletes, isEmpty);

      // 确认
      await t.tap(find.text('pi-foo'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('pkg-detail-remove')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('pkg-remove-confirm')));
      await t.pumpAndSettle();
      expect(
        deletes.single,
        startsWith('/api/packages?cwd=%2Fproj&source=npm%3Api-foo&scope=user'),
      );
      expect(find.text('pi-foo'), findsNothing);
      expect(find.text('my-local'), findsOneWidget);
      expect(find.text('已卸载: pi-foo'), findsOneWidget);

      // 本地包文案不同
      await t.tap(find.text('my-local'));
      await t.pumpAndSettle();
      expect(find.text('从配置移除(不删目录)'), findsOneWidget);
    },
  );

  test(
    '全局 SSE package_progress 经 NoticeLedger 转发到 ChatController.packageProgress',
    () async {
      initTestEnv();
      final srv = await FakeServer.start();
      srv.holdEvents = true;
      addTearDown(srv.close);
      final c = ctrlFor(srv);
      addTearDown(c.dispose);

      final got = <Map<String, dynamic>>[];
      final sub = c.packageProgress.listen(got.add);
      addTearDown(sub.cancel);

      c.ledger.watch();
      expect(await until(() => srv.globalStreams.isNotEmpty), isTrue);
      srv.push({
        't': 'package_progress',
        'cwd': '/proj',
        'source': 'npm:pi-foo',
        'action': 'update',
        'type': 'start',
        'message': 'Updating npm:pi-foo...',
      });
      expect(await until(() => got.isNotEmpty), isTrue);
      expect(got.single['source'], 'npm:pi-foo');
      expect(got.single['message'], 'Updating npm:pi-foo...');
    },
  );
}
