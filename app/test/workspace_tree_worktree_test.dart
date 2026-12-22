import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/util.dart';
import 'package:pibuddy_app/widgets/workspace_tree_sheet.dart';
import 'package:pibuddy_app/workspace_tree_store.dart';

import 'support/fake_server.dart';

/// 工作区树的 worktree 分组:展开拉取、新建(可空名=自动)、移除(clean 直删 /
/// dirty 先确认带 force)。真 HTTP 打进程内 FakeServer,套 settleAsync 窗口
/// 推进 IO(与 quick_server_switch_test 同款);每用例新端口 → apiIdent 变化
/// → 静态 _TreeCache 自然作废,用例间不串态。
void main() {
  initTestEnv();
  tearDown(resetTestEnv);

  const repoTop = '/home/u/proj-a';
  const wtPath = '/home/u/proj-a-wt/fix-login';

  Map<String, dynamic> ws(String cwd, {String? repo, int modified = 1}) => {
    'cwd': cwd,
    'name': cwd.split('/').last,
    'parent': '/home/u',
    'sessionCount': 1,
    'running': 0,
    'modified': modified,
    'repo': ?repo,
  };

  /// GET /api/workspaces:plain 无 repo(当前目录),proj-a 带 repo
  /// (可加 extraWs 造隐藏验证用的行);GET /api/worktrees:恰 1 条假 worktree
  /// (payload 带新字段 sessionCount/running)
  void setupRoutes(
    FakeServer s, {
    bool dirty = false,
    List<Map<String, dynamic>> extraWs = const [],
  }) {
    s.routes['GET /api/workspaces'] = (req, body) async =>
        FakeServer.json(req, {
          'home': '/home/u',
          'pins': <String>[],
          'workspaces': [
            ws('/home/u/plain', modified: 2),
            ws(repoTop, repo: repoTop),
            ...extraWs,
          ],
        });
    s.routes['GET /api/worktrees'] = (req, body) async => FakeServer.json(req, {
      'worktrees': [
        {
          'name': 'fix-login',
          'path': wtPath,
          'branch': 'pibuddy/fix-login',
          'dirty': dirty,
          'sessionCount': 1,
          'running': 0,
        },
      ],
    });
  }

  /// 真服务端在途请求靠 runAsync 窗口推进,泵若干轮收敛后 settle
  Future<void> settleAsync(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Future<void> pump(WidgetTester tester, FakeServer s) async {
    // 高个视口:避免列表尾部(worktree 区块)被裁掉后点按落空
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final c = ctrlFor(s);
    c.settings.cwd = '/home/u/plain';
    addTearDown(c.dispose);
    // 用例结束时弹层还开着 → showModalBottomSheet 的 Future 永不完成 →
    // LayerGuard 卡住后续用例打不开弹层(同 workspace_tree_sheet_test.dart:211)
    addTearDown(() => LayerGuard.end('workspaceTree'));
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
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400)); // 入场动画
    await settleAsync(tester);
  }

  Future<void> expandRepo(WidgetTester tester) async {
    await tester.tap(find.text('proj-a'));
    await settleAsync(tester);
  }

  testWidgets('展开 repo 工作区:会话行后出现 worktree 折叠组(名字+计数),按 repo 拉取', (
    tester,
  ) async {
    final s = await startFakeServer(tester);
    setupRoutes(s);
    await pump(tester, s);
    expect(find.text('fix-login'), findsNothing); // 未展开不显示

    await expandRepo(tester);
    expect(find.text('worktree'), findsOneWidget); // 小节头
    expect(find.text('fix-login'), findsOneWidget); // 折叠组头(分支副标题已裁掉)
    expect(find.text('1 会话'), findsOneWidget); // list 带来的计数
    expect(find.byIcon(Icons.call_split_rounded), findsOneWidget);
    expect(s.hitsOf('GET', '/api/worktrees'), 1);
    expect(
      s.hits
          .firstWhere((h) => h.startsWith('GET /api/worktrees'))
          .contains(Uri.encodeComponent(repoTop)),
      isTrue,
      reason: 'query 必须带上 repo=toplevel',
    );
  });

  testWidgets('repo 行菜单含「新建 worktree」;无 repo 的工作区没有', (tester) async {
    final s = await startFakeServer(tester);
    setupRoutes(s);
    await pump(tester, s);
    // 当前工作区 plain(repo 为 null):菜单只有置顶
    await tester.longPress(find.text('plain'));
    await tester.pumpAndSettle();
    expect(find.text('新建 worktree'), findsNothing);
    expect(find.text('置顶'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10)); // 点遮罩关菜单
    await tester.pumpAndSettle();

    await tester.longPress(find.text('proj-a'));
    await tester.pumpAndSettle();
    expect(find.text('新建 worktree'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
  });

  testWidgets('新建 worktree:空名=服务端自动名,命名提交带 name,成功后重拉列表', (tester) async {
    final s = await startFakeServer(tester);
    setupRoutes(s);
    await pump(tester, s);
    await expandRepo(tester);
    expect(s.hitsOf('GET', '/api/worktrees'), 1); // 展开拉过一次

    await tester.longPress(find.text('proj-a'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新建 worktree'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('创建')); // 空名直接提交 = 自动名
    await settleAsync(tester);
    expect(s.hitsOf('POST', '/api/worktrees'), 1);
    expect(s.bodiesFor('/api/worktrees').single, {'repo': repoTop});
    expect(s.hitsOf('GET', '/api/worktrees'), 2, reason: '创建成功后重拉列表');
    expect(find.text('fix-login'), findsOneWidget);

    // 再建一个:输入名字提交
    await tester.longPress(find.text('proj-a'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新建 worktree'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'my-wt');
    await tester.tap(find.text('创建'));
    await settleAsync(tester);
    expect(s.hitsOf('POST', '/api/worktrees'), 2);
    expect(s.bodiesFor('/api/worktrees').last, {
      'repo': repoTop,
      'name': 'my-wt',
    });
  });

  testWidgets('长按 worktree 行出菜单点「移除 worktree」:clean 不确认直接 POST remove 并乐观摘行', (
    tester,
  ) async {
    final s = await startFakeServer(tester);
    setupRoutes(s);
    await pump(tester, s);
    await expandRepo(tester);
    expect(find.text('fix-login'), findsOneWidget);

    await tester.longPress(find.text('fix-login'));
    await tester.pumpAndSettle();
    expect(find.text('移除 worktree'), findsOneWidget); // 菜单先出
    expect(s.hitsOf('POST', '/api/worktrees/remove'), 0, reason: '菜单未裁决不发请求');

    await tester.tap(find.text('移除 worktree'));
    await settleAsync(tester);
    expect(s.hitsOf('POST', '/api/worktrees/remove'), 1);
    expect(s.bodiesFor('/api/worktrees/remove').single, {
      'repo': repoTop,
      'name': 'fix-login',
    });
    expect(find.text('fix-login'), findsNothing); // 行已摘
  });

  testWidgets(
    '移除成功后乐观摘工作区行:items 里 cwd==wt.path 的行消失,expandedWt/sessions 一并清',
    (tester) async {
      final s = await startFakeServer(tester);
      // 树目录派生的工作区行(cwd==wt.path)在场:移除成功后要被乐观摘掉
      setupRoutes(s, extraWs: [ws(wtPath)]);
      await pump(tester, s);
      await expandRepo(tester);
      // 观察者 store:与弹层 store 共享静态 TreeCache(同 serverUrl),直接断言缓存状态
      final observer = WorkspaceTreeStore(ctrlFor(s));
      expect(observer.items.any((w) => w.cwd == wtPath), isTrue);

      await tester.tap(
        find.text('fix-login'),
      ); // 展开折叠组,让 expandedWt/sessions 落上 wt.path
      await settleAsync(tester);
      expect(observer.expandedWt.contains(wtPath), isTrue);

      await tester.longPress(find.text('fix-login'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('移除 worktree'));
      await settleAsync(tester);
      expect(s.hitsOf('POST', '/api/worktrees/remove'), 1);
      expect(observer.items.any((w) => w.cwd == wtPath), isFalse);
      expect(observer.expandedWt.contains(wtPath), isFalse);
      expect(observer.sessions.containsKey(wtPath), isFalse);
      expect(find.text('fix-login'), findsNothing);
    },
  );

  testWidgets(
    'dirty worktree 移除:菜单点「移除 worktree」先出确认框,确认后带 force;行上画 dirty 圆点',
    (tester) async {
      final s = await startFakeServer(tester);
      setupRoutes(s, dirty: true);
      await pump(tester, s);
      await expandRepo(tester);
      expect(find.byIcon(Icons.circle), findsOneWidget); // dirty 圆点(常显,橙色)
      expect(find.byIcon(Icons.merge_rounded), findsNothing); // dirty 无行内合并钮

      await tester.longPress(find.text('fix-login'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('移除 worktree'));
      await tester.pumpAndSettle();
      expect(find.textContaining('未提交改动'), findsOneWidget); // 确认框先出
      expect(s.hitsOf('POST', '/api/worktrees/remove'), 0, reason: '未确认不发请求');

      await tester.tap(find.text('移除')); // 确认键(action 文案)
      await settleConfirm(tester);
      await settleAsync(tester);
      expect(s.hitsOf('POST', '/api/worktrees/remove'), 1);
      expect(s.bodiesFor('/api/worktrees/remove').single, {
        'repo': repoTop,
        'name': 'fix-login',
        'force': true,
      });
      expect(find.text('fix-login'), findsNothing);
    },
  );

  testWidgets('已有缓存 worktrees 时重拉失败:照常渲染缓存行,不顶成错误行', (tester) async {
    final s = await startFakeServer(tester);
    setupRoutes(s);
    // 覆写:首次拉真数据,之后 500(与 sessions 区块一致:失败只记 wtErr 不清缓存)
    // 注意 FakeServer 在调 handler 前已记 hits,这里用本地计数器避免首次误判为重拉
    var wtCalls = 0;
    s.routes['GET /api/worktrees'] = (req, body) async {
      final n = wtCalls++;
      if (n == 0) {
        return await FakeServer.json(req, {
          'worktrees': [
            {
              'name': 'fix-login',
              'path': wtPath,
              'branch': 'pibuddy/fix-login',
              'dirty': false,
            },
          ],
        });
      }
      return await FakeServer.json(req, {'error': 'boom'}, status: 500);
    };
    await pump(tester, s);
    await expandRepo(tester);
    expect(find.text('fix-login'), findsOneWidget); // 缓存已落

    // 手动刷新:重拉失败 → 修复后缓存行照常渲染,错误行不出现
    await tester.tap(find.byIcon(Icons.refresh_rounded));
    await settleAsync(tester);
    expect(s.hitsOf('GET', '/api/worktrees'), 2);
    expect(find.text('fix-login'), findsOneWidget);
    expect(find.text('worktree 加载失败,点此重试'), findsNothing);
  });

  testWidgets(
    '长按 worktree → 重命名:sheet 预填现名,提交 POST rename(repo/name/newName)并重拉列表',
    (tester) async {
      final s = await startFakeServer(tester);
      setupRoutes(s);
      await pump(tester, s);
      await expandRepo(tester);
      expect(s.hitsOf('GET', '/api/worktrees'), 1);

      await tester.longPress(find.text('fix-login'));
      await tester.pumpAndSettle();
      expect(find.text('重命名'), findsOneWidget); // 菜单先出
      await tester.tap(find.text('重命名'));
      await tester.pumpAndSettle();
      // sheet 预填现名;提交键文案同为「重命名」(菜单已关,不冲突)
      final ctrl = tester.widget<TextField>(find.byType(TextField)).controller!;
      expect(ctrl.text, 'fix-login');
      expect(find.textContaining('目录与分支一起改名'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'fix-theme');
      await tester.tap(find.text('重命名'));
      await settleAsync(tester);
      expect(s.hitsOf('POST', '/api/worktrees/rename'), 1);
      expect(s.bodiesFor('/api/worktrees/rename').single, {
        'repo': repoTop,
        'name': 'fix-login',
        'newName': 'fix-theme',
      });
      expect(s.hitsOf('GET', '/api/worktrees'), 2, reason: '重命名成功后重拉列表');
      expect(find.textContaining('已重命名为'), findsOneWidget);
    },
  );

  testWidgets('重命名 attached 409:toast 引导先把会话切走,不重拉列表', (tester) async {
    final s = await startFakeServer(tester);
    setupRoutes(s);
    s.routes['POST /api/worktrees/rename'] = (req, body) async =>
        FakeServer.json(req, {'error': 'attached'}, status: 409);
    await pump(tester, s);
    await expandRepo(tester);
    await tester.longPress(find.text('fix-login'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重命名'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重命名')); // 预填名直接提交即可触发服务端错误
    await settleAsync(tester);
    expect(s.hitsOf('POST', '/api/worktrees/rename'), 1);
    expect(find.text('先把会话切走再改名'), findsOneWidget);
    expect(s.hitsOf('GET', '/api/worktrees'), 1, reason: '失败不重拉');
  });

  testWidgets('重命名 name-required 400:toast 提示名字不能为空,不重拉列表', (tester) async {
    final s = await startFakeServer(tester);
    setupRoutes(s);
    s.routes['POST /api/worktrees/rename'] = (req, body) async =>
        FakeServer.json(req, {'error': 'name-required'}, status: 400);
    await pump(tester, s);
    await expandRepo(tester);
    await tester.longPress(find.text('fix-login'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重命名'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重命名')); // 预填名直接提交即可触发服务端错误
    await settleAsync(tester);
    expect(s.hitsOf('POST', '/api/worktrees/rename'), 1);
    expect(find.text('名字不能为空'), findsOneWidget);
    expect(s.hitsOf('GET', '/api/worktrees'), 1, reason: '失败不重拉');
  });

  testWidgets('worktree 名 wt-tmp- 开头:名字旁挂「待定名」小标;普通名没有', (tester) async {
    final s = await startFakeServer(tester);
    setupRoutes(s);
    s.routes['GET /api/worktrees'] = (req, body) async => FakeServer.json(req, {
      'worktrees': [
        {
          'name': 'wt-tmp-a1b2',
          'path': '/home/u/proj-a-wt/wt-tmp-a1b2',
          'branch': 'pibuddy/wt-tmp-a1b2',
          'dirty': false,
        },
        {
          'name': 'fix-login',
          'path': wtPath,
          'branch': 'pibuddy/fix-login',
          'dirty': false,
        },
      ],
    });
    await pump(tester, s);
    await expandRepo(tester);
    expect(find.text('wt-tmp-a1b2'), findsOneWidget);
    expect(find.text('待定名'), findsOneWidget); // 两条里只有 tmp 行有 tag
  });

  testWidgets('新建 worktree sheet 空名 helper:提示自动建 + 首次干活后自动定名', (tester) async {
    final s = await startFakeServer(tester);
    setupRoutes(s);
    await pump(tester, s);
    await expandRepo(tester);
    await tester.longPress(find.text('proj-a'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新建 worktree'));
    await tester.pumpAndSettle();
    expect(find.textContaining('留空自动建'), findsOneWidget);
    expect(find.textContaining('首次干活后自动定名'), findsOneWidget);
    expect(find.textContaining('留空则自动命名'), findsNothing); // 旧文案不残留
    await tester.tapAt(const Offset(10, 10)); // 点遮罩关弹层
    await tester.pumpAndSettle();
  });

  testWidgets('tap 折叠组头:展开显示树内会话行(按 cwd 拉 sessions),再 tap 收起', (tester) async {
    final s = await startFakeServer(tester);
    setupRoutes(s);
    // 会话列表按 cwd 区分:只有树目录下有会话
    s.routes['GET /api/sessions'] = (req, body) async {
      final cwd = req.uri.queryParameters['cwd'] ?? '';
      return FakeServer.json(req, {
        'sessions': cwd == wtPath
            ? [
                {
                  'id': 'w1',
                  'name': '修复登录调试',
                  'preview': '',
                  'path': '/s/w1.jsonl',
                  'cwd': wtPath,
                  'modified': DateTime.now().toIso8601String(),
                  'messageCount': 2,
                  'running': false,
                },
              ]
            : <Map<String, dynamic>>[],
      });
    };
    await pump(tester, s);
    await expandRepo(tester);
    expect(find.text('修复登录调试'), findsNothing); // 未展开不出子区

    await tester.tap(find.text('fix-login')); // 头行 tap = 展开(不再是切目录)
    await settleAsync(tester);
    expect(find.text('修复登录调试'), findsOneWidget); // 子区会话行
    expect(
      s.hits.any(
        (h) =>
            h.startsWith('GET /api/sessions') &&
            h.contains(Uri.encodeComponent(wtPath)),
      ),
      isTrue,
      reason: '按 wt.path 拉 sessions',
    );

    await tester.tap(find.text('fix-login')); // 再 tap = 收起
    await settleAsync(tester);
    expect(find.text('修复登录调试'), findsNothing);
  });

  testWidgets('干净树行内合并按钮:点它直接进合并确认层,确认后 POST merge', (tester) async {
    final s = await startFakeServer(tester);
    setupRoutes(s);
    s.routes['POST /api/worktrees/merge'] = (req, body) async =>
        FakeServer.json(req, {
          'merged': true,
          'branch': 'pibuddy/fix-login',
          'detail': 'Fast-forward',
        });
    await pump(tester, s);
    await expandRepo(tester);
    expect(find.byIcon(Icons.merge_rounded), findsOneWidget); // clean: 行内快捷钮

    await tester.tap(find.byIcon(Icons.merge_rounded));
    await tester.pumpAndSettle();
    expect(find.textContaining('预检'), findsOneWidget); // 确认层先出
    expect(s.hitsOf('POST', '/api/worktrees/merge'), 0, reason: '未确认不发请求');

    await tester.tap(find.text('合并'));
    await settleConfirm(tester);
    await settleAsync(tester);
    expect(s.hitsOf('POST', '/api/worktrees/merge'), 1);
    expect(s.bodiesFor('/api/worktrees/merge').single, {
      'repo': repoTop,
      'name': 'fix-login',
    });
  });

  testWidgets('cwd 落在自管树里的工作区行被折叠组抑制;stale(不在树列表里)照常渲染', (tester) async {
    final s = await startFakeServer(tester);
    setupRoutes(
      s,
      extraWs: [
        ws(wtPath, modified: 3),
        ws('/home/u/proj-a-wt/gone', modified: 4),
      ],
    );
    await pump(tester, s);
    // 树列表还没拉:回退平铺,两行都在(不丢当前会话入口)
    expect(find.textContaining('~/proj-a-wt/fix-login'), findsOneWidget);
    expect(find.text('gone'), findsOneWidget);

    await expandRepo(tester);
    // ignore: avoid_print
    // fix-login 被树折叠组抑制;gone 不在树列表里,stale 行保留
    expect(find.textContaining('~/proj-a-wt/fix-login'), findsNothing);
    expect(find.text('gone'), findsOneWidget);
    expect(find.text('fix-login'), findsOneWidget); // 只剩折叠组头这一行
  });
}
