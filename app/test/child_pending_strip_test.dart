// 盲窗占位(subagent 工具只有 preparing 占位记录)的 UI 生效:
// 时间轴行走子代理路径并显「准备中」,折叠条 👥 chip 计数生效且呼吸到 👥
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';

import 'support/fake_server.dart';

void main() {
  tearDown(resetTestEnv);
  testWidgets('占位记录:子代理行显「准备中」;👥 chip 计数 +1 且呼吸', (tester) async {
    // 持久化/单例由 resetTestEnv 复位;纯归约数据直填控制器
    final c = ChatController();
    addTearDown(c.dispose);
    c.busy = true;
    final u = UserMsg('q')..ts = 1000;
    c.items.add(u);
    final a = AssistantMsg(ts: 2000)
      ..streaming = false
      ..text = '先干着';
    final tool = ToolItem(id: 's1', name: 'subagent', title: 'scout');
    // 与 transcript._attachPending 同形的占位:runId ~pending/ 前缀 + preparing
    tool.children.add(
      ChildRun(
        runId: '~pending/s1',
        agent: 'scout',
        task: '',
        status: 'preparing',
      ),
    );
    a.tools.add(tool);
    c.items.add(a);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    await tester.pump(const Duration(milliseconds: 300));

    // 打开「本轮过程」抽屉(内嵌同一套时间轴):行走子代理路径,meta 显「准备中」而非「N 步」
    await tester.tap(find.byTooltip('全屏查看本轮过程'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('子代理 · scout'), findsOneWidget);
    expect(find.textContaining('准备中'), findsOneWidget);
    expect(find.textContaining('步'), findsNothing);

    Finder sheet() =>
        find.byWidgetPredicate((w) => w.runtimeType.toString() == '_RunSheet');
    Finder breathOf(IconData icon) => find.descendant(
      of: sheet(),
      matching: find.byWidgetPredicate(
        (w) =>
            w.runtimeType.toString() == '_Breath' &&
            (w as dynamic).icon == icon,
      ),
    );
    expect(
      find.descendant(of: sheet(), matching: find.byIcon(Icons.groups)),
      findsWidgets,
    );
    expect((tester.widget(breathOf(Icons.groups)) as dynamic).active, isTrue);
    // 计数 1:chip 不渲染 ×N,读屏语义「子代理 1 个」
    expect(
      find.descendant(
        of: sheet(),
        matching: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == '子代理 1 个,点按只看这类',
        ),
      ),
      findsOneWidget,
    );
  });
}
