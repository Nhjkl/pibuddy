import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/util.dart';
import 'package:pibuddy_app/widgets/workspace_tree_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 进程内假 Api:widget 测试不走真 socket——testWidgets 的 FakeAsync 区里
/// 真 socket IO 不可靠,且 binding 会装全局 HttpClient mock(first_send_test
/// 为此改用普通 test();widget 测试没法绕开,改为覆写 Api)。
/// 数据:proj-a 当前 + 1 个运行中,proj-b 置顶,new-cwd 无会话,临时目录 1 条。
class _FakeApi extends Api {
  _FakeApi(super.s);

  List<String> pinList = ['/home/u/proj-b'];
  List<String> hiddenList = [];
  final pinCalls = <Map<String, dynamic>>[];
  final hideCalls = <Map<String, dynamic>>[];
  final clearCalls = <Map<String, dynamic>>[];
  final renameCalls = <Map<String, dynamic>>[];
  final openCalls = <Map<String, dynamic>>[];
  final deleteCalls = <String>[];
  final failDelete = <String>{}; // 命中即抛:删失败复原的用例用
  final Set<String> purged = {};
  int clearDeleted = 3;
  int clearSkipped = 0;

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
      // 模拟服务端:按 hidden 过滤,逐项标 pinned
      final visible = [
        for (final w in _workspaces)
          if (!hiddenList.contains(w['cwd']) && !purged.contains(w['cwd']))
            Map<String, dynamic>.of(w)..['pinned'] = pinList.contains(w['cwd']),
      ];
      return {
        'home': '/home/u',
        'pins': pinList,
        'hidden': hiddenList,
        'workspaces': visible,
      };
    }
    if (path == '/api/sessions') {
      return {
        'sessions': [...?byCwd[q?['cwd']]],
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
      return {'ok': true, 'pins': pinList, 'hidden': hiddenList};
    }
    if (path == '/api/workspaces/hide') {
      hideCalls.add(body);
      final list = (body['cwds'] as List).cast<String>();
      if (body['hidden'] == false) {
        hiddenList = hiddenList.where((c) => !list.contains(c)).toList();
      } else {
        hiddenList = [
          ...hiddenList,
          ...list.where((c) => !hiddenList.contains(c)),
        ];
        pinList = pinList.where((p) => !list.contains(p)).toList();
      }
      return {'ok': true, 'pins': pinList, 'hidden': hiddenList};
    }
    if (path == '/api/workspaces/clear-sessions') {
      clearCalls.add(body);
      purged.addAll((body['cwds'] as List).cast<String>());
      return {'ok': true, 'deleted': clearDeleted, 'skipped': clearSkipped};
    }
    if (path == '/api/sessions') {
      openCalls.add(body);
      return {'id': 'opened-${body['path']}', 'running': false};
    }
    if (path.contains('/rename')) {
      renameCalls.add({'path': path, 'body': body});
      return {};
    }
    return {};
  }

  @override
  Future<Map<String, dynamic>> delete(String path, [Duration timeout = const Duration(seconds: 10)]) async {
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
    int? settledAt,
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

  Future<(_Ctl, _FakeApi)> pump(WidgetTester tester) async {
    // 高个手机视口:默认 800px 高会裁掉列表尾部(临时节点/已隐藏段),点按落空
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final c = _Ctl();
    addTearDown(c.dispose);
    // 用例中途失败时弹层不会关,LayerGuard 会锁住后续用例,统一在 teardown 释放
    addTearDown(() => LayerGuard.end('workspaceTree'));
    c.settings.serverUrl = 'http://stub';
    c.settings.token = 't';
    c.settings.cwd = '/home/u/proj-a';
    final api = _FakeApi(c.settings);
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
    expect(find.text('添加工作区'), findsOneWidget);
    expect(c.serverHome, '/home/u'); // 路径条折 ~ 用
    expect(find.text('临时会话'), findsOneWidget); // 末尾伪节点(有临时会话才显示)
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

  testWidgets('搜索跨工作区:自动加载全部子列表,只显示匹配;无结果有提示', (tester) async {
    await pump(tester);
    await open(tester);
    await settle(tester);
    await tester.enterText(find.byType(TextField), '登录');
    await settle(tester);
    expect(find.text('搜索结果'), findsOneWidget);
    expect(find.text('登录页调试'), findsOneWidget); // proj-a
    expect(find.text('登录页 UI'), findsOneWidget); // proj-b(原本折叠,搜索时自动拉取)
    expect(find.text('发版流程'), findsNothing);
    expect(find.text('路由重构'), findsNothing);
    // 归属小标题
    expect(find.text('proj-b'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '不存在xyz');
    await settle(tester);
    expect(find.textContaining('没有匹配'), findsOneWidget);

    // 清空回到树
    await tester.enterText(find.byType(TextField), '');
    await settle(tester);
    expect(find.text('工作区 / 历史'), findsOneWidget);
    expect(find.text('proj-a'), findsOneWidget);
    await close(tester);
  });

  testWidgets('长按会话 → 重命名 → POST /rename 并即时更新列表', (tester) async {
    final (c, api) = await pump(tester);
    await open(tester);
    await settle(tester);
    await tester.longPress(find.text('登录页调试'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重命名'));
    await tester.pumpAndSettle();
    // 对话框里有两个 TextField 断言风险:搜索框在底层 sheet 仍在树上,用 hint 定位
    await tester.enterText(find.widgetWithText(TextField, '会话名称'), '新名字会话');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(api.renameCalls, hasLength(1));
    expect(
      api.renameCalls.single['path'],
      contains('/api/sessions/a1/rename?path='),
    );
    expect(api.renameCalls.single['body']['name'], '新名字会话');
    expect(find.text('新名字会话'), findsOneWidget);
    expect(find.text('登录页调试'), findsNothing);
    expect(c.sessionName, '新会话'); // 非当前会话,不改标题
    await close(tester);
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
    // 当前工作区不提供「切换」「移除」,只有置顶
    expect(find.text('切换到此工作区'), findsNothing);
    expect(find.text('移除…'), findsNothing);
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

  testWidgets('左滑工作区:移除对话框,仅隐藏记录 → 行消失并进已隐藏段;恢复后回来', (tester) async {
    final (_, api) = await pump(tester);
    await open(tester);
    await settle(tester);
    expect(find.textContaining('已隐藏'), findsNothing);
    await tester.drag(
      find.byKey(const ValueKey('ws-/home/u/deep/new-cwd')),
      const Offset(-400, 0),
    );
    await tester.pumpAndSettle();
    expect(find.text('移除「new-cwd」'), findsOneWidget);
    await tester.tap(find.text('仅隐藏记录'));
    await tester.pumpAndSettle();
    expect(api.hideCalls.single['cwds'], ['/home/u/deep/new-cwd']);
    expect(api.hideCalls.single['hidden'], true);
    expect(find.text('new-cwd'), findsNothing);
    expect(find.text('已隐藏 (1)'), findsOneWidget);

    await tester.tap(find.text('已隐藏 (1)'));
    await tester.pumpAndSettle();
    expect(find.text('new-cwd'), findsOneWidget);
    await tester.tap(find.text('恢复'));
    await tester.pumpAndSettle();
    expect(api.hideCalls.last['hidden'], false);
    expect(find.textContaining('已隐藏'), findsNothing);
    expect(find.text('new-cwd'), findsOneWidget); // 回到树里
    await close(tester);
  });

  testWidgets('工作区行没有「切换到此工作区」入口:长按非当前工作区只有置顶/移除', (tester) async {
    await pump(tester);
    await open(tester);
    await settle(tester);
    expect(find.byTooltip('切换到此工作区'), findsNothing);
    await tester.longPress(find.text('proj-b'));
    await tester.pumpAndSettle();
    expect(find.text('切换到此工作区'), findsNothing);
    expect(find.text('取消置顶'), findsOneWidget); // proj-b 已置顶
    expect(find.text('移除…'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10)); // 点遮罩关菜单
    await tester.pumpAndSettle();
    await close(tester);
  });

  testWidgets('多选删除:菜单进多选 → 勾选/全选 → 删除 → 逐个 DELETE → 行消失并退出多选', (tester) async {
    final (_, api) = await pump(tester);
    await open(tester);
    await settle(tester);

    await tester.longPress(find.text('发版流程'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('多选'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 个会话'), findsOneWidget);
    expect(find.text('删除 (1)'), findsOneWidget);
    expect(find.text('添加工作区'), findsNothing);

    // 运行中的不可选
    await tester.tap(find.text('登录页调试'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 个会话'), findsOneWidget);
    expect(find.text('运行中'), findsOneWidget);

    // 多选态下点工作区卡仍是展开/收起(缓存跨用例留存,proj-b 可能已展开)
    final wasOpen = find.text('路由重构').evaluate().isNotEmpty;
    await tester.tap(find.text('proj-b'));
    await tester.pumpAndSettle();
    expect(find.text('路由重构').evaluate().isNotEmpty, !wasOpen);
    if (wasOpen) {
      await tester.tap(find.text('proj-b'));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('路由重构'));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 个会话'), findsOneWidget);

    // 全选 = 已加载的全部非运行中会话(a2 + b1 + b2 + 临时 t1)
    await tester.tap(find.text('全选'));
    await tester.pumpAndSettle();
    expect(find.text('已选 4 个会话'), findsOneWidget);
    expect(find.text('取消全选'), findsOneWidget);
    await tester.tap(find.text('取消全选'));
    await tester.pumpAndSettle();
    expect(find.text('已选 0 个会话'), findsOneWidget);
    expect(find.text('删除 (0)'), findsNothing);

    // 重新勾两条后删除
    await tester.tap(find.text('发版流程'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('路由重构'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除 (2)'));
    await tester.pumpAndSettle();
    expect(find.text('删除 2 个会话?'), findsOneWidget);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(
      api.deleteCalls,
      unorderedEquals([
        '/api/sessions/a2?file=1&cwd=%2Fhome%2Fu%2Fproj-a',
        '/api/sessions/b1?file=1&cwd=%2Fhome%2Fu%2Fproj-b',
      ]),
    );
    expect(find.text('发版流程'), findsNothing);
    expect(find.text('路由重构'), findsNothing);
    expect(find.text('登录页 UI'), findsOneWidget); // 未选的不动
    expect(find.text('登录页调试'), findsOneWidget);
    expect(find.text('添加工作区'), findsOneWidget); // 已退出多选
    await close(tester);
  });

  testWidgets('单删:确认后接口并行发出,行消散播完(高度塌缩)才真正移除', (tester) async {
    final (_, api) = await pump(tester);
    await open(tester);
    await settle(tester);
    await tester.longPress(find.text('发版流程'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除')); // 动作菜单
    await tester.pumpAndSettle();
    expect(find.text('删除会话'), findsOneWidget); // 确认框
    await tester.tap(find.text('删除')); // 确认
    await tester.pump(); // 关确认框
    await tester.pump(const Duration(milliseconds: 200)); // 消散中段
    expect(
      api.deleteCalls,
      ['/api/sessions/a2?file=1&cwd=%2Fhome%2Fu%2Fproj-a'], // 接口不等待动画
    );
    expect(find.text('发版流程'), findsOneWidget); // 数据还在,行正在消散
    await tester.pumpAndSettle(); // 动画收尾 → 移除数据
    expect(find.text('发版流程'), findsNothing);
    await close(tester);
  });

  testWidgets('单删失败:行从消散中反向复原,不发移除', (tester) async {
    final (_, api) = await pump(tester);
    api.failDelete.add('/api/sessions/a2?file=1&cwd=%2Fhome%2Fu%2Fproj-a');
    await open(tester);
    await settle(tester);
    await tester.longPress(find.text('发版流程'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle(); // 反向复原 + 失败 toast
    expect(api.deleteCalls, hasLength(1));
    expect(find.text('发版流程'), findsOneWidget); // 行原样回来
    expect(find.textContaining('删除「发版流程」失败'), findsOneWidget);
    await close(tester);
  });
}
