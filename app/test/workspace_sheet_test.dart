import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/widgets/workspace_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 进程内假 Api:widget 测试不走真 socket——testWidgets 的 FakeAsync 区里
/// 真 socket IO 不可靠,且 binding 会装全局 HttpClient mock(first_send_test
/// 为此改用普通 test();widget 测试没法绕开,改为覆写 Api)。
/// 数据同 plan 文档示例:proj-a 当前+运行中,proj-b 置顶,new-cwd 无会话。
class _FakeApi extends Api {
  _FakeApi(super.s);

  List<String> pinList = ['/home/u/proj-b'];
  List<String> hiddenList = [];
  final List<Map<String, dynamic>> pinCalls = [];
  final List<Map<String, dynamic>> hideCalls = [];
  final List<Map<String, dynamic>> clearCalls = [];
  final Set<String> purged = {}; // 已删光会话的工作区:派生列表不再出现
  int clearDeleted = 3;
  int clearSkipped = 1; // 服务端保留「运行中」会话的个数;用例按场景覆写

  List<Map<String, dynamic>> get workspaces => [
        for (final w in _workspaces)
          if (!purged.contains(w['cwd'])) w,
      ];

  List<Map<String, dynamic>> get _workspaces => [
        {
          'cwd': '/home/u/proj-a',
          'name': 'proj-a',
          'parent': '/home/u',
          'sessionCount': 2,
          'running': 1,
          'modified': 1700000000000,
        },
        {
          'cwd': '/home/u/proj-b',
          'name': 'proj-b',
          'parent': '/home/u',
          'sessionCount': 5,
          'running': 0,
          'modified': 1699000000000,
        },
        {
          'cwd': '/home/u/deep/new-cwd',
          'name': 'new-cwd',
          'parent': '/home/u/deep',
          'sessionCount': 0,
          'running': 0,
          'modified': 0,
          'fromRecent': true,
        },
      ];

  @override
  Future<Map<String, dynamic>> get(String path, [Map<String, String>? q]) async {
    if (path == '/api/workspaces') {
      // 模拟服务端:按 hidden 过滤,逐项标 pinned
      final visible = [
        for (final w in workspaces)
          if (!hiddenList.contains(w['cwd']))
            Map<String, dynamic>.of(w)
              ..['pinned'] = pinList.contains(w['cwd']),
      ];
      return {
        'home': '/home/u',
        'pins': pinList,
        'hidden': hiddenList,
        'workspaces': visible,
      };
    }
    // /api/sessions 等切换流程用:无会话 → 恢复不到上次 → 走新会话
    return {};
  }

  @override
  Future<Map<String, dynamic>> post(String path, [Map<String, dynamic>? body]) async {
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
    return {};
  }
}

void main() {
  SharedPreferences.setMockInitialValues({});

  Future<ChatController> pump(WidgetTester tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.settings.serverUrl = 'http://stub';
    c.settings.token = 't';
    c.settings.cwd = '/home/u/proj-a';
    c.api = _FakeApi(c.settings);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => Center(
              child: TextButton(
                onPressed: () => showWorkspaceSheet(ctx, c),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    return c;
  }

  Future<void> open(WidgetTester tester) async {
    await tester.tap(find.text('open'));
    await tester.pump(); // 刷假 Api 的微任务,push 弹层路由
    await tester.pump(const Duration(milliseconds: 400)); // 入场动画
  }

  Future<void> close(WidgetTester tester) async {
    // 收尾:直接 pop,避免 LayerGuard 残留影响后续用例
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('弹层:两段渲染、当前行「当前」胶囊、排序置顶→时间→recent', (tester) async {
    final c = await pump(tester);
    await open(tester);

    expect(find.text('工作区 (3)'), findsOneWidget);
    expect(find.text('置顶'), findsOneWidget);
    expect(find.text('最近'), findsOneWidget);
    expect(find.text('当前'), findsOneWidget); // proj-a 当前行胶囊
    expect(find.text('proj-a'), findsOneWidget);
    expect(find.text('proj-b'), findsOneWidget);
    expect(find.text('new-cwd'), findsOneWidget);
    expect(find.textContaining('还没有会话', findRichText: true), findsOneWidget);
    expect(find.textContaining('运行中', findRichText: true), findsOneWidget);
    // 行序:置顶 proj-b → proj-a(最近会话较新) → new-cwd(fromRecent 兜底)
    double top(String w) => tester.getRect(find.text(w)).top;
    expect(
      top('proj-b') < top('proj-a') && top('proj-a') < top('new-cwd'),
      isTrue,
      reason: '行序应为 置顶 → 最近会话时间 → recent 兜底',
    );
    expect(c.settings.cwd, '/home/u/proj-a'); // 打开弹层不改变状态

    // 点 new-cwd 行:关弹层 + 切换(该目录无上次会话 → 空态新会话)
    await tester.tap(find.text('new-cwd'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('工作区 (3)'), findsNothing);
    expect(c.settings.cwd, '/home/u/deep/new-cwd');
    expect(c.recentCwds, ['/home/u/deep/new-cwd']);
    expect(c.sessionId, isNull);
    expect(c.temp, isFalse);
  });

  testWidgets('点图钉:乐观换段 + POST /api/workspaces/pin', (tester) async {
    final c = await pump(tester);
    final fake = c.api! as _FakeApi;
    await open(tester);

    await tester.tap(find.byTooltip('置顶').last); // 末行 new-cwd 的图钉(非置顶行都有「置顶」tooltip)
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(fake.pinCalls, hasLength(1));
    expect(fake.pinCalls.single['cwd'], '/home/u/deep/new-cwd');
    expect(fake.pinCalls.single['pinned'], true);
    expect(find.text('工作区 (3)'), findsOneWidget); // 弹层仍开着
    expect(find.text('置顶'), findsOneWidget); // 置顶段落仍在(乐观换段)

    await close(tester);
    expect(find.text('工作区 (3)'), findsNothing);
  });

  testWidgets('左滑行:三选对话框,仅隐藏记录 → 行消失并进已隐藏段', (tester) async {
    final c = await pump(tester);
    final fake = c.api! as _FakeApi;
    await open(tester);

    await tester.drag(find.text('proj-a'), const Offset(-320, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('仅隐藏记录'), findsOneWidget);
    expect(find.text('删会话并隐藏'), findsOneWidget);

    await tester.tap(find.text('仅隐藏记录'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(fake.hideCalls, hasLength(1));
    expect(fake.hideCalls.single['cwds'], ['/home/u/proj-a']);
    expect(fake.hideCalls.single['hidden'], true);
    expect(find.text('proj-a'), findsNothing); // 从可见列表消失
    expect(find.text('已隐藏 (1)'), findsOneWidget); // 收进已隐藏段
    expect(find.text('工作区 (2)'), findsOneWidget);

    await close(tester);
  });

  testWidgets('左滑行:删会话并隐藏 → 删会话 POST + 隐藏 + SnackBar', (tester) async {
    final c = await pump(tester);
    final fake = c.api! as _FakeApi;
    await open(tester);

    await tester.drag(find.text('new-cwd'), const Offset(-320, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('删会话并隐藏'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(fake.clearCalls, hasLength(1));
    expect(fake.clearCalls.single['cwds'], ['/home/u/deep/new-cwd']);
    expect(fake.hideCalls.single['hidden'], true);
    expect(find.text('已删 3 个会话,保留运行中 1 个'), findsOneWidget); // SnackBar 反馈
    expect(find.text('new-cwd'), findsNothing);

    // 收掉 SnackBar:避免测试结束时残留 pending timer
    tester
        .state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger).first)
        .hideCurrentSnackBar();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await close(tester);
  });

  testWidgets('管理:多选 → 批量隐藏', (tester) async {
    final c = await pump(tester);
    final fake = c.api! as _FakeApi;
    await open(tester);

    await tester.tap(find.text('管理'));
    await tester.pump();
    expect(find.text('已选 0'), findsOneWidget);
    expect(find.text('选择目录'), findsNothing); // 管理态隐藏「选择目录」

    await tester.tap(find.text('proj-a'));
    await tester.tap(find.text('new-cwd'));
    await tester.pump();
    expect(find.text('已选 2'), findsOneWidget);
    expect(find.text('隐藏 (2)'), findsOneWidget);
    expect(find.text('删会话 (2)'), findsOneWidget);

    await tester.tap(find.text('隐藏 (2)'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(fake.hideCalls, hasLength(1));
    expect(fake.hideCalls.single['cwds'], ['/home/u/proj-a', '/home/u/deep/new-cwd']);
    expect(find.text('proj-a'), findsNothing);
    expect(find.text('new-cwd'), findsNothing);
    expect(find.text('工作区 (1)'), findsOneWidget); // 只剩置顶的 proj-b
    expect(find.text('已隐藏 (2)'), findsOneWidget);

    await close(tester);
  });

  testWidgets('已隐藏段:展开 + 恢复(hidden:false)', (tester) async {
    final c = await pump(tester);
    final fake = c.api! as _FakeApi;
    fake.hiddenList = ['/home/u/proj-b'];
    await open(tester);

    expect(find.text('已隐藏 (1)'), findsOneWidget);
    expect(find.text('proj-b'), findsNothing); // 隐藏的条目不在可见列表

    await tester.tap(find.text('已隐藏 (1)')); // 展开
    await tester.pump();
    expect(find.text('恢复'), findsOneWidget);
    expect(find.text('proj-b'), findsOneWidget); // 展开后可见

    await tester.tap(find.text('恢复'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(fake.hideCalls, hasLength(1));
    expect(fake.hideCalls.single['hidden'], false);
    expect(find.text('proj-b'), findsOneWidget); // 回到可见列表
    expect(find.text('已隐藏 (1)'), findsNothing); // 段落消失

    await close(tester);
  });

  testWidgets('已隐藏段:彻底删除 → 删会话 + 抹客户端记忆 + 移除隐藏记录,条目完全消失', (tester) async {
    final c = await pump(tester);
    final fake = c.api! as _FakeApi;
    fake.clearSkipped = 0; // 删干净:隐藏记录才该摘掉
    fake.hiddenList = ['/home/u/proj-b'];
    c.recentCwds = ['/home/u/proj-b']; // 模拟曾切过:不抹掉会被 recent 兜底复活
    c.lastSession['/home/u/proj-b'] = '/p/b.jsonl';
    await open(tester);

    await tester.tap(find.text('已隐藏 (1)')); // 展开
    await tester.pump();
    expect(find.text('恢复'), findsOneWidget);

    await tester.tap(find.byTooltip('彻底删除'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('确认删除'), findsOneWidget); // 二次确认对话框

    await tester.tap(find.text('确认删除'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(fake.clearCalls.single['cwds'], ['/home/u/proj-b']);
    expect(fake.hideCalls.single['hidden'], false); // 隐藏记录同时移除
    expect(c.recentCwds, isEmpty); // 客户端记忆同步抹掉
    expect(c.lastSession, isEmpty);
    expect(find.text('已隐藏 (1)'), findsNothing); // 段落整个消失
    expect(find.text('proj-b'), findsNothing); // 条目完全不在(会话已删光,不回列表)
    expect(find.textContaining('已删 3 个会话'), findsOneWidget); // SnackBar

    // 收掉 SnackBar:避免测试结束时残留 pending timer
    tester
        .state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger).first)
        .hideCurrentSnackBar();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await close(tester);
  });

  testWidgets('已隐藏段:彻底删除遇运行中保留 → 留在已隐藏,不回最近', (tester) async {
    final c = await pump(tester);
    final fake = c.api! as _FakeApi;
    fake.clearSkipped = 1; // 该目录还有会话在跑:文件保留
    fake.hiddenList = ['/home/u/proj-b'];
    c.recentCwds = ['/home/u/proj-b'];
    await open(tester);

    await tester.tap(find.text('已隐藏 (1)')); // 展开
    await tester.pump();
    await tester.tap(find.byTooltip('彻底删除'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('确认删除'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(fake.clearCalls, hasLength(1));
    expect(fake.hideCalls, isEmpty); // 不摘隐藏记录(摘了会带着残余会话跳回「最近」)
    expect(c.recentCwds, ['/home/u/proj-b']); // 记忆不动
    expect(find.text('已隐藏 (1)'), findsOneWidget); // 条目留在已隐藏段
    expect(find.textContaining('条目保留在已隐藏'), findsOneWidget); // 说明性 SnackBar

    tester
        .state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger).first)
        .hideCurrentSnackBar();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await close(tester);
  });
}
