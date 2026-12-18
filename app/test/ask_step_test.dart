import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/scroll_pin.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';

import 'support/fake_server.dart';

/// 决策步骤(ask_user)收进折叠状态:
/// 折叠条独立 ❓ 分岔 chip(与工具分开计数,挂起中由它呼吸);
/// 时间轴专属问答行(问题+选项胶囊选中高亮/自定义回答/取消灰态/挂起转圈)。
void main() {
  tearDown(resetTestEnv);
  ToolItem askTool({
    bool running = false,
    String result = '',
    String preview = '{"question":"部署到哪个环境?","options":["staging","production"],"hint":"选错要回滚"}',
  }) => ToolItem(id: 'ask0', name: 'ask_user', preview: preview)
    ..running = running
    ..result = result;

  ChatController build({
    required List<ToolItem> tools,
    bool open = false,
    String text = '',
  }) {
    final c = ChatController();
    addTearDown(c.dispose);
    final u = UserMsg('run')
      ..ts = 1000
      ..runOpen = open;
    c.items.add(u);
    final a = AssistantMsg()
      ..streaming = false
      ..ts = 3000
      ..text = text;
    a.tools.addAll(tools);
    c.items.add(a);
    c.scroll.strips[u] ??= RunStripAnchor();
    return c;
  }

  Future<ChatController> pump(
    WidgetTester tester,
    ChatController c, {
    bool settle = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: c,
            builder: (_, _) => TranscriptView(c),
          ),
        ),
      ),
    );
    // running 工具带呼吸/spinner 无限动画,pumpAndSettle 永不收敛,只能泵帧
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump();
    }
    return c;
  }

  Finder strip() => find
      .ancestor(
        of: find.byIcon(Icons.expand_more),
        matching: find.byType(Material),
      )
      .first;

  Set<IconData?> breathing(WidgetTester tester) => tester
      .widgetList(
        find.descendant(
          of: strip(),
          matching: find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == '_Breath',
          ),
        ),
      )
      .where((w) => (w as dynamic).active == true)
      .map((w) => (w as dynamic).icon as IconData)
      .toSet();

  testWidgets('折叠条:决策独立 ❓ chip 计数,不混进工具 ×N;挂起中 ❓ 呼吸', (tester) async {
    final c = await pump(
      tester,
      build(
        tools: [
          ToolItem(id: 'b0', name: 'bash', title: 'ls')..running = false,
          ToolItem(id: 'b1', name: 'bash', title: 'pwd')..running = false,
          askTool(running: false, result: '用户选择了：staging'),
          askTool(running: true),
        ],
      ),
      settle: false,
    );

    // ⚧×2 只算 bash;❓(alt_route)×2 独立计数(单次 count=1 不显示,两条才见 ×N)
    expect(find.byIcon(Icons.alt_route), findsOneWidget);
    expect(find.text('×2'), findsNWidgets(2)); // ⚧×2、❓×2
    expect(find.text('×1'), findsNothing);
    expect(breathing(tester), {Icons.alt_route}); // 挂起:❓ 呼吸,⛧ 静止
    expect(find.text('部署到哪个环境?'), findsNothing); // 收着,不泄漏到条上

    // 答完:❓ 结算静止,呼吸退场
    c.items.whereType<AssistantMsg>().first.tools.last
      ..running = false
      ..result = '用户选择了：staging';
    c.refresh();
    await tester.pump();
    await tester.pump();
    expect(breathing(tester), isEmpty);
  });

  testWidgets('时间轴问答行:已答=问题+选项胶囊,选中高亮带勾,其余灰化', (tester) async {
    await pump(
      tester,
      build(
        open: true,
        tools: [askTool(result: '用户选择了：staging')],
        text: '已部署',
      ),
    );

    expect(find.text('部署到哪个环境?'), findsOneWidget);
    expect(find.text('选错要回滚'), findsOneWidget); // hint
    expect(find.text('staging'), findsOneWidget);
    expect(find.text('production'), findsOneWidget);
    expect(find.text('已部署'), findsOneWidget); // 答案气泡不受影响
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('已取消'), findsNothing);
    // 选中胶囊带勾:时间轴里 ask 行的 status check + 选中胶囊 check 共 2 处
    expect(find.byIcon(Icons.check), findsNWidgets(2));
    // 选中样式 = thinkingBg 浅底;未选 = 无底色线框。
    // 胶囊容器 = Wrap 内、勾/文字的最近 Container(时间轴外层容器的底色不参与)
    Container pillOf(Finder inner) => tester.widget<Container>(
      find
          .ancestor(
            of: inner,
            matching: find.descendant(
              of: find.byType(Wrap),
              matching: find.byType(Container),
            ),
          )
          .first,
    );
    final chosenFill =
        (pillOf(find.byIcon(Icons.check).last).decoration as BoxDecoration)
            .color;
    final mutedFill =
        (pillOf(find.text('production')).decoration as BoxDecoration).color;
    expect(chosenFill, isNotNull); // staging 选中:浅底
    expect(mutedFill, isNull); // production 未选:透明线框
  });

  testWidgets('时间轴问答行:自定义回答(不在 options)单独出选中胶囊', (tester) async {
    await pump(
      tester,
      build(open: true, tools: [askTool(result: '用户选择了：先跑测试再说')]),
    );
    expect(find.text('先跑测试再说'), findsOneWidget);
    expect(find.text('staging'), findsOneWidget);
  });

  testWidgets('时间轴问答行:取消=灰态+已取消;挂起=转圈+线框胶囊', (tester) async {
    final c = await pump(
      tester,
      build(
        open: true,
        tools: [
          askTool(result: '用户取消了这次选择，没有给出答案。'),
          askTool(running: true),
        ],
      ),
      settle: false,
    );
    expect(find.text('已取消'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    // 挂起那题的问题也直接可见(时间轴展开态)
    expect(find.text('部署到哪个环境?'), findsNWidgets(2));

    // 挂起 → 答完:转圈变勾
    c.items.whereType<AssistantMsg>().first.tools.last
      ..running = false
      ..result = '用户选择了：production';
    c.refresh();
    await tester.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('时间轴问答行:挂起中推荐项线框高亮(无勾);自动应答=「自动」小标+推荐项选中', (tester) async {
    const rec =
        '{"question":"部署到哪个环境?","options":["staging","production"],"recommended":1}';
    final c = await pump(
      tester,
      build(open: true, tools: [askTool(running: true, preview: rec)]),
      settle: false,
    );
    // 挂起:推荐项 production 线框高亮但没勾(免得像已选);staging 普通线框
    BoxDecoration pillOf(String label) =>
        (tester
                .widget<Container>(
                  find
                      .ancestor(
                        of: find.text(label),
                        matching: find.descendant(
                          of: find.byType(Wrap),
                          matching: find.byType(Container),
                        ),
                      )
                      .first,
                )
                .decoration
            as BoxDecoration);
    expect(
      (pillOf('production').border as Border).top.color,
      isNot((pillOf('staging').border as Border).top.color),
    );
    expect(find.byIcon(Icons.check), findsNothing);
    expect(find.text('自动'), findsNothing);

    // 到点服务端自动应答:「自动」小标代替勾;推荐项选中带勾,其余灰化
    c.items.whereType<AssistantMsg>().first.tools.first
      ..running = false
      ..result = '用户未操作，已按推荐自动选择：production。这是用户没有及时回应时的默认选择，按它继续并说明这一假设。';
    c.refresh();
    await tester.pumpAndSettle();
    expect(find.text('自动'), findsOneWidget);
    expect(find.text('已取消'), findsNothing);
    expect(find.byIcon(Icons.check), findsOneWidget); // 只有选中胶囊的勾
    expect(pillOf('production').color, isNotNull);
    expect(pillOf('staging').color, isNull);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('时间轴问答行:长选项(40 字)胶囊换行不溢出', (tester) async {
    final long = '新建表双写切换，改动量最大但可以随时回滚到旧表不影响线上流量，需要一天工作量';
    await pump(
      tester,
      build(
        open: true,
        tools: [
          askTool(
            running: true,
            preview: '{"question":"迁移方案选哪个?","options":["$long","$long"]}',
          ),
        ],
      ),
      settle: false,
    );
    expect(find.text(long), findsNWidgets(2));
    expect(tester.takeException(), isNull); // 无 RenderFlex/溢出异常
  });

  testWidgets('preview 解析失败回退:无选项也出标题行,不崩', (tester) async {
    await pump(
      tester,
      build(
        open: true,
        tools: [
          ToolItem(id: 'ask1', name: 'ask_user', title: 'ask_user')
            ..running = false
            ..result = '用户选择了：staging',
        ],
      ),
    );
    expect(find.text('ask_user'), findsOneWidget); // title 兑底
    expect(find.text('staging'), findsOneWidget); // 自定义答案胶囊照出
  });

  test('AskStep.of:解析/回退/终态判定', () {
    // 非 ask_user → null(回退普通工具行)
    expect(AskStep.of(ToolItem(id: 'x', name: 'bash', title: 'ls')), isNull);

    final ok = AskStep.of(askTool(result: '用户选择了：staging'));
    expect(ok!.question, '部署到哪个环境?');
    expect(ok.options, ['staging', 'production']);
    expect(ok.hint, '选错要回滚');
    expect(ok.answer, 'staging');
    expect(ok.cancelled, isFalse);
    expect(ok.pending, isFalse);

    // 自定义回答
    expect(AskStep.of(askTool(result: '用户选择了：都行'))!.answer, '都行');
    // 取消 / 中止
    expect(AskStep.of(askTool(result: '用户取消了这次选择，没有给出答案。'))!.cancelled, isTrue);
    expect(
      AskStep.of(askTool(result: 'ask_user cancelled: aborted'))!.cancelled,
      isTrue,
    );
    // 挂起
    expect(AskStep.of(askTool(running: true))!.pending, isTrue);
    // 自动应答(倒计时到点按推荐项):answer 取推荐项,auto 标记;recommended 从 preview 解析
    final auto = AskStep.of(
      askTool(
        preview: '{"question":"q","options":["a","b"],"recommended":1}',
        result: '用户未操作，已按推荐自动选择：b',
      ),
    )!;
    expect(auto.answer, 'b');
    expect(auto.auto, isTrue);
    expect(auto.cancelled, isFalse);
    expect(ok.auto, isFalse);
    final pending = AskStep.of(
      askTool(
        running: true,
        preview: '{"question":"q","options":["a","b"],"recommended":1}',
      ),
    )!;
    expect(pending.recommended, 1);
    expect(
      AskStep.of(askTool(running: true))!.recommended,
      -1,
    ); // 没给 recommended:不标
    final oob = AskStep.of(
      askTool(
        running: true,
        preview: '{"question":"q","options":["a"],"recommended":3}',
      ),
    )!;
    expect(oob.recommended, -1); // 越界:不标
    // 无结果且未跑(历史截断):按未答收场
    expect(AskStep.of(askTool())!.cancelled, isTrue);
    // preview 坏 JSON:标题回退,不抛
    final bad = AskStep.of(
      ToolItem(id: 'a', name: 'ask_user', preview: '{oops'),
    );
    expect(bad, isNotNull);
    expect(bad!.question, '决策询问');
    // 未知结果文案:整段当答案
    expect(AskStep.of(askTool(result: '未来格式:xxx'))!.answer, '未来格式:xxx');
  });
}
