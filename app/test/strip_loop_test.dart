import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';

import 'support/fake_server.dart';

// 折叠条 agent loop 可视化(原型 strip-loop 方案 b):
//  A. 活动胶囊:阶段前进在 chip 间滑动;下一轮回到 ☁(回绕)原位淡出 → 到 ☁ 淡入;
//     run 收敛原位淡出;减少动画直接跳位。子项布局不动、无 ticker 残留。
//  B. 活耗时:任务在跑尾注每秒走(对齐整秒),收敛后换成静态值并停表。

/// 系统「减少动画」:沿用真实 MediaQuery 数据只翻开关(裸 MediaQueryData 尺寸为 0 会炸布局)
class _RmWrapper extends StatelessWidget {
  final Widget child;
  const _RmWrapper(this.child);
  @override
  Widget build(BuildContext context) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: true),
    child: child,
  );
}

void main() {
  tearDown(resetTestEnv);
  ChatController buildRun() {
    final c = ChatController();
    addTearDown(c.dispose);
    final u = UserMsg('run')..ts = 1000;
    c.items.add(u);
    final a1 = AssistantMsg()
      ..thinking = 'x'
      ..thinkSegs = 1
      ..streaming = false
      ..ts = 3000
      ..endTs = 5000;
    a1.tools.add(ToolItem(id: 'b0', name: 'bash')..running = false);
    c.items.add(a1);
    return c;
  }

  Future<void> pumpApp(WidgetTester tester, ChatController c) =>
      tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: c,
              builder: (_, _) => TranscriptView(c),
            ),
          ),
        ),
      );

  Finder strip() => find
      .ancestor(
        of: find.byIcon(Icons.expand_more),
        matching: find.byType(Material),
      )
      .first;
  Finder phaseRow() => find.descendant(
    of: strip(),
    matching: find.byWidgetPredicate(
      (w) => w.runtimeType.toString() == '_PhaseRow',
    ),
  );
  // chip = _actChip 的 Row;呼吸中图标会变实,所以按 _Breath.icon(恒为空心版)找
  Finder chipOf(IconData icon) => find
      .ancestor(
        of: find.byWidgetPredicate(
          (w) =>
              w.runtimeType.toString() == '_Breath' &&
              (w as dynamic).icon == icon,
        ),
        matching: find.byType(Row),
      )
      .first;

  testWidgets('胶囊:阶段前进滑动、回绕原位淡出再淡入、收敛淡出', (tester) async {
    final c = buildRun();
    await pumpApp(tester, c);
    await tester.pump();
    final ro = tester.renderObject(phaseRow()) as dynamic;
    expect(ro.debugCap, isNull); // 不在跑:没有胶囊
    expect(ro.debugTickerActive, isFalse);

    // 任务在跑、末轮已结束、没工具在跑 = 等接口:☁ 呼吸,胶囊在 ☁ 上淡入
    c.busy = true;
    c.refresh();
    await tester.pump();
    final reqL = tester.getRect(chipOf(Icons.cloud_outlined)).left;
    expect(ro.debugTickerActive, isTrue);
    expect(
      ro.debugCap!.left + tester.getRect(phaseRow()).left,
      closeTo(reqL - 3, .01),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(ro.debugAlpha, closeTo(1, .01));
    expect(ro.debugTickerActive, isFalse);

    // 新一轮思考到达:☁ 结算静止,胶囊滑到 🧠
    final a2 = AssistantMsg()..thinkOpen = true;
    c.items.add(a2);
    c.refresh();
    await tester.pump();
    expect(ro.debugTickerActive, isTrue);
    await tester.pump(const Duration(milliseconds: 110));
    final thinkL = tester.getRect(chipOf(Icons.psychology_alt)).left;
    final capL = ro.debugCap!.left + tester.getRect(phaseRow()).left;
    expect(capL, greaterThan(reqL)); // 已经离开 ☁
    expect(capL, lessThan(thinkL - 1)); // 还没到 🧠:中途
    await tester.pump(const Duration(milliseconds: 150));
    expect(
      ro.debugCap!.left + tester.getRect(phaseRow()).left,
      closeTo(thinkL - 3, .01),
    );
    expect(ro.debugTickerActive, isFalse);

    // 工具开跑:滑到 ⚧(思考 chip 在前,前进方向)
    final t = ToolItem(id: 'b1', name: 'bash');
    a2
      ..thinkOpen = false
      ..thinkSegs = 1;
    a2.tools.add(t);
    c.refresh();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final toolL = tester.getRect(chipOf(Icons.build_outlined)).left;
    expect(
      ro.debugCap!.left + tester.getRect(phaseRow()).left,
      closeTo(toolL - 3, .01),
    );

    // 工具跑完、末轮结束 = 回到 ☁ 等接口:回绕 → ⚧ 原位淡出
    t.running = false;
    a2.streaming = false;
    c.refresh();
    await tester.pump();
    final toolL2 = tester.getRect(chipOf(Icons.build_outlined)).left;
    final reqL2 = tester.getRect(chipOf(Icons.cloud_outlined)).left;
    expect(ro.debugTickerActive, isTrue);
    expect(
      ro.debugCap!.left + tester.getRect(phaseRow()).left,
      closeTo(toolL2 - 3, .01),
    );
    await tester.pump(const Duration(milliseconds: 75));
    expect(ro.debugAlpha, closeTo(0.5, .05)); // 还在 ⚧ 上变淡,没有滑回去
    expect(
      ro.debugCap!.left + tester.getRect(phaseRow()).left,
      closeTo(toolL2 - 3, .01),
    );
    await tester.pump(const Duration(milliseconds: 80)); // 淡出完 → 跳到 ☁ 开始淡入
    expect(ro.debugAlpha, closeTo(0, .05));
    expect(
      ro.debugCap!.left + tester.getRect(phaseRow()).left,
      closeTo(reqL2 - 3, .01),
    );
    await tester.pump(const Duration(milliseconds: 90));
    expect(ro.debugAlpha, closeTo(0.5, .05));
    await tester.pump(const Duration(milliseconds: 120));
    expect(ro.debugAlpha, closeTo(1, .01));
    expect(ro.debugTickerActive, isFalse);

    // 收敛(busy=false):☁ 静止,胶囊原位淡出,无残留 ticker
    c.busy = false;
    c.refresh();
    await tester.pump();
    expect(ro.debugTickerActive, isTrue);
    await tester.pump(const Duration(milliseconds: 200));
    expect(ro.debugCap, isNull);
    expect(ro.debugTickerActive, isFalse);
  });

  testWidgets('胶囊:减少动画时直接跳位,不起 ticker', (tester) async {
    final c = buildRun();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: _RmWrapper(
            ListenableBuilder(
              listenable: c,
              builder: (_, _) => TranscriptView(c),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final ro = tester.renderObject(phaseRow()) as dynamic;
    expect(ro.debugCap, isNull);

    c.busy = true;
    c.refresh();
    await tester.pump();
    final reqL = tester.getRect(chipOf(Icons.cloud_outlined)).left;
    expect(ro.debugAlpha, 1);
    expect(
      ro.debugCap!.left + tester.getRect(phaseRow()).left,
      closeTo(reqL - 3, .01),
    );
    expect(ro.debugTickerActive, isFalse);

    final a2 = AssistantMsg()..thinkOpen = true;
    c.items.add(a2);
    c.refresh();
    await tester.pump();
    final thinkL = tester.getRect(chipOf(Icons.psychology_alt)).left;
    expect(ro.debugAlpha, 1);
    expect(
      ro.debugCap!.left + tester.getRect(phaseRow()).left,
      closeTo(thinkL - 3, .01),
    );
    expect(ro.debugTickerActive, isFalse);
  });

  testWidgets('活耗时:任务在跑每秒走一格(钟差换算),收敛后冻结为静态值', (tester) async {
    final c = buildRun();
    final u = c.items.first as UserMsg;
    final a1 = c.items[1] as AssistantMsg;
    // 服务端时间轴上已跑 2.2s:用钟差把本机钟对到服务端(用户消息 ts=1000)
    c.serverSkewMs = 1000 + 2200 - DateTime.now().millisecondsSinceEpoch;
    a1
      ..streaming = true
      ..thinkOpen = true
      ..endTs = null;
    c.busy = true;
    await pumpApp(tester, c);
    await tester.pump();
    expect(find.text('2s'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 1000));
    expect(find.text('3s'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1000));
    expect(find.text('4s'), findsOneWidget);

    // 收敛:末轮结束(message_end 带 durationMs → endTs = ts + 16000),尾注冻结
    a1
      ..streaming = false
      ..thinkOpen = false
      ..endTs = u.ts! + 16000;
    c.busy = false;
    c.refresh();
    await tester.pump();
    expect(find.text('16s'), findsOneWidget);
    expect(find.text('4s'), findsNothing);
    // 活表已卸载:再过 3s 也不变(测试结束时无 pending timer)
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('16s'), findsOneWidget);
  });
}
