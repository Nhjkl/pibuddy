import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';

import 'support/fake_server.dart';

void main() {
  tearDown(resetTestEnv);
  // 构造一轮带思考+多工具(含失败/多计次)的运行
  ChatController buildItems() {
    final c = ChatController();
    addTearDown(c.dispose);
    final u = UserMsg('run')..ts = 1000;
    c.items.add(u);
    for (var i = 0; i < 2; i++) {
      final a = AssistantMsg()
        ..thinking = 'x' * 25
        ..thinkSegs = 2
        ..streaming = false
        ..ts = 1000 + (i + 1) * 8000;
      a.tools.addAll([
        ToolItem(id: 'b$i', name: 'bash', title: 'ls')..running = false,
        ToolItem(id: 'b${i}e', name: 'bash')..running = false,
        ToolItem(id: 'r$i', name: 'read')..running = false,
        ToolItem(id: 'e$i', name: 'edit')..running = false,
        if (i == 1) ...[
          ToolItem(id: 'f$i', name: 'rg')
            ..running = false
            ..isError = true,
          ToolItem(id: 'w$i', name: 'write')..running = false,
        ],
      ]);
      a.text = i == 0 ? '中间轮文本' : '最终答案';
      c.items.add(a);
    }
    return c;
  }

  testWidgets('折叠条动作 chips:生命周期顺序,次数全部记在 chip 上', (tester) async {
    final c = buildItems();
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    Finder strip() => find
        .ancestor(
          of: find.byIcon(Icons.expand_more),
          matching: find.byType(Material),
        )
        .first;

    // 尾部:仅耗时贴右;没有字数/分类/轮数文字
    expect(find.text('16s'), findsOneWidget);
    expect(find.textContaining('轮'), findsNothing);
    expect(find.textContaining('字'), findsNothing);
    expect(find.textContaining('中间过程'), findsNothing);
    expect(find.textContaining('思考'), findsNothing);
    expect(find.textContaining('失败'), findsNothing);

    // ☁ 请求 = 轮数(2 轮 = 2 次 API 调用);💬 回复 = 出过正文的轮数(2)
    expect(find.byIcon(Icons.cloud_outlined), findsOneWidget);
    expect(find.byIcon(Icons.chat_bubble_outline), findsOneWidget);
    // 🧠 思考段数 2msg×2段=4
    expect(find.byIcon(Icons.psychology_alt), findsOneWidget);
    expect(find.text('×4'), findsOneWidget);
    expect(find.text('×2'), findsNWidgets(2)); // ☁×2、💬×2
    expect(find.text('×1'), findsOneWidget); // 失败恒显计数

    // 工具不分类:bash/read/edit/rg/write 全算一个 ⚧×10;失败单独 ✕×1;没有 +N
    expect(find.byIcon(Icons.build_outlined), findsOneWidget);
    expect(find.text('×10'), findsOneWidget);
    expect(find.byIcon(Icons.cancel_outlined), findsOneWidget);
    expect(find.byIcon(Icons.terminal), findsNothing);
    expect(find.byIcon(Icons.description_outlined), findsNothing);
    expect(find.byIcon(Icons.save_outlined), findsNothing);
    expect(find.text('+1'), findsNothing);
    // 收敛态没有呼吸
    expect(
      find.descendant(of: strip(), matching: find.byType(Opacity)),
      findsNothing,
    );
  });

  testWidgets('单轮流式:工具在跑只有 ⚧ 呼吸,没有 loading/字数', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.items.add(UserMsg('q'));
    final a = AssistantMsg()
      ..thinking = 'abc'
      ..thinkSegs = 1
      ..streaming = true;
    a.tools.add(ToolItem(id: 'x', name: 'write')..running = true);
    c.items.add(a);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    Finder strip() => find
        .ancestor(
          of: find.byIcon(Icons.expand_more),
          matching: find.byType(Material),
        )
        .first;
    Finder breaths() => find.descendant(
      of: strip(),
      matching: find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_Breath',
      ),
    );

    expect(find.text('思考中…'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.textContaining('字'), findsNothing);
    expect(find.byIcon(Icons.cloud_outlined), findsOneWidget); // 1 次请求
    expect(find.byIcon(Icons.build), findsOneWidget); // 所有工具一个 ⚧,工作态变实
    expect(find.byIcon(Icons.psychology_alt), findsOneWidget);
    // 正在工作的只有 write:它的图标在弹跳(active _Breath:实心+弹跳压扁,已无 Opacity),🧠/☁ 静止
    final active = tester
        .widgetList(breaths())
        .where((w) => (w as dynamic).active == true)
        .toList();
    expect(active.length, 1);
    expect((active.single as dynamic).icon, Icons.build_outlined);
  });

  testWidgets('单轮收敛:过程并进折叠条不再常驻,开合时间轴可回看', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    final u = UserMsg('q')..ts = 1000;
    c.items.add(u);
    final a = AssistantMsg()
      ..thinking = 'abc'
      ..thinkSegs = 1
      ..streaming = false
      ..ts = 3000
      ..text = '答';
    a.tools.add(ToolItem(id: 'x', name: 'write')..running = false);
    c.items.add(a);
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
    await tester.pumpAndSettle();

    // 折叠条接管过程:☁1 次 🧠1 段 ⌨1 次 💬1 次 + 耗时;答案气泡仍在
    expect(find.text('2s'), findsOneWidget);
    expect(find.byIcon(Icons.cloud_outlined), findsOneWidget);
    expect(find.byIcon(Icons.psychology_alt), findsOneWidget);
    expect(find.byIcon(Icons.chat_bubble_outline), findsOneWidget);
    expect(find.textContaining('字'), findsNothing);
    expect(find.text('答'), findsOneWidget);
    // 元信息胶囊不再常驻:时间轴默认收起,思考正文不可见
    expect(find.text('abc'), findsNothing);

    // 点折叠条 → 时间轴展开(思考行标签);点标签 → 正文可见;收起 → 全部消失
    await tester.tap(find.byIcon(Icons.expand_more));
    await tester.pumpAndSettle();
    expect(find.text('思考 · 3字'), findsOneWidget);
    expect(find.text('abc'), findsNothing); // 正文仍收着
    await tester.tap(find.text('思考 · 3字'));
    await tester.pumpAndSettle();
    expect(find.text('abc'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.expand_less).first); // 时间轴上也有收起箭头
    await tester.pumpAndSettle();
    expect(find.text('abc'), findsNothing);
    expect(find.text('思考 · 3字'), findsNothing);
  });

  testWidgets('干活时谁在工作谁的图标呼吸:思考→工具→回复,条高不变', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    final u = UserMsg('run')..ts = 1000;
    c.items.add(u);
    final a = AssistantMsg()
      ..thinking = '第一段'
      ..thinkSegs =
          1 // 真实流式里首个 thinking delta 就会计段
      ..thinkOpen = true
      ..streaming = true
      ..ts = 9000;
    c.items.add(a);
    // 手机宽度:chips 不换行,对齐断言在同一行内才有意义
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    Future<void> pump() async {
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
      await tester.pump();
    }

    // 折叠条 = chevron 所在的 Material 面;弹跳中的图标 = active 的 _Breath
    Finder strip() => find
        .ancestor(
          of: find.byIcon(Icons.expand_more),
          matching: find.byType(Material),
        )
        .first;
    // 条内弹跳中的图标:工作中 _Breath active=true(实心+弹跳压扁,已无 Opacity),静止时裸 Icon
    Set<IconData?> breathing() => tester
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

    await pump();
    expect(find.text('思考中…'), findsNothing);
    expect(find.textContaining('字'), findsNothing); // 字数不随 delta 跳
    expect(find.byType(CircularProgressIndicator), findsNothing);
    // 思考中:☁ 已记 1 次(静止),🧠 呼吸;没正文 → 还没有 💬
    expect(find.byIcon(Icons.cloud_outlined), findsOneWidget);
    expect(find.byIcon(Icons.chat_bubble_outline), findsNothing);
    expect(breathing(), {Icons.psychology_alt});

    // 思考变长:没有字数,呼吸归属不变
    a.thinking = '很长的思考' * 50;
    c.refresh();
    await tester.pump();
    expect(find.textContaining('字'), findsNothing);
    expect(breathing(), {Icons.psychology_alt});

    // 工具开跑:🧠 结算静止,⌨ 呼吸
    a.thinkOpen = false;
    a.tools.add(ToolItem(id: 'b0', name: 'bash')..running = true);
    c.refresh();
    await tester.pump();
    expect(find.byIcon(Icons.build), findsOneWidget);
    expect(breathing(), {Icons.build_outlined});

    // 对齐:条里 chevron / 静止 chip 图标 / 耗时文本 必须同顶(13px 行内亚像素差);
    // 弹跳中的图标带动画位移(绘制层平移+压扁),不参与同顶校验
    // (active _Breath 渲染的是实心变体,按 widget 对象收集弹跳中的 Icon)
    final bouncingIcons = <Icon>{
      for (final b in tester.widgetList(
        find.descendant(
          of: strip(),
          matching: find.byWidgetPredicate(
            (w) =>
                w.runtimeType.toString() == '_Breath' &&
                (w as dynamic).active == true,
          ),
        ),
      ))
        tester.widget<Icon>(
          find
              .descendant(of: find.byWidget(b), matching: find.byType(Icon))
              .first,
        ),
    };
    final tops = <double>[];
    for (final w in tester.widgetList(
      find.descendant(of: strip(), matching: find.byType(Icon)),
    )) {
      if (bouncingIcons.contains(w)) continue;
      tops.add(tester.getRect(find.byWidget(w)).top);
    }
    final textTop = tester.getRect(find.text('8s')).top;
    for (final t in tops) {
      expect((t - textTop).abs(), lessThanOrEqualTo(1.5));
    }
    final h = tester.getSize(strip()).height;

    // 工具跑完 → 回复中:💬 出现并呼吸,⌨ 静止
    a.tools.first.running = false;
    a.text = '答';
    c.refresh();
    await tester.pump();
    expect(find.byIcon(Icons.chat_bubble), findsOneWidget);
    expect(breathing(), {Icons.chat_bubble_outline});

    // 本轮收敛(答案出完):条的高度不变——没有胶囊消失带来的那一跳
    a.streaming = false;
    c.refresh();
    await tester.pumpAndSettle();
    expect(breathing(), isEmpty); // 呼吸退场
    expect(find.text('8s'), findsOneWidget);
    expect(tester.getSize(strip()).height, h);
    expect(find.text('答'), findsOneWidget);
    expect(find.byIcon(Icons.cloud_outlined), findsOneWidget);
    expect(find.byIcon(Icons.chat_bubble_outline), findsOneWidget);
  });

  testWidgets('等接口:工具跑完到下一段思考之前 ☁ 呼吸,次数 +1;首轮未回也出条', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    final u = UserMsg('run')..ts = 1000;
    c.items.add(u);
    final a1 = AssistantMsg()
      ..thinking = 'x'
      ..thinkSegs = 1
      ..streaming = false
      ..ts = 3000;
    a1.tools.add(ToolItem(id: 'b0', name: 'bash')..running = false);
    c.items.add(a1);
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
    Finder strip() => find
        .ancestor(
          of: find.byIcon(Icons.expand_more),
          matching: find.byType(Material),
        )
        .first;
    // 条内弹跳中的图标:工作中 _Breath active=true(实心+弹跳压扁,已无 Opacity),静止时裸 Icon
    Set<IconData?> breathing() => tester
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

    // 不在跑:☁×1 静止,没有 💬(本轮没正文)
    await tester.pumpAndSettle();
    expect(find.text('×1'), findsNothing);
    expect(breathing(), isEmpty);

    // 任务在跑、末轮已结束、没工具在跑 = 等接口:☁×2 呼吸
    c.busy = true;
    c.refresh();
    await tester.pump();
    expect(find.text('×2'), findsOneWidget); // ☁×2(第 2 次请求已发出)
    expect(breathing(), {Icons.cloud_outlined});

    // 下一段思考到达:新轮开始,☁ 结算 ×2 静止,🧠 呼吸
    final a2 = AssistantMsg()
      ..thinking = 'y'
      ..thinkSegs = 1
      ..thinkOpen = true
      ..streaming = true
      ..ts = 6000;
    c.items.add(a2);
    c.refresh();
    await tester.pump();
    expect(find.text('×2'), findsNWidgets(2)); // ☁×2、🧠×2
    expect(breathing(), {Icons.psychology_alt});

    // 首条消息刚发出、一轮都没开始:只有 ☁ 的空条
    c.items
      ..clear()
      ..add(UserMsg('first')..ts = 1000);
    c.refresh();
    await tester.pump();
    expect(find.byIcon(Icons.expand_more), findsOneWidget);
    expect(find.byIcon(Icons.cloud), findsOneWidget);
    expect(breathing(), {Icons.cloud_outlined});
    expect(find.text('×1'), findsNothing);
    expect(find.textContaining('轮'), findsNothing); // 首轮未开始:没有尾部
  });

  testWidgets('时间轴工具节点用专属图标', (tester) async {
    final c = buildItems();
    final u = c.items.whereType<UserMsg>().first..runOpen = true;
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    await tester.pumpAndSettle();

    // 展开时间轴:bash 行节点是 terminal 图标,不再是通用 build 圆圈
    expect(find.byIcon(Icons.terminal), findsWidgets);
    expect(find.byIcon(Icons.build_circle_outlined), findsNothing);
    expect(u.runOpen, true);
  });

  testWidgets('窄屏 chips 单行不换行:FittedBox 兜底', (tester) async {
    final c = buildItems();
    // 手机宽度 + 多 chips(2轮×多工具+失败+双轮回复):不许折行
    tester.view.physicalSize = const Size(320, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    await tester.pumpAndSettle();
    Finder strip() => find
        .ancestor(
          of: find.byIcon(Icons.expand_more),
          matching: find.byType(Material),
        )
        .first;

    // 结构上没有 Wrap(换行已绝迹),走 FittedBox 超宽整体缩小
    expect(
      find.descendant(of: strip(), matching: find.byType(Wrap)),
      findsNothing,
    );
    expect(
      find.descendant(of: strip(), matching: find.byType(FittedBox)),
      findsOneWidget,
    );
    // 单行:所有 chip 图标同一顶线(缩放也按比例,顶线仍对齐);
    // 入口在 FittedBox 外、不随 chips 缩放(窄屏故意不缩),不参与顶线断言
    final tops = tester
        .widgetList<Icon>(
          find.descendant(of: strip(), matching: find.byType(Icon)),
        )
        .where((i) => i.icon != Icons.chevron_right)
        .map((i) => tester.getRect(find.byWidget(i)).top)
        .toList();
    expect(tops.length, greaterThan(4)); // ☁🧠曦✕💬+chevron 都在
    for (final t in tops) {
      expect((t - tops.first).abs(), lessThanOrEqualTo(1.0));
    }
    expect(
      tester.getRect(find.byIcon(Icons.chevron_right)).height,
      16.0,
    ); // 入口不缩
  });

  // 轮内插话:时间轴内展示(✋ 节点+文本卡),不再是右侧用户气泡;
  // 其后第一条有字回复改用「插话的回答」行头
  testWidgets('轮内插话进时间轴:插话行+文本卡,后续回复变「插话的回答」', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    final u = UserMsg('run')
      ..ts = 1000
      ..runOpen = true;
    c.items.add(u);
    final a0 = AssistantMsg()
      ..thinking = 'x' * 25
      ..thinkSegs = 1
      ..streaming = false
      ..ts = 3000
      ..text = '第一段回复';
    c.items.add(a0);
    final steer = UserMsg('进度?')
      ..ts = 5000
      ..steered = true
      ..echoed = true;
    c.items.add(steer);
    final a1 = AssistantMsg()
      ..thinking = 'y' * 25
      ..thinkSegs = 1
      ..streaming = false
      ..ts = 7000
      ..text = '插话的答复内容';
    c.items.add(a1);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    await tester.pumpAndSettle();

    // 插话行 + 文本卡全文;没有把它当普通用户消息出的右侧气泡。
    // ✋×3:折叠条 chip + 插话行与「插话的回答」行同款节点
    expect(find.text('插话'), findsOneWidget);
    expect(find.text('进度?'), findsOneWidget);
    expect(find.byIcon(Icons.front_hand_outlined), findsNWidgets(3));
    expect(find.text('待送达'), findsNothing); // 已回显,不带待送达 tag
    // 第一轮回复还是普通「回复」行头,插话后的首轮是「插话的回答」
    expect(find.text('回复 · 5字'), findsOneWidget);
    expect(find.text('插话的回答'), findsOneWidget);
    expect(u.runOpen, true);
  });

  testWidgets('未回显的插话:行头跟「待送达」tag', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.items.add(
      UserMsg('run')
        ..ts = 1000
        ..runOpen = true,
    );
    c.items.add(
      AssistantMsg()
        ..thinking = 'x' * 25
        ..thinkSegs = 1
        ..streaming = false
        ..ts = 3000
        ..text = '第一段回复',
    );
    c.items.add(
      UserMsg('进度?')
        ..ts = 5000
        ..steered = true
        ..echoed = false,
    );
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    await tester.pumpAndSettle();

    expect(find.text('插话'), findsOneWidget);
    expect(find.text('待送达'), findsOneWidget);
  });

  testWidgets('空闲时插话(前面没有轮):降级成普通用户气泡,不进时间轴', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.items.add(
      UserMsg('进度?')
        ..ts = 1000
        ..steered = true,
    );
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    await tester.pumpAndSettle();

    // 气泡保留(tag 三态仍用「插话·待送达」,与时间戳拼在同一个 Text 里),不出时间轴插话行
    expect(find.text('进度?'), findsOneWidget);
    expect(find.textContaining('插话·待送达'), findsOneWidget);
    expect(find.text('插话'), findsNothing);
  });

  // 预扫 seenTurns 须与主循环 run 严格镜像:普通消息后(run 已清空)的空闲
  // 降级插话是普通发送,仍算末尾用户消息;否则 busy 时等接口折叠条归属错位
  // (条挂在上一条消息的 flush 点,waiting 要求 identical(curUser, lastUser))
  testWidgets('普通轮之后空闲降级的插话:仍算末尾用户消息,busy 时出等接口条', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.items.add(UserMsg('run')..ts = 1000);
    c.items.add(
      AssistantMsg()
        ..thinking = 'x' * 25
        ..thinkSegs = 1
        ..streaming = false
        ..ts = 3000
        ..text = '第一段回复',
    );
    c.items.add(UserMsg('再跑')..ts = 5000);
    c.items.add(
      UserMsg('进度?')
        ..ts = 6000
        ..steered = true,
    );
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
    await tester.pumpAndSettle();

    // 空闲:降级成普通用户气泡(带插话 tag),不出时间轴插话行;
    // 只有前一轮的折叠条(1 个 chevron),没有等接口条
    expect(find.text('进度?'), findsOneWidget);
    expect(find.textContaining('插话·待送达'), findsOneWidget);
    expect(find.text('插话'), findsNothing);
    expect(find.byIcon(Icons.expand_more), findsOneWidget);

    // busy:它是「当前任务」,run 为空且末尾消息归属正确 → 等接口折叠条出现
    // (第 2 个 chevron);waiting 条挂它这一轮,必须在「进度?」气泡之后——
    // 归属错位时条会提前到上一条消息的 flush 点(气泡之前)
    c.busy = true;
    c.refresh();
    await tester.pump();
    expect(find.byIcon(Icons.expand_more), findsNWidgets(2));
    final lastChevY = tester.getTopLeft(find.byIcon(Icons.expand_more).last).dy;
    final bubbleTop = tester.getTopLeft(find.text('进度?')).dy;
    expect(lastChevY, greaterThan(bubbleTop));
  });
}
