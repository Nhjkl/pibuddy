import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/notices.dart';
import 'package:pibuddy_app/widgets/notice_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 铃铛角标与通知面板:数字/99+ 截断、面板只读不清托盘、点击回传、
/// 左滑=单条已读、全部已读读空自动收起、完成/中止形态
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime.now().millisecondsSinceEpoch;
  final e1 = NoticeEntry(
    sid: 's9',
    cwd: '/home/u/proj',
    path: '/home/u/proj/s9.jsonl',
    name: '编译修复',
    ts: now,
  );
  final e2 = NoticeEntry(
    sid: 'sa',
    cwd: '/home/u/other',
    name: '被停的会话',
    count: 2,
    ts: now - 60000,
    aborted: true,
  );

  ChatController mk() {
    SharedPreferences.setMockInitialValues({});
    final c = ChatController();
    c.notices.addAll([e1, e2]); // 直接种托盘:面板活绑定的展示源
    return c;
  }

  Future<ChatController> openSheet(WidgetTester tester) async {
    final c = mk();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => showNoticeSheet(
                  context,
                  controller: c,
                  onOpen: (_) {}, // 跳会话由 chat_screen 负责,面板测试只验证回传
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return c;
  }

  testWidgets('铃铛角标:显示未读数,超 99 截断为 99+', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Center(child: NoticeBell(count: 3))),
      ),
    );
    expect(find.text('3'), findsOneWidget);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Center(child: NoticeBell(count: 120))),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('99+'), findsOneWidget);
    expect(find.text('120'), findsNothing);
  });

  testWidgets('面板只读:打开不清托盘;点击回传条目且托盘不变', (tester) async {
    final opened = <NoticeEntry>[];
    final c = mk();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () =>
                    showNoticeSheet(context, controller: c, onOpen: opened.add),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('「编译修复」已完成'), findsOneWidget);
    expect(find.text('「被停的会话」已中止'), findsOneWidget);
    expect(find.textContaining('proj'), findsOneWidget, reason: '副标显 cwd 末段');
    expect(find.text('×2'), findsOneWidget, reason: '合并次数角标');
    expect(c.notices.length, 2, reason: '打开面板不清托盘');

    await tester.tap(find.text('「编译修复」已完成'));
    await tester.pumpAndSettle();
    expect(opened.map((e) => e.sid), ['s9'], reason: '点击回传条目供跳转');
    expect(find.text('「编译修复」已完成'), findsNothing, reason: '面板已关');
    expect(c.notices.length, 2, reason: '只看不消;进会话才由 useSession 消对应条');
  });

  testWidgets('左滑=单条已读,其余保留;全部已读读空自动收起', (tester) async {
    final c = await openSheet(tester);

    // 左滑删除 e1 → 托盘只剩 e2,面板仍开
    await tester.drag(find.text('「编译修复」已完成'), const Offset(-500, 0));
    await tester.pumpAndSettle();
    expect(find.text('「编译修复」已完成'), findsNothing);
    expect(find.text('「被停的会话」已中止'), findsOneWidget);
    expect(c.notices.map((n) => n.sid), ['sa'], reason: '单条已读,其余保留');

    // 全部已读 → 托盘清空 → 面板自动收起
    await tester.tap(find.text('全部已读'));
    await tester.pumpAndSettle();
    expect(c.notices, isEmpty);
    expect(find.text('通知'), findsNothing, reason: '读空自动收起');
  });

  testWidgets('点最后一条进会话:退场期间托盘被清空也不二次 pop 主页(黑屏回归)', (
    tester,
  ) async {
    // 真实链路:onOpen → openSession → useSession → enterSession 就地清掉该会话未读;
    // 面板退场动画期间 State 仍 mounted,若此时托盘空了再「自动收起」就会弹掉主页 = 黑屏
    final c = mk()..notices.removeWhere((n) => n.sid == 'sa');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => showNoticeSheet(
                  context,
                  controller: c,
                  onOpen: (_) {
                    c.notices.clear(); // 进会话即消未读
                    c.refresh();
                  },
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('「编译修复」已完成'), findsOneWidget);

    await tester.tap(find.text('「编译修复」已完成'));
    await tester.pumpAndSettle();
    expect(c.notices, isEmpty);
    expect(find.text('「编译修复」已完成'), findsNothing, reason: '面板已关');
    expect(find.text('open'), findsOneWidget, reason: '主页还在:没有被多 pop 一次');
  });

  testWidgets('空托盘直达空态文案', (tester) async {
    final c = mk()..notices.clear();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () =>
                    showNoticeSheet(context, controller: c, onOpen: (_) {}),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('没有未读'), findsOneWidget);
    expect(find.text('全部已读'), findsNothing, reason: '空了不提供已读按钮');
  });

  testWidgets('后台待答置顶展示并带「待答」琥珀标,点按回传跳转凭据', (tester) async {
    final opened = <NoticeEntry>[];
    final c = mk();
    c.ledger.bgAsks['s_ask'] = '是否删除临时目录？';
    c.ledger.bgAskMeta['s_ask'] = {
      'reqId': 'r1',
      'cwd': '/home/u/demo',
      'path': '/home/u/demo/s_ask.jsonl',
    };
    expect(c.bellCount, 4, reason: '3 条未读完成(1+2) + 1 条后台待答');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () =>
                    showNoticeSheet(context, controller: c, onOpen: opened.add),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('是否删除临时目录？'), findsOneWidget);
    expect(find.text('待答'), findsOneWidget);
    expect(
      tester.getCenter(find.text('是否删除临时目录？')).dy,
      lessThan(tester.getCenter(find.text('「编译修复」已完成')).dy),
      reason: '后台待答置顶排在已完成之前',
    );
    await tester.tap(find.text('是否删除临时目录？'));
    await tester.pumpAndSettle();
    expect(opened.single.sid, 's_ask');
    expect(opened.single.cwd, '/home/u/demo');
    expect(opened.single.path, '/home/u/demo/s_ask.jsonl');
  });
}
