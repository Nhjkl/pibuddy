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

  testWidgets('折叠条动作 chips:图标代替文字,计数整齐排列', (tester) async {
    final c = buildItems();
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );

    // 头部:轮数+耗时(不再有"中间过程/思考/工具/失败"文字)
    expect(find.text('2轮 · 16s'), findsOneWidget);
    expect(find.textContaining('中间过程'), findsNothing);
    expect(find.textContaining('思考'), findsNothing);
    expect(find.textContaining('失败'), findsNothing);
    expect(find.textContaining('工具'), findsNothing);

    // 思考 chip:图标 + ×2(2msg×2段) + 50字
    expect(find.byIcon(Icons.psychology_alt), findsOneWidget);
    expect(find.text('×2'), findsNWidgets(2)); // 思考×2 与 bash×2
    expect(find.text('50字'), findsOneWidget);

    // 工具 chips:bash(terminal)×2 + read/edit 单次只显图标 + 失败
    expect(find.byIcon(Icons.terminal), findsOneWidget);
    expect(find.byIcon(Icons.description_outlined), findsOneWidget);
    expect(find.byIcon(Icons.edit_outlined), findsOneWidget);
    expect(find.byIcon(Icons.cancel_outlined), findsOneWidget);
    expect(find.text('×1'), findsOneWidget); // 失败恒显计数

    // 4 种以上工具时收进 +N
    expect(find.text('+1'), findsOneWidget);
  });

  testWidgets('单轮折叠条同样图标化,流式出 loading', (tester) async {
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

    // 有工具后不再"思考中…"文字,loading 挂条上;按完成态给计数;write → save 图标
    expect(find.text('思考中…'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byIcon(Icons.save_outlined), findsOneWidget);
    expect(find.byIcon(Icons.psychology_alt), findsOneWidget);
    expect(find.text('3字'), findsOneWidget);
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

    // 折叠条接管过程:'1轮 · 2s' 出现,chips 在条上;答案气泡仍在
    expect(find.textContaining('1轮'), findsOneWidget);
    expect(find.byIcon(Icons.psychology_alt), findsOneWidget);
    expect(find.text('3字'), findsOneWidget);
    expect(find.text('答'), findsOneWidget);
    // 元信息胶囊不再常驻:时间轴默认收起,思考正文不可见
    expect(find.text('abc'), findsNothing);

    // 点折叠条 → 时间轴展开(思考行标签);点标签 → 正文可见;收起 → 全部消失
    await tester.tap(find.textContaining('1轮'));
    await tester.pumpAndSettle();
    expect(find.text('思考 · 3字'), findsOneWidget);
    expect(find.text('abc'), findsNothing); // 正文仍收着
    await tester.tap(find.text('思考 · 3字'));
    await tester.pumpAndSettle();
    expect(find.text('abc'), findsOneWidget);
    await tester.tap(find.textContaining('1轮'));
    await tester.pumpAndSettle();
    expect(find.text('abc'), findsNothing);
    expect(find.text('思考 · 3字'), findsNothing);
  });

  testWidgets('干活时只有折叠条+气泡:思考中只出 loading,末轮不再单出胶囊', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    final u = UserMsg('run')..ts = 1000;
    c.items.add(u);
    final a = AssistantMsg()
      ..thinking = '第一段'
      ..thinkSegs = 1 // 真实流式里首个 thinking delta 就会计段
      ..thinkOpen = true
      ..streaming = true;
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

    await pump();
    Finder strip() => find.ancestor(
      of: find.textContaining('1轮'),
      matching: find.byType(Wrap),
    ).first;
    // 没有"思考中…"文字;loading 长在折叠条上(和"1轮"同一个 Wrap)
    expect(find.text('思考中…'), findsNothing);
    expect(
      find.descendant(of: strip(), matching: find.byType(CircularProgressIndicator)),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.psychology_alt), findsNothing); // 思考中的末轮不计 🧠 chip
    expect(find.textContaining('字'), findsNothing); // 字数不随 delta 跳

    // 思考变长:仍只有 loading,不出字数
    a.thinking = '很长的思考' * 50;
    c.refresh();
    await tester.pump();
    expect(find.text('思考中…'), findsNothing);
    expect(find.textContaining('字'), findsNothing);

    // 工具开跑:bash 计入 chips,思考结算成 🧠×1·N字,loading 仍在条上
    a..thinkOpen = false;
    a.tools.add(ToolItem(id: 'b0', name: 'bash')..running = true);
    c.refresh();
    await tester.pump();
    expect(find.text('思考中…'), findsNothing);
    expect(find.byIcon(Icons.terminal), findsOneWidget);
    expect(find.textContaining('字'), findsOneWidget);
    expect(find.descendant(of: strip(), matching: find.byType(CircularProgressIndicator)), findsOneWidget);

    // 对齐:折叠条里 chevron / loading / "N轮"文本 / 工具图标 的可见行必须同顶(13px 行),
    // 不能被 chip 底部的呼吸圆点槽顶偏——比对各自行内图标的 top
    final tops = <double>[];
    for (final w in tester.widgetList(
      find.descendant(of: strip(), matching: find.byType(Icon)),
    )) {
      tops.add(tester.getRect(find.byWidget(w)).top);
    }
    final textTop = tester.getRect(find.textContaining('1轮')).top;
    for (final t in tops) {
      expect((t - textTop).abs(), lessThanOrEqualTo(1.5)); // 字体行高与图标 13px 的亚像素差
    }
    // 行内只有一行时折叠条高度 = 行 13 + 槽 6 + 上下 padding,收敛后不变
    final h = tester.getSize(strip()).height;

    // 本轮收敛(答案出完):条的高度不变——没有胶囊消失带来的那一跳
    a..streaming = false..text = '答';
    a.tools.first.running = false;
    c.refresh();
    await tester.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing); // loading 退场
    expect(find.textContaining('1轮'), findsOneWidget);
    expect(tester.getSize(strip()).height, h);
    expect(find.text('答'), findsOneWidget);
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
}
