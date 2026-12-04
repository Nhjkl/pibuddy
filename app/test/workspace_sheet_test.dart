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

  int pinCalls = 0;
  Map<String, dynamic>? lastPin;

  @override
  Future<Map<String, dynamic>> get(String path, [Map<String, String>? q]) async {
    if (path == '/api/workspaces') {
      return {
        'home': '/home/u',
        'pins': ['/home/u/proj-b'],
        'workspaces': [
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
        ],
      };
    }
    // /api/sessions 等切换流程用:无会话 → 恢复不到上次 → 走新会话
    return {};
  }

  @override
  Future<Map<String, dynamic>> post(String path, [Map<String, dynamic>? body]) async {
    if (path == '/api/workspaces/pin') {
      pinCalls++;
      lastPin = body;
      return {
        'ok': true,
        'pins': [(body?['cwd'] ?? '') as String, '/home/u/proj-b'],
      };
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

  testWidgets('弹层:两段渲染、当前行「当前」胶囊、排序置顶→时间→recent', (tester) async {
    final c = await pump(tester);
    await tester.tap(find.text('open'));
    await tester.pump(); // 刷假 Api 的微任务,push 弹层路由
    await tester.pump(const Duration(milliseconds: 400)); // 入场动画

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
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await tester.tap(find.byTooltip('置顶').last); // 末行 new-cwd 的图钉(非置顶行都有「置顶」tooltip)
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(fake.pinCalls, 1);
    expect(fake.lastPin?['cwd'], '/home/u/deep/new-cwd');
    expect(fake.lastPin?['pinned'], true);
    expect(find.text('工作区 (3)'), findsOneWidget); // 弹层仍开着
    expect(find.text('置顶'), findsOneWidget); // 置顶段落仍在(乐观换段)

    // 收尾:直接 pop,避免 LayerGuard 残留影响后续用例
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('工作区 (3)'), findsNothing);
  });
}
