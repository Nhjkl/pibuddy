import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/tool_detail_sheet.dart';

import 'support/fake_server.dart';

void main() {
  setUp(initTestEnv);
  tearDown(resetTestEnv);

  // 剪贴板桩:Clipboard.setData 的文本收进 clips 供断言
  final clips = <String>[];
  void stubClipboard(WidgetTester tester) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clips.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
  }

  Future<void> openSheet(
    WidgetTester tester,
    ToolItem tool, {
    Listenable? listenable,
    Widget Function(int i)? imageBuilder,
  }) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: SizedBox.shrink())),
    );
    unawaited(
      showToolDetailSheet(
        tester.element(find.byType(Scaffold)),
        tool: tool,
        label: 'bash',
        listenable: listenable,
        imageBuilder: imageBuilder,
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder inSheet(Finder f) =>
      find.descendant(of: find.byType(BottomSheet), matching: f);

  // _CopyBtn 的开关状态看里面那颗 TextButton
  bool copyEnabled(WidgetTester tester, Key key) =>
      tester
          .widget<TextButton>(
            find.descendant(
              of: find.byKey(key),
              matching: find.byType(TextButton),
            ),
          )
          .onPressed !=
      null;

  // ListView 懒构建:反复上滑直到目标进入视口
  Future<void> scrollTo(WidgetTester tester, Finder f) async {
    for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
      await tester.drag(find.byType(ListView), const Offset(0, -400));
      await tester.pumpAndSettle();
    }
  }

  testWidgets('底单显示命令 / 输出全文,复制命令、复制输出写全文到剪贴板', (tester) async {
    stubClipboard(tester);
    final command = 'echo ${'x' * 300} --tail-end';
    const output = 'line1\nline2 --out-end';
    final tool = ToolItem(id: 't1', name: 'bash', title: '列目录')
      ..running = false
      ..preview = command
      ..result = output
      ..imgs = 1;
    await openSheet(
      tester,
      tool,
      imageBuilder: (i) => SizedBox(key: Key('img$i'), width: 12, height: 12),
    );
    expect(inSheet(find.text('bash · 列目录')), findsOneWidget);
    expect(inSheet(find.text('完成')), findsOneWidget);
    expect(inSheet(find.text('命令')), findsOneWidget);
    expect(inSheet(find.text('输出')), findsOneWidget);
    expect(inSheet(find.textContaining('--tail-end')), findsOneWidget);
    expect(inSheet(find.textContaining('--out-end')), findsOneWidget);
    expect(inSheet(find.byKey(const Key('img0'))), findsOneWidget);

    await tester.tap(find.byKey(const Key('copy-cmd')));
    await tester.pump();
    expect(clips.last, command);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    await tester.tap(find.byKey(const Key('copy-out')));
    await tester.pump();
    expect(clips.last, output);
    expect(find.byIcon(Icons.check_rounded), findsNWidgets(2));

    await tester.pump(const Duration(milliseconds: 1300));
  });

  testWidgets('工具还在跑:输出到了自动出现,复制输出由置灰变可用', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    final tool = ToolItem(id: 't2', name: 'bash', title: '列目录');
    await openSheet(tester, tool, listenable: c);
    expect(inSheet(find.text('运行中…')), findsOneWidget);
    expect(inSheet(find.text('运行中,暂无输出')), findsOneWidget);
    expect(copyEnabled(tester, const Key('copy-out')), isFalse);

    tool
      ..result = 'done'
      ..running = false;
    c.refresh(); // 公开 API 立即通知(_notify 走微任务合并,pump 等不到)
    await tester.pump();
    expect(inSheet(find.textContaining('done')), findsOneWidget);
    expect(inSheet(find.text('完成')), findsOneWidget);
    expect(copyEnabled(tester, const Key('copy-out')), isTrue);

    await tester.pump(const Duration(milliseconds: 1300));
  });

  testWidgets('出错:状态「出错」,输出正文用 cs.error 色', (tester) async {
    final tool = ToolItem(id: 't3', name: 'bash', title: '搜')
      ..running = false
      ..isError = true
      ..result = 'boom';
    await openSheet(tester, tool);
    expect(inSheet(find.text('出错')), findsOneWidget);
    final st = tester.widget<SelectableText>(
      inSheet(
        find.byWidgetPredicate(
          (w) => w is SelectableText && (w.data ?? '').contains('boom'),
        ),
      ),
    );
    final cs = Theme.of(tester.element(find.byType(BottomSheet))).colorScheme;
    expect(st.style?.color, cs.error);

    await tester.pump(const Duration(milliseconds: 1300));
  });

  testWidgets('命令为空、只有输出:不显示「命令」段,复制命令置灰', (tester) async {
    final tool = ToolItem(id: 't4', name: '', title: '')
      ..running = false
      ..result = 'r';
    await openSheet(tester, tool);
    expect(inSheet(find.text('命令')), findsNothing);
    expect(copyEnabled(tester, const Key('copy-cmd')), isFalse);
    expect(copyEnabled(tester, const Key('copy-out')), isTrue);

    await tester.pump(const Duration(milliseconds: 1300));
  });

  testWidgets('超长命令 / 输出:只显示前 20000 字并提示,复制的是全文', (tester) async {
    stubClipboard(tester);
    final command = 'a' * 25000;
    final output = 'b' * 25000;
    final tool = ToolItem(id: 't5', name: 'bash', title: '长')
      ..running = false
      ..preview = command
      ..result = output;
    await openSheet(tester, tool);
    expect(find.text('只显示前 20000 字 · 复制命令为全文'), findsOneWidget);
    await scrollTo(tester, find.text('只显示前 20000 字 · 复制输出为全文'));
    expect(find.text('只显示前 20000 字 · 复制输出为全文'), findsOneWidget);
    await tester.tap(find.byKey(const Key('copy-cmd')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('copy-out')));
    await tester.pump();
    expect(clips[clips.length - 2].length, 25000);
    expect(clips.last.length, 25000);

    await tester.pump(const Duration(milliseconds: 1300));
  });

  testWidgets('空白输出当空处理', (tester) async {
    final tool = ToolItem(id: 't6', name: 'bash', title: 'x')
      ..running = false
      ..result = '  \n';
    await openSheet(tester, tool);
    expect(inSheet(find.text('无输出')), findsOneWidget);
    expect(copyEnabled(tester, const Key('copy-out')), isFalse);

    await tester.pump(const Duration(milliseconds: 1300));
  });

  testWidgets('关闭底单后勾号计时器不泄漏', (tester) async {
    stubClipboard(tester);
    final tool = ToolItem(id: 't7', name: 'bash', title: 'x')
      ..running = false
      ..preview = 'ls'
      ..result = 'ok';
    await openSheet(tester, tool);
    await tester.tap(find.byKey(const Key('copy-cmd')));
    await tester.pump();
    await tester.tap(find.byTooltip('关闭'));
    // 底单退场动画 + 1200ms 勾号计时器走完;计时器若泄漏会在测试收尾抛 pending timer
    await tester.pump(const Duration(milliseconds: 1300));
  });
}
