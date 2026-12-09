import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/notices.dart';
import 'package:pibuddy_app/widgets/notice_sheet.dart';

/// 铃铛角标与通知面板:数字/99+ 截断、条目点击回跳、清空、左滑删除、完成/中止形态
void main() {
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

  testWidgets('铃铛角标:显示未读数,超 99 截断为 99+', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: Center(child: NoticeBell(count: 3)))),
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

  testWidgets('面板:条目展示完成/中止形态;点击 pop 并回传条目', (tester) async {
    final opened = <NoticeEntry>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => showNoticeSheet(
                  context,
                  entries: [e1, e2],
                  onOpen: opened.add,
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
    expect(find.text('「被停的会话」已中止'), findsOneWidget);
    expect(find.textContaining('proj'), findsOneWidget, reason: '副标显 cwd 末段');
    expect(find.text('×2'), findsOneWidget, reason: '合并次数角标');
    expect(find.text('清空'), findsOneWidget);

    await tester.tap(find.text('「编译修复」已完成'));
    await tester.pumpAndSettle();
    expect(opened.map((e) => e.sid), ['s9'], reason: '点击回传条目供跳转');
    expect(find.text('「编译修复」已完成'), findsNothing, reason: '面板已关');
  });

  testWidgets('面板:清空与左滑删除只影响快照', (tester) async {
    final opened = <NoticeEntry>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => showNoticeSheet(
                  context,
                  entries: [e1, e2],
                  onOpen: opened.add,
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

    // 左滑删除 e1
    await tester.drag(find.text('「编译修复」已完成'), const Offset(-500, 0));
    await tester.pumpAndSettle();
    expect(find.text('「编译修复」已完成'), findsNothing);
    expect(find.text('「被停的会话」已中止'), findsOneWidget);

    // 清空 → 空态占位
    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    expect(find.text('没有新通知'), findsOneWidget);
    expect(find.text('清空'), findsNothing, reason: '空了就不再提供清空');
    expect(opened, isEmpty, reason: '删除/清空不触发跳转');
  });
}
