import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/error_log.dart';
import 'package:pibuddy_app/tokens.dart';
import 'package:pibuddy_app/util.dart';
import 'package:pibuddy_app/widgets/workspace_tree_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_server.dart' show settleConfirm;

/// 进程内假 Api:widget 测试不走真 socket——testWidgets 的 FakeAsync 区里
/// 真 socket IO 不可靠,且 binding 会装全局 HttpClient mock(first_send_test
/// 为此改用普通 test();widget 测试没法绕开,改为覆写 Api)。
/// 数据:proj-a 当前 + 1 个运行中,proj-b 置顶,new-cwd 无会话,临时目录 1 条。
class _FakeApi extends Api {
  _FakeApi(super.serverUrl, super.token);

  List<String> pinList = ['/home/u/proj-b'];
  final pinCalls = <Map<String, dynamic>>[];
  List<String> hiddenList = <String>[];
  final hideCalls = <Map<String, dynamic>>[];
  final failHide = <String>{}; // 命中即抛:移除失败的用例用
  final openCalls = <Map<String, dynamic>>[];
  final deleteCalls = <String>[];
  final failDelete = <String>{}; // 命中即抛:删失败的用例用
  final failCwds = <String>{}; // 命中即抛:/api/sessions 拉取失败的用例用
  bool leakTempWs = false; // true: /api/workspaces 额外回显 tempCwd(旧服务端行为)

  // 挂起机制:用例先登记 Completer,请求到达按序摘一个,没登记走默认(立即回)
  final pendingWorkspaces = <Completer<Map<String, dynamic>>>[];
  final pendingSessions = <String, List<Completer<Map<String, dynamic>>>>{};
  final sessionGets = <String>[]; // /api/sessions 到达的 cwd 序列(验 force 是否真发出)

  static Map<String, dynamic> ws(
    String cwd,
    String parent,
    int n, {
    int running = 0,
    bool recent = false,
  }) => {
    'cwd': cwd,
    'name': cwd.split('/').last,
    'parent': parent,
    'sessionCount': n,
    'running': running,
    'modified': 1700000000000,
    if (recent) 'fromRecent': true,
  };

  List<Map<String, dynamic>> get _workspaces => [
    ws('/home/u/proj-a', '/home/u', 2, running: 1),
    ws('/home/u/proj-b', '/home/u', 3),
    ws('/home/u/deep/new-cwd', '/home/u/deep', 0, recent: true),
  ];

  static Map<String, dynamic> sess(
    String id,
    String name,
    String cwd, {
    bool running = false,
    String preview = '',
  }) => {
    'id': id,
    'name': name,
    'preview': preview,
    'path': '/s/$id.jsonl',
    'cwd': cwd,
    'modified': DateTime.now().toIso8601String(),
    'messageCount': 3,
    'running': running,
  };

  final Map<String, List<Map<String, dynamic>>> byCwd = {
    '/home/u/proj-a': [
      sess(
        'a1',
        '登录页调试',
        '/home/u/proj-a',
        running: true,
        preview: '先看 validator',
      ),
      sess('a2', '发版流程', '/home/u/proj-a', preview: 'release.sh 走查'),
    ],
    '/home/u/proj-b': [
      sess('b1', '路由重构', '/home/u/proj-b'),
      sess('b2', '登录页 UI', '/home/u/proj-b'),
    ],
    ChatController.tempCwd: [sess('t1', '临时实验', ChatController.tempCwd)],
  };

  @override
  Future<Map<String, dynamic>> get(
    String path, [
    Map<String, String>? q,
    Duration timeout = const Duration(seconds: 10),
  ]) async {
    if (path == '/api/workspaces') {
      if (pendingWorkspaces.isNotEmpty) {
        return pendingWorkspaces.removeAt(0).future;
      }
      final visible = [
        for (final w in _workspaces)
          if (!hiddenList.contains(w['cwd']))
            Map<String, dynamic>.of(w)..['pinned'] = pinList.contains(w['cwd']),
        if (leakTempWs) ws(ChatController.tempCwd, '/tmp', 1, recent: true),
      ];
      return {
        'home': '/home/u',
        'pins': pinList,
        'hidden': hiddenList,
        'workspaces': visible,
      };
    }
    if (path == '/api/sessions') {
      final cwd = q?['cwd'];
      sessionGets.add(cwd ?? '');
      if (failCwds.contains(cwd)) throw Exception('boom');
      final pend = pendingSessions[cwd];
      if (pend != null && pend.isNotEmpty) return pend.removeAt(0).future;
      return {
        'sessions': [...?byCwd[cwd]],
      };
    }
    return {};
  }

  @override
  Future<Map<String, dynamic>> post(
    String path, [
    Map<String, dynamic>? body,
    Duration timeout = const Duration(seconds: 10),
  ]) async {
    body ??= {};
    if (path == '/api/workspaces/pin') {
      pinCalls.add(body);
      final cwd = body['cwd'] as String;
      if (body['pinned'] == true) {
        pinList = [cwd, ...pinList.where((p) => p != cwd)];
      } else {
        pinList = pinList.where((p) => p != cwd).toList();
      }
      return {'ok': true, 'pins': pinList};
    }
    if (path == '/api/workspaces/hide') {
      hideCalls.add(body);
      final cwd = body['cwd'] as String;
      if (failHide.contains(cwd)) throw Exception('hide boom');
      hiddenList = body['hidden'] == false
          ? hiddenList.where((p) => p != cwd).toList()
          : [...hiddenList, cwd];
      return {'ok': true, 'hidden': hiddenList};
    }
    if (path == '/api/sessions') {
      openCalls.add(body);
      return {'id': 'opened-${body['path']}', 'running': false};
    }
    return {};
  }

  @override
  Future<Map<String, dynamic>> delete(
    String path, [
    Duration timeout = const Duration(seconds: 10),
  ]) async {
    deleteCalls.add(path);
    if (failDelete.contains(path)) throw Exception('stub boom');
    return {};
  }
}

/// 只拦截 useSession(真实现会去订阅 SSE);其余走真逻辑
class _Ctl extends ChatController {
  final uses = <Map<String, dynamic>>[];
  @override
  Future<void> useSession(
    String id,
    String name, {
    bool? temp,
    bool running = false,
    bool keepLocal = false,
    String? cwd,
    String? path,
  }) async {
    uses.add({'id': id, 'name': name, 'temp': temp, 'cwd': cwd, 'path': path});
    sessionId = id;
    sessionName = name;
    this.temp = temp ?? false;
    openCwd = cwd;
    notifyListeners();
  }
}

void main() {
  SharedPreferences.setMockInitialValues({});

  Future<(_Ctl, _FakeApi)> pump(
    WidgetTester tester, {
    String serverUrl = 'http://stub',
  }) async {
    // 高个手机视口:默认 800px 高会裁掉列表尾部(临时节点/已隐藏段),点按落空
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final c = _Ctl();
    addTearDown(c.dispose);
    // 用例中途失败时弹层不会关,LayerGuard 会锁住后续用例,统一在 teardown 释放
    addTearDown(() => LayerGuard.end('workspaceTree'));
    c.settings.serverUrl = serverUrl;
    c.settings.token = 't';
    c.settings.cwd = '/home/u/proj-a';
    final api = _FakeApi(c.settings.serverUrl, c.settings.token);
    c.api = api;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => Center(
              child: TextButton(
                onPressed: () => showWorkspaceTreeSheet(ctx, c),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    return (c, api);
  }

  Future<void> open(WidgetTester tester) async {
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400)); // 入场动画
  }

  Future<void> settle(WidgetTester tester) async {
    // 骨架 → 列表的 AnimatedSwitcher 切换 + 子列表加载
    await tester.pumpAndSettle();
  }

  Future<void> close(WidgetTester tester) async {
    // 收尾:直接 pop,避免 LayerGuard 残留影响后续用例
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('打开即渲染树:当前工作区展开并加载会话,其它折叠;置顶排前', (tester) async {
    final (c, _) = await pump(tester);
    await open(tester);
    await settle(tester);
    expect(find.text('工作区 / 历史'), findsOneWidget);
    // 3 个真实工作区 + 1 个临时节点;会话数 = 已加载子列表长度,未加载的用服务端计数
    expect(find.text('4 个工作区 · 6 个会话'), findsOneWidget);
    // 当前工作区默认展开:其会话直接可见;临时目录另有 1 条 → 子列表合计 5
    expect(find.text('proj-a'), findsOneWidget);
    expect(find.text('登录页调试'), findsOneWidget);
    expect(find.text('发版流程'), findsOneWidget);
    // 置顶的 proj-b 折叠在前,当前 proj-a 其次,无会话的 new-cwd 最后
    expect(find.text('路由重构'), findsNothing);
    final yb = tester.getTopLeft(find.text('proj-b')).dy;
    final ya = tester.getTopLeft(find.text('proj-a')).dy;
    final yn = tester.getTopLeft(find.text('new-cwd')).dy;
    expect(yb, lessThan(ya));
    expect(ya, lessThan(yn));
    expect(find.text('当前'), findsOneWidget); // 当前工作区胶囊
    expect(find.text('~/proj-a · 2 个会话'), findsOneWidget);
    // 父卡与首个子行之间留 4 的缝(与 _kChildGap 同步):父底 < 子顶,不能贴成一块
    final parentBottom = tester
        .getBottomLeft(
          find.ancestor(
            of: find.text('proj-a'),
            matching: find.byType(InkWell),
          ),
        )
        .dy;
    final childTop = tester
        .getTopLeft(
          find.ancestor(of: find.text('登录页调试'), matching: find.byType(InkWell)),
        )
        .dy;
    expect(childTop - parentBottom, 4);
    expect(find.text('添加工作区'), findsOneWidget);
    expect(c.serverHome, '/home/u'); // 路径条折 ~ 用
    expect(find.text('临时会话'), findsOneWidget); // 末尾伪节点(有临时会话才显示)
    await close(tester);
  });

  // 计数断言依赖本用例排在展开 proj-b 的用例之前:静态 _TreeCache 会缓存 proj-b 的子会话,展开后标题变「5 个会话」
  testWidgets('服务端回显临时目录行(recent 兜底残留)被客户端滤掉,不与伪节点重复', (tester) async {
    final (_, api) = await pump(tester);
    api.leakTempWs = true; // 模拟旧服务端把 tempCwd 回显成 fromRecent 工作区
    await open(tester);
    await settle(tester);
    expect(find.text('pibuddy-scratch'), findsNothing);
    expect(find.text('临时会话'), findsOneWidget); // 只剩伪节点承载
    // 计数不含被滤掉的行:仍是 4 个工作区 · 6 个会话(未过滤会是 5 个工作区 · 7 个会话)
    expect(find.text('4 个工作区 · 6 个会话'), findsOneWidget);
    await close(tester);
  });

  testWidgets('展开其它工作区 → 拉取其会话;点会话 → POST /api/sessions + useSession + 关层', (
    tester,
  ) async {
    final (c, api) = await pump(tester);
    await open(tester);
    await settle(tester);
    await tester.tap(find.text('proj-b'));
    await settle(tester);
    expect(find.text('路由重构'), findsOneWidget);
    expect(find.text('登录页 UI'), findsOneWidget);
    expect(api.openCalls, isEmpty);

    await tester.tap(find.text('登录页 UI'));
    await settle(tester);
    expect(api.openCalls, [
      {'cwd': '/home/u/proj-b', 'path': '/s/b2.jsonl'},
    ]);
    expect(c.uses.single['id'], 'opened-/s/b2.jsonl');
    expect(c.uses.single['name'], '登录页 UI');
    expect(c.uses.single['temp'], false);
    expect(c.uses.single['cwd'], '/home/u/proj-b');
    expect(find.text('工作区 / 历史'), findsNothing); // 弹层已关
  });

  testWidgets('临时会话节点在末尾:展开可见,点按以 temp 身份打开', (tester) async {
    final (c, api) = await pump(tester);
    await open(tester);
    await settle(tester);
    expect(find.text('临时实验'), findsNothing);
    expect(find.text('临时会话'), findsOneWidget); // 伪工作区行
    await tester.tap(find.text('临时会话'));
    await settle(tester);
    expect(find.text('临时实验'), findsOneWidget);
    await tester.tap(find.text('临时实验'));
    await settle(tester);
    expect(api.openCalls.single['cwd'], ChatController.tempCwd);
    expect(c.uses.single['temp'], true);
  });

  testWidgets('长按工作区 → 置顶:乐观换序 + POST /api/workspaces/pin', (tester) async {
    final (_, api) = await pump(tester);
    await open(tester);
    await settle(tester);
    expect(
      tester.getTopLeft(find.text('proj-b')).dy,
      lessThan(tester.getTopLeft(find.text('proj-a')).dy),
    );
    await tester.longPress(find.text('proj-a'));
    await tester.pumpAndSettle();
    // 当前工作区不提供「切换」「从列表移除」,只有置顶
    expect(find.text('切换到此工作区'), findsNothing);
    expect(find.text('从列表移除'), findsNothing);
    await tester.tap(find.text('置顶'));
    await tester.pumpAndSettle();
    expect(api.pinCalls.single, {'cwd': '/home/u/proj-a', 'pinned': true});
    expect(
      tester.getTopLeft(find.text('proj-a')).dy,
      lessThan(tester.getTopLeft(find.text('proj-b')).dy),
    );
    expect(find.text('工作区 / 历史'), findsOneWidget); // 弹层仍开着
    await close(tester);
  });

  testWidgets('工作区行没有「切换到此工作区」入口:长按非当前工作区有置顶 + 从列表移除', (tester) async {
    await pump(tester);
    await open(tester);
    await settle(tester);
    expect(find.byTooltip('切换到此工作区'), findsNothing);
    await tester.longPress(find.text('proj-b'));
    await tester.pumpAndSettle();
    expect(find.text('切换到此工作区'), findsNothing);
    expect(find.text('取消置顶'), findsOneWidget); // proj-b 已置顶
    expect(find.text('从列表移除'), findsOneWidget); // 非当前工作区可移除
    await tester.tapAt(const Offset(10, 10)); // 点遮罩关菜单
    await tester.pumpAndSettle();
    await close(tester);
  });

  testWidgets('长按非当前工作区 → 从列表移除:父行与子会话行消失、弹层仍开、toast 提示', (tester) async {
    final (_, api) = await pump(tester);
    await open(tester);
    await settle(tester);
    // _TreeCache 是静态的,展开态会跨用例残留:proj-b 可能已展开(直接可见子行)
    // 或折叠(点一下展开),统一保证子会话行可见再移除
    if (find.text('路由重构').evaluate().isEmpty) {
      await tester.tap(find.text('proj-b'));
      await settle(tester);
    }
    expect(find.text('路由重构'), findsOneWidget);
    await tester.longPress(find.text('proj-b'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('从列表移除'));
    await settle(tester);
    expect(api.hideCalls.single, {'cwd': '/home/u/proj-b', 'hidden': true});
    expect(find.text('proj-b'), findsNothing); // 乐观移除成功
    expect(find.text('路由重构'), findsNothing); // 子会话行一并移除
    expect(find.text('工作区 / 历史'), findsOneWidget); // 弹层仍开着
    expect(find.textContaining('已移除「proj-b」'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5)); // toast 退场
    await close(tester);
  });

  testWidgets('从列表移除失败:父行与子会话行回滚保留并写错误日志', (tester) async {
    final (_, api) = await pump(tester);
    ErrorLog.entries.clear();
    await open(tester);
    await settle(tester);
    // 同上:静态缓存的展开态跨用例残留,先保证子会话行可见
    if (find.text('路由重构').evaluate().isEmpty) {
      await tester.tap(find.text('proj-b'));
      await settle(tester);
    }
    expect(find.text('路由重构'), findsOneWidget);
    api.failHide.add('/home/u/proj-b');
    await tester.longPress(find.text('proj-b'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('从列表移除'));
    await settle(tester);
    expect(api.hideCalls.single, {'cwd': '/home/u/proj-b', 'hidden': true});
    expect(find.text('proj-b'), findsOneWidget); // 回滚:父行原样保留
    expect(find.text('路由重构'), findsOneWidget); // 子会话行也回来
    expect(find.text('取消置顶'), findsNothing); // 菜单已关
    await tester.runAsync(() async {}); // ErrorLog.add 异步落库
    expect(ErrorLog.entries.any((e) => e.contains('移除失败')), isTrue);
    await close(tester);
  });

  testWidgets('单删:确认后发 DELETE,行移除;失败则行保留并 toast', (tester) async {
    final (_, api) = await pump(tester);
    await open(tester);
    await settle(tester);
    await tester.longPress(find.text('发版流程'));
    await tester.pumpAndSettle();
    expect(find.text('删除会话'), findsOneWidget); // 长按直接出确认框
    api.failDelete.add('/api/sessions/a2?file=1&cwd=%2Fhome%2Fu%2Fproj-a');
    await tester.tap(find.text('删除')); // 确认
    await settleConfirm(tester);
    expect(api.deleteCalls, [
      '/api/sessions/a2?file=1&cwd=%2Fhome%2Fu%2Fproj-a',
    ]);
    expect(find.text('发版流程'), findsOneWidget); // 失败:行原样保留
    expect(find.textContaining('删除「发版流程」失败'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5)); // toast 退场
    api.failDelete.clear();

    await tester.longPress(find.text('发版流程'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await settleConfirm(tester);
    expect(api.deleteCalls, hasLength(2));
    expect(find.text('发版流程'), findsNothing); // 成功:行移除
    await close(tester);
  });

  testWidgets('双选中态:父工作区与当前会话之间留缝、子行四角圆角且「当前」标签右对齐', (tester) async {
    final (c, _) = await pump(tester);
    c.sessionId = 'a1';
    await open(tester);
    await settle(tester);

    final wsCard = find
        .ancestor(of: find.text('proj-a'), matching: find.byType(Material))
        .first;
    final sessCard = find
        .ancestor(of: find.text('登录页调试'), matching: find.byType(Material))
        .first;
    final wsRect = tester.getRect(wsCard);
    final sessRect = tester.getRect(sessCard);
    expect(sessRect.top - wsRect.bottom, 4);
    expect(
      tester.widget<Material>(sessCard).borderRadius,
      BorderRadius.circular(T.rCard),
    );

    final tags = find.text('当前');
    expect(tags, findsNWidgets(2));
    expect(
      tester.getRect(tags.first).right,
      closeTo(tester.getRect(tags.last).right, 0.01),
    );
    await close(tester);
  });

  testWidgets('临时会话拉取失败:伪节点仍可见,错误行点按重试后列表恢复', (tester) async {
    final (c, api) = await pump(tester, serverUrl: 'http://stub-fail');
    // 静态 _TreeCache 会带回前序用例已加载的临时列表,列表非空时错误行不出现;
    // 换 serverUrl 作废缓存,确保从零走到失败分支(本用例排末尾,不扰他人缓存;
    // Api 构造时快照连接参数,所以要在 pump 建好 api 之前传)
    api.failCwds.addAll([ChatController.tempCwd, '/tmp']);
    await open(tester);
    await settle(tester);
    // 失败也要露出伪节点:否则非 temp 会话时错误无处展示、无法重试
    expect(find.text('临时会话'), findsOneWidget);
    await tester.tap(find.text('临时会话'));
    await settle(tester);
    expect(find.text('会话加载失败,点此重试'), findsOneWidget);
    expect(find.text('临时实验'), findsNothing); // 失败保留旧列表,不吞成空
    api.failCwds.clear();
    await tester.tap(find.text('会话加载失败,点此重试'));
    await settle(tester);
    expect(find.text('临时实验'), findsOneWidget);
    expect(find.text('会话加载失败,点此重试'), findsNothing);
    await close(tester);
  });

  testWidgets('在途 force 刷新不被吞:第二次请求真发出,最新结果落状态', (tester) async {
    final (c, api) = await pump(tester, serverUrl: 'http://stub-force');
    // 先建缓存:展开 proj-b(快回)后关层
    await open(tester);
    await settle(tester);
    await tester.tap(find.text('proj-b'));
    await settle(tester);
    await close(tester);

    int bGets() => api.sessionGets.where((x) => x == '/home/u/proj-b').length;
    expect(bGets(), 1); // 首次展开已发过一次

    // 重开:initState 对已展开的 proj-b 发 force:true,让它挂在 p1 上
    final p1 = Completer<Map<String, dynamic>>();
    final p2 = Completer<Map<String, dynamic>>();
    api.pendingSessions['/home/u/proj-b'] = [p1, p2];
    await open(tester);
    await settle(tester);
    expect(bGets(), 2, reason: 'initState 的 force 应已发出且在途');

    await tester.pump();
    await tester.tap(find.byTooltip('刷新')); // 手动刷新:对在途的 proj-b 再发 force
    await tester.pump(); // _refreshing 转圈是无限动画,只能 pump 不能 pumpAndSettle
    expect(bGets(), 3, reason: '在途时再次 force 不能被吞');

    p2.complete({
      'sessions': [
        _FakeApi.sess('b1', '路由重构', '/home/u/proj-b'),
        _FakeApi.sess('b2', '登录页 UI', '/home/u/proj-b'),
        _FakeApi.sess('b3', '新会话B3', '/home/u/proj-b'),
      ],
    });
    await tester.pump();
    await settle(tester); // 刷新收尾(_refreshing 清掉)后可安心 settle
    expect(find.text('新会话B3'), findsOneWidget);

    p1.complete({
      'sessions': [
        _FakeApi.sess('b1', '路由重构', '/home/u/proj-b'),
        _FakeApi.sess('b2', '登录页 UI', '/home/u/proj-b'),
      ],
    });
    await settle(tester);
    expect(find.text('新会话B3'), findsOneWidget); // 旧结果晚到被丢弃
    await close(tester);
  });

  testWidgets('在途列表交错:静默刷新的新结果先落,先发的旧结果晚到被丢弃', (tester) async {
    final (c, api) = await pump(tester, serverUrl: 'http://stub-reload2');
    final w1 = Completer<Map<String, dynamic>>();
    final w2 = Completer<Map<String, dynamic>>();
    api.pendingWorkspaces.addAll([w1, w2]);
    await open(tester); // initState _reload → W1 在途,_loading 骨架
    await settle(tester);

    await tester.pump();
    await tester.tap(find.byTooltip('刷新')); // 手动刷新 → _reload(silent:true) → W2
    await tester.pump(); // _refreshing 转圈,只 pump
    Map<String, dynamic> ws(List<Map<String, dynamic>> list) => {
      'home': '/home/u',
      'pins': api.pinList,
      'hidden': <String>[],
      'workspaces': list,
    };
    w2.complete(
      ws([
        _FakeApi.ws('/home/u/proj-a', '/home/u', 2, running: 1),
        _FakeApi.ws('/home/u/proj-b', '/home/u', 3),
        _FakeApi.ws('/home/u/deep/new-cwd', '/home/u/deep', 0, recent: true),
        _FakeApi.ws('/home/u/extra-ws', '/home/u', 1),
      ]),
    );
    await tester.pump();
    await settle(tester);
    expect(find.text('extra-ws'), findsOneWidget);

    w1.complete(
      ws([
        _FakeApi.ws('/home/u/proj-a', '/home/u', 2, running: 1),
        _FakeApi.ws('/home/u/proj-b', '/home/u', 3),
        _FakeApi.ws('/home/u/deep/new-cwd', '/home/u/deep', 0, recent: true),
      ]),
    ); // 旧列表:没有 extra-ws
    await settle(tester);
    expect(find.text('extra-ws'), findsOneWidget); // 旧结果没盖回来
    await close(tester);
  });
}
