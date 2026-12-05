import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/sessions_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

// C3:会话列表 — 打开即有骨架、搜索过滤、置顶分组、重命名 POST。

class _FakeApi extends Api {
  _FakeApi(super.s);
  final List<Map<String, dynamic>> renameCalls = [];

  List<Map<String, dynamic>> get sessions => [
        {
          'id': 'a1',
          'name': '登录页调试',
          'preview': '先看 validator',
          'path': '/s/a1.jsonl',
          'cwd': '/home/u',
          'modified': DateTime.now().toIso8601String(),
          'messageCount': 4,
          'running': false,
        },
        {
          'id': 'b2',
          'name': '发版流程',
          'preview': 'release.sh 走查',
          'path': '/s/b2.jsonl',
          'cwd': '/home/u',
          'modified': DateTime.now().toIso8601String(),
          'messageCount': 9,
          'running': false,
        },
      ];

  @override
  Future<Map<String, dynamic>> get(String path, [Map<String, String>? q]) async {
    if (path.startsWith('/api/sessions')) return {'sessions': sessions};
    if (path == '/api/version') return {};
    return {};
  }

  @override
  @override
  Future<Map<String, dynamic>> post(
    String path, [
    Map<String, dynamic>? body,
  ]) async {
    if (path.contains('/rename')) {
      renameCalls.add({'path': path, 'body': body});
      return {};
    }
    return {};
  }
}

void main() {
  testWidgets('会话列表:打开即渲染、搜索过滤、无结果提示', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = ChatController();
    addTearDown(c.dispose);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: Builder(builder: (ctx) {
        return Center(
          child: TextButton(
            onPressed: () => showSessionsSheet(ctx, c),
            child: const Text('open'),
          ),
        );
      })),
    ));
    await tester.pumpAndSettle(); // 构造器异步 init 会覆写 api,等它跑完再换假 Api
    c.api = _FakeApi(c.settings);
    await tester.tap(find.text('open'));
    await tester.pump(); // 骨架帧
    expect(find.text('暂无会话'), findsNothing); // 不先落"空"文案
    await tester.pumpAndSettle();
    expect(find.text('登录页调试'), findsOneWidget);
    expect(find.text('发版流程'), findsOneWidget);
    // 预览行可见
    expect(find.text('先看 validator'), findsOneWidget);

    // 搜索过滤
    await tester.enterText(find.byType(TextField), '登录');
    await tester.pumpAndSettle();
    expect(find.text('登录页调试'), findsOneWidget);
    expect(find.text('发版流程'), findsNothing);

    await tester.enterText(find.byType(TextField), '不存在xyz');
    await tester.pumpAndSettle();
    expect(find.textContaining('没有匹配'), findsOneWidget);

    // 收尾必须关 sheet:LayerGuard 是静态计数,不关会挡住下一个用例
    await tester.tapAt(const Offset(10, 10)); // 点屏障关闭
    await tester.pumpAndSettle();
  });

  testWidgets('重命名:输入新名字 → POST /rename 并即时更新列表', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = ChatController();
    addTearDown(c.dispose);
    final api = _FakeApi(c.settings);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: Builder(builder: (ctx) {
        return Center(
          child: TextButton(
            onPressed: () => showSessionsSheet(ctx, c),
            child: const Text('open'),
          ),
        );
      })),
    ));
    await tester.pumpAndSettle();
    c.api = api;
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    // 长按卡片 → 操作菜单 → 重命名
    await tester.longPress(find.text('登录页调试'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重命名'));
    await tester.pumpAndSettle();
    // 重命名对话框里有两个 TextField 断言风险:搜索框在底层 sheet 仍在树上,
    // 用 hint 定位对话框里的输入框
    await tester.enterText(
      find.widgetWithText(TextField, '会话名称'),
      '新名字会话',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(api.renameCalls, hasLength(1));
    expect(api.renameCalls.single['body']['name'], '新名字会话');
    expect(find.text('新名字会话'), findsOneWidget);
    expect(find.text('登录页调试'), findsNothing);

    await tester.tapAt(const Offset(10, 10)); // 关 sheet,释放 LayerGuard
    await tester.pumpAndSettle();
  });
}
