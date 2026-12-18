import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_server.dart';

void main() {
  tearDown(resetTestEnv);
  // 临时诊断:记录所有 pop 的路由与时刻
  // 两轮收敛运行:轮0 思考+2 普通工具+中间文本,轮1 思考+子代理工具+最终答案
  // (答案气泡展示轮)→ 抽屉时间轴行数 = 4+2 = 6;耗时 = 17000-1000 = 16s
  (ChatController, UserMsg) buildItems() {
    final c = ChatController();
    addTearDown(c.dispose);
    final u = UserMsg('run')..ts = 1000;
    c.items.add(u);
    final a0 = AssistantMsg(ts: 9000)
      ..thinking = 'x' * 25
      ..thinkSegs = 2
      ..streaming = false
      ..text = '中间轮文本';
    a0.tools.addAll([
      ToolItem(id: 'b0', name: 'bash', title: 'ls')..running = false,
      ToolItem(id: 'r0', name: 'read')..running = false,
    ]);
    final a1 = AssistantMsg(ts: 17000)
      ..thinking = 'y' * 20
      ..thinkSegs = 1
      ..streaming = false
      ..text = '最终答案';
    final child = ToolItem(id: 's0', name: 'task');
    child.children.add(ChildRun(runId: 'cr0', agent: 'scout', task: '查一查'));
    a1.tools.add(child);
    c.items.addAll([a0, a1]);
    return (c, u);
  }

  testWidgets('S1:入口开抽屉;抽屉内筛选只作用抽屉,列表 runFilter/滚动不动', (tester) async {
    final (c, u) = buildItems();
    // 答案气泡有常驻动画(repeat),全程不能用 pumpAndSettle
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    double offset() => tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position
        .pixels;
    expect(offset(), 0.0);
    expect(u.runFilter, isNull);
    expect(u.runOpen, isFalse);

    // 入口(耗时披露符)常驻出现;点击开抽屉
    expect(find.byTooltip('全屏查看本轮过程'), findsOneWidget);
    await tester.tap(find.byTooltip('全屏查看本轮过程'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400)); // 弹层入场动画
    Finder sheet() =>
        find.byWidgetPredicate((w) => w.runtimeType.toString() == '_RunSheet');
    expect(sheet(), findsOneWidget);
    expect(find.text('本轮过程'), findsOneWidget);
    expect(find.text('6 行'), findsOneWidget);
    // 抽屉标题复用条的耗时逻辑:条尾注 + 抽屉标题各一份 16s
    expect(find.text('16s'), findsNWidgets(2));
    expect(
      find.byIcon(Icons.groups),
      findsNWidgets(3),
    ); // 条 chip + 抽屉 chip + 抽屉时间轴子代理行

    // 抽屉内点 👥:只筛抽屉;列表 runFilter/runOpen/滚动一概不动
    await tester.tap(
      find
          .ancestor(
            of: find.descendant(
              of: sheet(),
              matching: find.byIcon(Icons.groups),
            ),
            matching: find.byType(InkWell),
          )
          .first,
    );
    await tester.pump(const Duration(milliseconds: 300)); // chip 选中色过渡
    expect(u.runFilter, isNull);
    expect(u.runOpen, isFalse);
    expect(find.textContaining('仅显示'), findsOneWidget);
    expect(find.text('1 行'), findsOneWidget);
    expect(offset(), 0.0);

    // 「显示全部」清抽屉自己的筛选(不走 setRunFilter)
    await tester.tap(find.text('显示全部'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(u.runFilter, isNull);
    expect(find.text('6 行'), findsOneWidget);
    expect(find.textContaining('仅显示'), findsNothing);

    // ✕ 关闭:抽屉消失,列表位置原样
    await tester.tap(find.byTooltip('关闭'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400)); // 弹层退场动画
    expect(sheet(), findsNothing);
    expect(find.text('本轮过程'), findsNothing);
    expect(u.runFilter, isNull);
    expect(offset(), 0.0);
  });

  testWidgets('S2:流式中打开抽屉,新工具行实时出现,行数徽标跟着涨', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.busy = true;
    final u = UserMsg('q')..ts = 1000;
    c.items.add(u);
    final a = AssistantMsg(ts: 2000)
      ..thinking = 'abc'
      ..thinkSegs = 1;
    a.tools.add(ToolItem(id: 'x1', name: 'write')..running = true);
    c.items.add(a);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byTooltip('全屏查看本轮过程'), findsOneWidget);
    await tester.tap(find.byTooltip('全屏查看本轮过程'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('2 行'), findsOneWidget); // 思考行 + 工具行
    // 流式追加一个工具:ListenableBuilder 实时重绘,行数 2→3,新行标题出现
    a.tools.add(ToolItem(id: 'x2', name: 'bash', title: '工具2')..running = true);
    c.refresh();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('3 行'), findsOneWidget);
    expect(find.textContaining('工具2'), findsOneWidget);
  });

  testWidgets('S3:等待接口的空条(无 turns)不出入口', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.busy = true;
    c.items.add(UserMsg('q'));
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byTooltip('全屏查看本轮过程'), findsNothing);
    expect(find.byIcon(Icons.expand_more), findsOneWidget); // 条本体在
  });

  testWidgets('S4:入口在 FittedBox 外:窄屏 chips 先缩、入口不缩,条高不变', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(
      500,
      844,
    ); // chips(测试字宽约 207px)在 500 宽时不缩
    addTearDown(tester.view.reset);
    final (c, _) = buildItems();
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    double iconH(IconData i) => tester.getRect(find.byIcon(i)).height;
    double stripH() => tester
        .getRect(
          find
              .ancestor(
                of: find.byIcon(Icons.expand_more),
                matching: find.byType(Material),
              )
              .first,
        )
        .height;
    expect(iconH(Icons.cloud_outlined), 13.0); // 宽屏不缩(_Breath 静态 13px)
    expect(iconH(Icons.chevron_right), 16.0);
    final hWide = stripH();

    tester.view.physicalSize = const Size(
      240,
      844,
    ); // 减去入口后剩余宽 < chips 自然宽,挤出缩放
    await tester.pump();
    expect(iconH(Icons.cloud_outlined), lessThan(13.0)); // chips 等比缩小
    expect(iconH(Icons.chevron_right), 16.0); // 入口不缩
    expect(stripH(), hWide); // 条高不变
  });

  testWidgets('S5:抽屉开着时落新轮次行数实时涨;busy 翻 false 后活表停走', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.busy = true;
    final u = UserMsg('q')..ts = 1000;
    c.items.add(u);
    final a = AssistantMsg(ts: 2000)
      ..thinking = 'abc'
      ..thinkSegs = 1;
    c.items.add(a);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byTooltip('全屏查看本轮过程'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('1 行'), findsOneWidget); // 只有思考行

    // 抽屉开着时跑完一轮并落新轮:时间轴不得冻结在点击时刻的 turns
    final a2 = AssistantMsg(ts: 3000)
      ..thinking = 'def'
      ..thinkSegs = 1
      ..text = '新轮答案。';
    c.items.add(a2);
    c.refresh();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('3 行'), findsOneWidget); // 新轮的思考行+文本行进时间轴
    // busy 中:条尾注 + 抽屉标题各一份活表(_RunClock)
    expect(
      find.byWidgetPredicate((w) => w.runtimeType.toString() == '_RunClock'),
      findsNWidgets(2),
    );

    // busy 翻 false:活表换成静态耗时,末轮文本行归答案气泡
    c.busy = false;
    c.refresh();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.byWidgetPredicate((w) => w.runtimeType.toString() == '_RunClock'),
      findsNothing,
    );
    expect(find.text('2s'), findsNWidgets(2)); // 3000-1000=2s,条+抽屉各一份
    expect(find.text('2 行'), findsOneWidget); // 末轮文本行归气泡后剩 2 行
  });

  testWidgets('S6:入口热区高32/宽44;点入口开抽屉,条不原地展开', (tester) async {
    final (c, u) = buildItems();
    // 答案气泡有常驻动画(repeat),全程不能用 pumpAndSettle
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // 热区 = chips 行高(32)与 44 宽:文字/箭头小于热区,内容居中不撑视觉尺寸
    final entry = find.byTooltip('全屏查看本轮过程');
    final rect = tester.getRect(entry);
    expect(rect.height, greaterThanOrEqualTo(32));
    expect(rect.width, greaterThanOrEqualTo(44));

    // 点入口:开抽屉;条自己的开合态不动(runOpen 仍 false,chevron 不翻面)
    await tester.tap(entry);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400)); // 弹层入场动画
    expect(find.text('本轮过程'), findsOneWidget);
    expect(u.runOpen, isFalse);
    // 时间轴/子代理详情默认全收起,全屏只有条 chevron 一处 expand_less ——
    // 它不出现即条未被原地展开
    expect(find.byIcon(Icons.expand_less), findsNothing);
  });

  testWidgets('S7:live 中末轮已结束但工具在跑:☁ 不呼吸、请求数不 +1', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.busy = true;
    final u = UserMsg('q')..ts = 1000;
    c.items.add(u);
    final a = AssistantMsg(ts: 2000)
      ..streaming = false
      ..text = '先干着';
    a.tools.add(ToolItem(id: 't1', name: 'bash', title: 'ls')..running = true);
    c.items.add(a);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byTooltip('全屏查看本轮过程'));
    await tester.pump(const Duration(milliseconds: 400));

    Finder sheet() =>
        find.byWidgetPredicate((w) => w.runtimeType.toString() == '_RunSheet');
    // chip 呼吸 = _Breath.active(呼吸中图标变实,icon 恒为空心版)
    Finder breathOf(IconData icon) => find.descendant(
      of: sheet(),
      matching: find.byWidgetPredicate(
        (w) =>
            w.runtimeType.toString() == '_Breath' &&
            (w as dynamic).icon == icon,
      ),
    );
    // 工具在跑 = 不是等接口:呼吸源是 ⚒,☁ 静止
    expect(
      (tester.widget(breathOf(Icons.cloud_outlined)) as dynamic).active,
      isFalse,
    );
    expect(
      (tester.widget(breathOf(Icons.build_outlined)) as dynamic).active,
      isTrue,
    );
    // 请求数 = 已开始的轮数,等接口才 +1:1 轮只显示 ×1(不渲染 ×N)、语义「请求 1 个」
    expect(
      find.descendant(
        of: sheet(),
        matching: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == '请求 1 个,点按只看这类',
        ),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: sheet(), matching: find.text('×2')),
      findsNothing,
    );
  });

  testWidgets('S8:抽屉开着时切走会话(锚点消息被清)→ 不灰屏,抽屉自关', (tester) async {
    final (c, _) = buildItems();
    // 答案气泡有常驻动画(repeat),全程不能用 pumpAndSettle
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byTooltip('全屏查看本轮过程'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400)); // 弹层入场动画
    Finder sheet() =>
        find.byWidgetPredicate((w) => w.runtimeType.toString() == '_RunSheet');
    expect(sheet(), findsOneWidget);

    // 模拟小组件深链切会话:useSession → _clearTranscript 清空 items,
    // 抽屉锚定的 user 消息没了。api 非 null 才能过 link.attach;指向 9 端口
    // + flutter_test 的 400 mock,请求干净失败不挂真 socket;mock prefs
    // 供 restoreDraft 读(不挂 SharedPreferences 会 MissingPluginException)
    SharedPreferences.setMockInitialValues(const {});
    c.api = Api('http://127.0.0.1:9', 't');
    await c.useSession('s10', '另一个会话');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));

    expect(tester.takeException(), isNull);
    expect(sheet(), findsNothing);
    expect(find.text('本轮过程'), findsNothing);
  });

  testWidgets('S9:抽屉上压着别的路由时切会话不误弹;上面路由关掉后抽屉自关', (tester) async {
    final (c, _) = buildItems();
    // 答案气泡有常驻动画(repeat),全程不能用 pumpAndSettle
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byTooltip('全屏查看本轮过程'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400)); // 弹层入场动画
    // 不透明全屏页入座后,下面路由的 overlay entry 会被压进 overlay 的
    // 台下区(_Theater 只访问 skipCount 之上的孩子),默认 finder 看不见
    // 但路由还活着 —— 压顶阶段断言「存在」用 skipOffstage:false
    Finder sheetOff() => find.byWidgetPredicate(
      (w) => w.runtimeType.toString() == '_RunSheet',
      skipOffstage: false,
    );

    // 抽屉上再压一个全屏路由(模拟时间轴里代码块的全屏查看页)
    final ctx = tester.element(find.text('本轮过程'));
    Navigator.of(ctx).push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('代码全屏页')),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400)); // 页面入场动画
    expect(find.text('代码全屏页'), findsOneWidget);
    expect(sheetOff(), findsOneWidget);

    // 上面压着路由时切会话:锚点没了但本抽屉非 isCurrent,这次不关 ——
    // 不许误弹代码页,也不许在压着路由时 pop 自己。切换做法与 S8 同款
    SharedPreferences.setMockInitialValues(const {});
    c.api = Api('http://127.0.0.1:9', 't');
    await c.useSession('s11', '另一个会话');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    expect(find.text('代码全屏页'), findsOneWidget); // 没被误弹
    expect(sheetOff(), findsOneWidget); // 抽屉还活着,只是被盖住

    // 关掉上面的代码页:isCurrent 翻回 true 触发抽屉重建自关。pop 在帧
    // 末执行,退场动画下一帧才 tick(S8 同款经验),必要时再补一帧。
    // findsNothing 用 skipOffstage:false —— 台下残留也算没关干净
    Navigator.of(ctx).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('代码全屏页'), findsNothing);
    expect(sheetOff(), findsNothing);
    expect(find.text('本轮过程'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
