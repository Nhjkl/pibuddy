import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/util.dart';
import 'package:pibuddy_app/widgets/workspace_tree_sheet.dart';

import 'support/fake_server.dart';

/// worktree 行「合并回主检出」:长按出菜单(动作码 mergewt)→ 确认层(branch
/// → repo + 预检提示)→ POST /api/worktrees/merge → 409 文案映射 / 成功强刷
/// worktree 列表。真 HTTP 打进程内 FakeServer,套 settleAsync 窗口推进 IO
/// (与 workspace_tree_worktree_test 同款脚手架);每用例新端口 → apiIdent
/// 变化 → 静态 _TreeCache 自然作废,用例间不串态。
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

  /// GET /api/workspaces:plain 无 repo(当前目录),proj-a 带 repo;
  /// GET /api/worktrees:恰 1 条 clean 假 worktree
  void setupRoutes(FakeServer s) {
    s.routes['GET /api/workspaces'] = (req, body) async =>
        FakeServer.json(req, {
          'home': '/home/u',
          'pins': <String>[],
          'workspaces': [
            ws('/home/u/plain', modified: 2),
            ws(repoTop, repo: repoTop),
          ],
        });
    s.routes['GET /api/worktrees'] = (req, body) async => FakeServer.json(req, {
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

  /// 走完整合并流:长按 worktree 行 → 菜单「合并回主检出」→ 确认层点「合并」
  Future<void> mergeViaMenu(WidgetTester tester) async {
    await tester.longPress(find.text('pibuddy/fix-login'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('合并回主检出'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('合并')); // 确认键(action 文案)
    await settleConfirm(tester);
    await settleAsync(tester);
  }

  Future<void> closeMenu(WidgetTester tester) async {
    await tester.tapAt(const Offset(10, 10)); // 点遮罩关菜单
  }

  testWidgets('长按 worktree 行出菜单:含「合并回主检出」,不再直接移除;普通工作区行没有', (tester) async {
    final s = await startFakeServer(tester);
    setupRoutes(s);
    await pump(tester, s);
    await expandRepo(tester);
    expect(find.text('pibuddy/fix-login'), findsOneWidget);

    await tester.longPress(find.text('pibuddy/fix-login'));
    await tester.pumpAndSettle();
    expect(find.text('合并回主检出'), findsOneWidget);
    expect(find.text('移除 worktree'), findsOneWidget);
    expect(
      s.hitsOf('POST', '/api/worktrees/remove'),
      0,
      reason: '长按先出菜单,不再直接移除',
    );
    await closeMenu(tester);
    await tester.pumpAndSettle();

    // 普通工作区行(无 repo)的菜单没有合并入口
    await tester.longPress(find.text('plain'));
    await tester.pumpAndSettle();
    expect(find.text('合并回主检出'), findsNothing);
    await closeMenu(tester);
    await tester.pumpAndSettle();
  });

  testWidgets('确认层:显示 branch → repo 与预检提示;确认后才 POST {repo, name}', (
    tester,
  ) async {
    final s = await startFakeServer(tester);
    setupRoutes(s);
    await pump(tester, s);
    await expandRepo(tester);

    await tester.longPress(find.text('pibuddy/fix-login'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('合并回主检出'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('→'),
      findsOneWidget,
      reason: '确认层显示 branch → repo',
    );
    expect(find.textContaining('预检'), findsOneWidget, reason: '确认层提示预检规则');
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

  testWidgets('409 文案映射:worktree-dirty 含「先提交」;merge-conflict 列文件含「请到终端解决冲突」', (
    tester,
  ) async {
    final s = await startFakeServer(tester);
    setupRoutes(s);
    s.routes['POST /api/worktrees/merge'] = (req, body) async =>
        FakeServer.json(req, {'error': 'worktree-dirty'}, status: 409);
    await pump(tester, s);
    await expandRepo(tester);

    await mergeViaMenu(tester);
    expect(find.textContaining('先提交'), findsOneWidget);

    // 换冲突响应再走一遍:列出冲突文件 + 指引到终端
    s.routes['POST /api/worktrees/merge'] = (req, body) async =>
        FakeServer.json(req, {
          'error': 'merge-conflict',
          'files': ['app/main.dart', 'lib/util.dart'],
        }, status: 409);
    await mergeViaMenu(tester);
    expect(find.textContaining('请到终端解决冲突'), findsOneWidget);
    expect(find.textContaining('app/main.dart'), findsOneWidget);
    expect(find.textContaining('lib/util.dart'), findsOneWidget);
    expect(s.hitsOf('GET', '/api/worktrees'), 1, reason: '合并失败不触发刷新');
  });

  testWidgets('200 成功:强刷 worktree 列表,toast 提示分支保留,行仍在', (tester) async {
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
    expect(s.hitsOf('GET', '/api/worktrees'), 1); // 展开拉过一次

    await mergeViaMenu(tester);
    expect(s.hitsOf('GET', '/api/worktrees'), 2, reason: '成功后强刷 worktree 缓存');
    expect(find.textContaining('已合并'), findsOneWidget);
    expect(find.text('pibuddy/fix-login'), findsOneWidget, reason: '分支保留,行仍在');
  });
}
