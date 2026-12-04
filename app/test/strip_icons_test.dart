import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';

void main() {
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
    Finder strip() => find.ancestor(
      of: find.byIcon(Icons.expand_more),
      matching: find.byType(Material),
    ).first;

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
      find.descendant(of: strip(), matching: find.byType(FadeTransition)),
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
    Finder strip() => find.ancestor(
      of: find.byIcon(Icons.expand_more),
      matching: find.byType(Material),
    ).first;
    Finder breaths() =>
        find.descendant(of: strip(), matching: find.byType(FadeTransition));

    expect(find.text('思考中…'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.textContaining('字'), findsNothing);
    expect(find.byIcon(Icons.cloud_outlined), findsOneWidget); // 1 次请求
    expect(find.byIcon(Icons.build), findsOneWidget); // 所有工具一个 ⚧,工作态变实
    expect(find.byIcon(Icons.psychology_alt), findsOneWidget);
    // 正在工作的只有 write:它的图标是呼吸(FadeTransition),🧠/☁ 静止
    expect(breaths(), findsOneWidget);
    final breath = tester.widget<FadeTransition>(breaths());
    expect(
      ((breath.child as ScaleTransition).child as Icon).icon,
      Icons.build,
    );
  });

  testWidgets('单轮收敛:过程并进折叠条不再常驻,开合时间轴可回看', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    final u = UserMsg('q')..ts = 1000;
    c.items.add(u);
    // 纯思考轮(带 meta 出条;带工具的轮是旁白不挂气泡,另见旁白测试)
    final a = AssistantMsg()
      ..thinking = 'abc'
      ..thinkSegs = 1
      ..streaming = false
      ..ts = 3000
      ..text = '答';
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

  testWidgets('带工具的旁白轮不挂气泡,正文进时间轴兜底', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    final u = UserMsg('q')..ts = 1000;
    final a1 = AssistantMsg()
      ..text = '旁白'
      ..streaming = false
      ..ts = 3000;
    a1.tools.add(ToolItem(id: 'x', name: 'bash')..running = false);
    final a2 = AssistantMsg()
      ..text = '答'
      ..streaming = false
      ..ts = 5000;
    c.items
      ..add(u)
      ..add(a1)
      ..add(a2);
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

    // 旁白(带工具轮)不挂泡;答案(a2 无工具)照常
    expect(find.text('旁白'), findsNothing);
    expect(find.text('答'), findsOneWidget);

    // 开时间轴:旁白以折叠标签兜底,点开见正文
    u.runOpen = true;
    c.refresh();
    await tester.pumpAndSettle();
    expect(find.text('旁白'), findsNothing);
    expect(find.textContaining('回复 ·'), findsOneWidget); // a1 的折叠标签;末轮 a2 被 skip
    await tester.tap(find.textContaining('回复 ·'));
    await tester.pumpAndSettle();
    expect(find.text('旁白'), findsOneWidget);
  });

  testWidgets('干活时谁在工作谁的图标呼吸:思考→工具→回复,条高不变', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    final u = UserMsg('run')..ts = 1000;
    c.items.add(u);
    final a = AssistantMsg()
      ..thinking = '第一段'
      ..thinkSegs = 1 // 真实流式里首个 thinking delta 就会计段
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

    // 折叠条 = chevron 所在的 Material 面;呼吸中的图标 = FadeTransition.child
    Finder strip() => find.ancestor(
      of: find.byIcon(Icons.expand_more),
      matching: find.byType(Material),
    ).first;
    // 条内呼吸中的图标(FadeTransition 直接包着 Icon)
    Set<IconData?> breathing() => tester
        .widgetList<FadeTransition>(
          find.descendant(of: strip(), matching: find.byType(FadeTransition)),
        )
        .map((f) => (f.child as ScaleTransition).child)
        .whereType<Icon>()
        .map((i) => i.icon)
        .toSet();

    await pump();
    expect(find.text('思考中…'), findsNothing);
    expect(find.textContaining('字'), findsNothing); // 字数不随 delta 跳
    expect(find.byType(CircularProgressIndicator), findsNothing);
    // 思考中:☁ 已记 1 次(静止),🧠 呼吸;没正文 → 还没有 💬
    expect(find.byIcon(Icons.cloud_outlined), findsOneWidget);
    expect(find.byIcon(Icons.chat_bubble_outline), findsNothing);
    expect(breathing(), {Icons.psychology});

    // 思考变长:没有字数,呼吸归属不变
    a.thinking = '很长的思考' * 50;
    c.refresh();
    await tester.pump();
    expect(find.textContaining('字'), findsNothing);
    expect(breathing(), {Icons.psychology});

    // 工具开跑:🧠 结算静止,⌨ 呼吸
    a..thinkOpen = false;
    a.tools.add(ToolItem(id: 'b0', name: 'bash')..running = true);
    c.refresh();
    await tester.pump();
    expect(find.byIcon(Icons.build), findsOneWidget);
    expect(breathing(), {Icons.build});

    // 对齐:条里 chevron / 各 chip 图标 / 耗时文本 必须同顶(13px 行内亚像素差)
    final tops = <double>[];
    for (final w in tester.widgetList(
      find.descendant(of: strip(), matching: find.byType(Icon)),
    )) {
      tops.add(tester.getRect(find.byWidget(w)).top);
    }
    final textTop = tester.getRect(find.text('8s')).top;
    for (final t in tops) {
      expect((t - textTop).abs(), lessThanOrEqualTo(1.5));
    }
    final h = tester.getSize(strip()).height;

    // 工具跑完 → 回复中:新一轮(无工具=答案)流式,💬 出现并呼吸,⌨ 静止
    a.tools.first.running = false;
    final a2 = AssistantMsg()
      ..text = '答'
      ..streaming = true
      ..ts = 9000;
    c.items.add(a2);
    c.refresh();
    await tester.pump();
    expect(find.byIcon(Icons.chat_bubble), findsOneWidget);
    expect(breathing(), {Icons.chat_bubble});

    // 本轮收敛(答案出完):条的高度不变——没有胶囊消失带来的那一跳
    a2.streaming = false;
    c.refresh();
    await tester.pumpAndSettle();
    expect(breathing(), isEmpty); // 呼吸退场
    expect(find.text('8s'), findsOneWidget);
    expect(tester.getSize(strip()).height, h);
    expect(find.text('答'), findsOneWidget); // a2 无工具 → 照常挂气泡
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
    Finder strip() => find.ancestor(
      of: find.byIcon(Icons.expand_more),
      matching: find.byType(Material),
    ).first;
    // 条内呼吸中的图标(FadeTransition 直接包着 Icon)
    Set<IconData?> breathing() => tester
        .widgetList<FadeTransition>(
          find.descendant(of: strip(), matching: find.byType(FadeTransition)),
        )
        .map((f) => (f.child as ScaleTransition).child)
        .whereType<Icon>()
        .map((i) => i.icon)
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
    expect(breathing(), {Icons.cloud});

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
    expect(breathing(), {Icons.psychology});

    // 首条消息刚发出、一轮都没开始:只有 ☁ 的空条
    c.items
      ..clear()
      ..add(UserMsg('first')..ts = 1000);
    c.refresh();
    await tester.pump();
    expect(find.byIcon(Icons.expand_more), findsOneWidget);
    expect(find.byIcon(Icons.cloud), findsOneWidget);
    expect(breathing(), {Icons.cloud});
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
    Finder strip() => find.ancestor(
      of: find.byIcon(Icons.expand_more),
      matching: find.byType(Material),
    ).first;

    // 结构上没有 Wrap(换行已绝迹),走 FittedBox 超宽整体缩小
    expect(
      find.descendant(of: strip(), matching: find.byType(Wrap)),
      findsNothing,
    );
    expect(
      find.descendant(of: strip(), matching: find.byType(FittedBox)),
      findsOneWidget,
    );
    // 单行:所有 chip 图标同一顶线(缩放也按比例,顶线仍对齐)
    final tops = tester
        .widgetList<Icon>(find.descendant(of: strip(), matching: find.byType(Icon)))
        .map((i) => tester.getRect(find.byWidget(i)).top)
        .toList();
    expect(tops.length, greaterThan(4)); // ☁🧠曦✕💬+chevron 都在
    for (final t in tops) {
      expect((t - tops.first).abs(), lessThanOrEqualTo(1.0));
    }
  });
}
