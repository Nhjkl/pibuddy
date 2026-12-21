// switchServer 命令链 + 顶栏服务器快捷切换按钮:
// - 命令级:registry 换启用项并落盘、目标档案镜像进运行时值(与 load() 同口径)、
//   Api 重建、会话重置;未知 id / 当前启用项 no-op。
// - 顶栏:≥2 台出现按钮、点选即切并轻提示;单台不出现。
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/server_registry.dart';
import 'package:pibuddy_app/settings.dart';
import 'package:pibuddy_app/store.dart';
import 'package:pibuddy_app/tokens.dart';
import 'package:pibuddy_app/widgets/chat_screen.dart';

import 'support/fake_server.dart';
import 'support/prefs.dart';

void main() {
  tearDown(resetTestEnv);
  initTestEnv();

  ServerProfile prof(
    String id,
    FakeServer s, {
    String name = '',
    String cwd = '/w',
    List<String> recent = const [],
    Map<String, String> last = const {},
  }) => ServerProfile(
    id: id,
    name: name,
    serverUrl: s.baseUrl,
    token: 't-$id',
    cwd: cwd,
    recentCwds: recent,
    lastSession: last,
  );

  /// 预置服务器到 MemStore:ServerRegistry.load 从这里读
  Future<void> seed(List<ServerProfile> list, String activeId) async {
    final mem = Store.instance as MemStore;
    await mem.setString(
      K.servers,
      jsonEncode(list.map((s) => s.toJson()).toList()),
    );
    await mem.setString(K.activeServerId, activeId);
  }

  /// 真服务端在途请求靠 runAsync 窗口推进,泵若干轮收敛后 settle(与
  /// settings_screen_test 同款)
  Future<void> settleAsync(WidgetTester tester) async {
    for (var i = 0; i < 15; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  /// 弹层探测收敛:轮询泵到两个状态点都从「检测中」转圈变为结果圆点。
  /// 不能用 pumpAndSettle 收尾——探测中的 CircularProgressIndicator 永远
  /// 在调度帧,会一直泵到超时。每轮 pump 带真实时长推进假时钟:不可达项
  /// 的失败重试(300ms 假时钟 delayed)与 3s 探测兑底超时都在假时钟区,
  /// 零时长 pump 永远推不动它们
  Future<void> settleProbe(WidgetTester tester) async {
    bool resolved(String id) => find
        .descendant(
          of: find.byKey(ValueKey('srv-status-$id')),
          matching: find.byType(Container),
        )
        .evaluate()
        .isNotEmpty;
    for (var i = 0; i < 100 && !(resolved('a') && resolved('b')); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump();
  }

  /// 状态点圆点的颜色(keyed 框内唯一的 Container;只有探测结束后才有)
  Color dotColor(WidgetTester tester, String id) =>
      (tester
                  .widget<Container>(
                    find.descendant(
                      of: find.byKey(ValueKey('srv-status-$id')),
                      matching: find.byType(Container),
                    ),
                  )
                  .decoration
              as BoxDecoration)
          .color!;

  test('switchServer:换启用项并落盘、镜像目标档案、重建 Api、重置会话', () async {
    final a = await startFakeServer();
    final b = await startFakeServer();
    await seed([
      prof(
        'a',
        a,
        name: '甲',
        cwd: '/a',
        recent: ['/a', ChatController.tempCwd, '/a2'],
        last: {'/a': '/p/a1.jsonl'},
      ),
      prof(
        'b',
        b,
        name: '乙',
        cwd: '/b',
        recent: ['/b2', ChatController.tempCwd, '/b'],
        last: {'/b': '/p/b1.jsonl'},
      ),
    ], 'a');

    final c = ctrlFor(a);
    addTearDown(c.dispose);
    await c.load();
    expect(ServerRegistry.instance.activeId, 'a');
    expect(c.settings.serverUrl, a.baseUrl);
    // 旧服务器先进一个会话:验证切换会重置会话态
    await c.useSession('sA', 'A', cwd: '/a');
    expect(c.sessionId, 'sA');

    await c.switchServer('b');

    final reg = ServerRegistry.instance;
    expect(reg.activeId, 'b');
    expect((Store.instance as MemStore)[K.activeServerId], 'b'); // 落盘
    expect(c.settings.serverUrl, b.baseUrl);
    expect(c.settings.token, 't-b');
    expect(c.settings.cwd, '/b');
    // 镜像与 load() 同口径:按目标档案取值,清洗临时目录残留,不带旧服务器痕迹
    expect(c.recentCwds, ['/b2', '/b']);
    expect(c.lastSession, {'/b': '/p/b1.jsonl'});
    expect(c.sessionId, isNull); // switched 分支 newSession:旧会话失效
    expect(c.api!.serverUrl, b.baseUrl);
    expect(c.api!.token, 't-b');
  });

  test('switchServer:未知 id 与当前启用项都 no-op', () async {
    final a = await startFakeServer();
    await seed([prof('a', a, name: '甲', cwd: '/a')], 'a');
    final c = ctrlFor(a);
    addTearDown(c.dispose);
    await c.load();
    expect(ServerRegistry.instance.activeId, 'a');

    final apiBefore = c.api;
    await c.switchServer('zzz');
    await c.switchServer('a');
    expect(ServerRegistry.instance.activeId, 'a');
    expect(identical(c.api, apiBefore), isTrue); // 未重建 Api
    expect(c.recentCwds, isEmpty); // 镜像未被动
  });

  testWidgets('顶栏服务器按钮:≥2 台出现,点选即切并轻提示', (tester) async {
    final a = await startFakeServer(tester);
    final b = await startFakeServer(tester);
    await seed([
      prof('a', a, name: '甲', cwd: '/a'),
      prof('b', b, name: '乙', cwd: '/b'),
    ], 'a');
    await tester.pumpWidget(const MaterialApp(home: ChatScreen()));
    await settleAsync(tester);

    expect(find.byTooltip('切换服务器'), findsOneWidget);
    final c =
        (tester.state(find.byType(ChatScreen)) as dynamic).c as ChatController;

    await tester.tap(find.byTooltip('切换服务器'));
    await tester.pumpAndSettle(); // 菜单入场
    expect(find.text('乙'), findsOneWidget);
    await tester.tap(find.text('乙'));
    await settleAsync(tester); // switchServer 全链(真 socket)

    expect(ServerRegistry.instance.activeId, 'b');
    expect(c.settings.serverUrl, b.baseUrl);
    expect(find.text('已切换到「乙」'), findsOneWidget);
  });

  testWidgets('顶栏服务器按钮:单台不出现', (tester) async {
    final a = await startFakeServer(tester);
    await seed([prof('a', a, name: '甲', cwd: '/a')], 'a');
    await tester.pumpWidget(const MaterialApp(home: ChatScreen()));
    await settleAsync(tester);
    expect(find.byTooltip('切换服务器'), findsNothing);
  });

  /// 弹层状态点转圈→圆点都局限在 keyed 框内找,避免混入页面其他加载圈
  bool probing(WidgetTester tester, String id) => find
      .descendant(
        of: find.byKey(ValueKey('srv-status-$id')),
        matching: find.byType(CircularProgressIndicator),
      )
      .evaluate()
      .isNotEmpty;

  testWidgets('弹层状态点:打开即探测,两台可达都亮绿', (tester) async {
    final a = await startFakeServer(tester);
    final b = await startFakeServer(tester);
    await seed([
      prof('a', a, name: '甲', cwd: '/a'),
      prof('b', b, name: '乙', cwd: '/b'),
    ], 'a');
    await tester.pumpWidget(const MaterialApp(home: ChatScreen()));
    await settleAsync(tester);

    await tester.tap(find.byTooltip('切换服务器'));
    await tester.pump(); // 菜单入场,itemBuilder 建 tile 即发探测
    // 假时钟区里真 socket 不推进:首帧必在探测中
    expect(probing(tester, 'a'), isTrue);
    expect(probing(tester, 'b'), isTrue);

    await settleProbe(tester);
    final p = tester.element(find.byType(ChatScreen)).palette;
    expect(dotColor(tester, 'a'), p.success);
    expect(dotColor(tester, 'b'), p.success);
  });

  testWidgets('弹层状态点:不可达亮红,可达仍绿', (tester) async {
    final a = await startFakeServer(tester);
    await seed([
      prof('a', a, name: '甲', cwd: '/a'),
      ServerProfile(
        id: 'b',
        name: '乙',
        serverUrl: 'http://127.0.0.1:1', // 连接拒绝,失败很快
        token: 't-b',
        cwd: '/b',
      ),
    ], 'a');
    await tester.pumpWidget(const MaterialApp(home: ChatScreen()));
    await settleAsync(tester);

    await tester.tap(find.byTooltip('切换服务器'));
    await settleProbe(tester);
    final p = tester.element(find.byType(ChatScreen)).palette;
    expect(dotColor(tester, 'a'), p.success);
    expect(dotColor(tester, 'b'), p.danger);
  });
}
