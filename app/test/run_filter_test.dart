import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart'; // SemanticsAction/SemanticsFlag(3.50 起不经 material 导出)
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';
import 'package:pibuddy_app/widgets/code_block.dart'; // CodeBlockView(独立库,bubbles.dart 未 re-export)

import 'support/fake_server.dart';

void main() {
  tearDown(resetTestEnv);
  // 3 轮运行,类别全覆盖:思考/普通工具/子代理(children 非空)/失败(isError)/
  // 图片(imgs=1)/文本。子代理行同时属 tool+child,失败行同时属 tool+fail——
  // 筛选按集合包含判断,正好验证重叠类
  ChatController buildItems() {
    final c = ChatController();
    addTearDown(c.dispose);
    final u = UserMsg('run')..ts = 1000;
    c.items.add(u);
    // 第 1 轮:思考 + 普通工具 + 子代理 + 文本
    final a1 = AssistantMsg()
      ..thinking = 'x' * 25
      ..thinkSegs = 1
      ..streaming = false
      ..ts = 2000;
    a1.tools.addAll([
      ToolItem(id: 'b1', name: 'bash', title: '列目录')
        ..running = false
        ..preview = 'ls -la',
      ToolItem(id: 'c1', name: 'task', title: '派子代理')
        ..running = false
        ..children.add(
          ChildRun(runId: 'r1', agent: 'explore', task: '查东西')
            ..status = 'completed',
        ),
    ]);
    a1.text = '第一轮答';
    c.items.add(a1);
    // 第 2 轮:普通工具 + 失败 + 图片 + 文本
    final a2 = AssistantMsg()
      ..streaming = false
      ..ts = 4000;
    a2.tools.addAll([
      ToolItem(id: 'r2', name: 'read', title: '读文件')..running = false,
      ToolItem(id: 'f2', name: 'rg', title: '搜索失败')
        ..running = false
        ..isError = true,
      ToolItem(id: 'i2', name: 'write', title: '出图')..running = false,
    ]);
    a2.tools.last.imgs = 1;
    a2.text = '第二轮答';
    c.items.add(a2);
    // 第 3 轮:只有文本
    c.items.add(
      AssistantMsg()
        ..streaming = false
        ..ts = 6000
        ..text = '最终答案',
    );
    return c;
  }

  Future<void> pump(WidgetTester tester, ChatController c) async {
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
  }

  // 点折叠条上的类别 chip:chip 的 InkWell 是图标最近的祖先 InkWell(整条开合的
  // InkWell 在更外层),tap 中心点命中内层 chip
  Future<void> tapChip(WidgetTester tester, IconData icon) async {
    await tester.tap(
      find
          .ancestor(of: find.byIcon(icon), matching: find.byType(InkWell))
          .first,
      warnIfMissed: false,
    );
    await tester.pumpAndSettle();
  }

  // 点折叠条的 chevron(展开时是 expand_less,收起时是 expand_more):
  // ☁ 只在折叠条上,用它锁定条的 Material 面再找 chevron(时间轴 fold bar 用同名图标,不能直接 find)
  Future<void> tapChevron(WidgetTester tester) async {
    await tester.tap(
      find
          .descendant(
            of: find
                .ancestor(
                  of: find.byIcon(Icons.cloud_outlined),
                  matching: find.byType(Material),
                )
                .first,
            matching: find.byWidgetPredicate(
              (w) =>
                  w is Icon &&
                  (w.icon == Icons.expand_more || w.icon == Icons.expand_less),
            ),
          )
          .first,
      warnIfMissed: false,
    );
    await tester.pumpAndSettle();
  }

  Finder phaseRow() => find.descendant(
    of: find
        .ancestor(
          of: find.byIcon(Icons.cloud_outlined),
          matching: find.byType(Material),
        )
        .first,
    matching: find.byWidgetPredicate(
      (w) => w.runtimeType.toString() == '_PhaseRow',
    ),
  );

  testWidgets('收起点 👥:展开且只显示子代理行,出筛选条与轮次胶囊', (tester) async {
    final c = buildItems();
    final u = c.items.whereType<UserMsg>().first;
    await pump(tester, c);
    expect(u.runOpen, false);

    await tapChip(tester, Icons.groups);
    expect(u.runOpen, true);
    expect(u.runFilter, 'child');
    // 只渲染子代理行,普通工具/思考/回复行都不出现
    expect(find.text('子代理 · explore'), findsOneWidget);
    expect(find.textContaining('列目录'), findsNothing);
    expect(find.textContaining('读文件'), findsNothing);
    expect(find.textContaining('思考'), findsNothing);
    expect(find.textContaining('回复 ·'), findsNothing);
    // 面板顶部筛选条 + 行头轮次胶囊(状态图标左侧;子代理行在第 1 轮)
    expect(find.textContaining('仅显示', findRichText: true), findsOneWidget);
    expect(find.text('显示全部'), findsOneWidget);
    expect(find.text('第 1 轮'), findsOneWidget);
  });

  testWidgets('「显示全部」清筛选;chevron 收起再展开不带筛选', (tester) async {
    final c = buildItems();
    final u = c.items.whereType<UserMsg>().first;
    await pump(tester, c);

    await tapChip(tester, Icons.groups);
    expect(u.runFilter, 'child');
    await tester.tap(find.text('显示全部'));
    await tester.pumpAndSettle();
    expect(u.runFilter, null);
    expect(find.textContaining('列目录'), findsOneWidget); // 全部行回来
    expect(find.textContaining('仅显示', findRichText: true), findsNothing);
    expect(find.text('第 1 轮'), findsNothing); // 非筛选模式没有轮次胶囊

    // 点 chevron 收起(筛选已清),再点展开仍是全部行
    await tapChevron(tester);
    expect(u.runOpen, false);
    expect(u.runFilter, null);
    await tapChevron(tester);
    await tester.pumpAndSettle();
    expect(u.runOpen, true);
    expect(u.runFilter, null);
    expect(find.textContaining('仅显示', findRichText: true), findsNothing);
  });

  testWidgets('收起点 ✕:只显示失败行(第 2 轮)', (tester) async {
    final c = buildItems();
    final u = c.items.whereType<UserMsg>().first;
    await pump(tester, c);

    await tapChip(tester, Icons.cancel_outlined);
    expect(u.runOpen, true);
    expect(u.runFilter, 'fail');
    expect(find.textContaining('rg · 搜索失败'), findsOneWidget);
    expect(find.textContaining('列目录'), findsNothing);
    expect(find.textContaining('读文件'), findsNothing);
    expect(find.text('子代理 · explore'), findsNothing);
    expect(find.text('第 2 轮'), findsOneWidget);
  });

  testWidgets('再点同一 chip 清除筛选;点另一 chip 切换筛选', (tester) async {
    final c = buildItems();
    final u = c.items.whereType<UserMsg>().first;
    await pump(tester, c);

    await tapChip(tester, Icons.groups);
    expect(u.runFilter, 'child');
    await tapChip(tester, Icons.groups); // 同一个 chip:清除
    expect(u.runFilter, null);
    expect(find.textContaining('列目录'), findsOneWidget);
    expect(find.textContaining('仅显示', findRichText: true), findsNothing);

    await tapChip(tester, Icons.psychology_alt); // 换 chip:切换筛选
    expect(u.runFilter, 'think');
    // '思考'在筛选条 rich text 里也出现,这里断言时间轴的思考行标签
    expect(find.textContaining('思考 ·'), findsOneWidget);
    expect(find.textContaining('列目录'), findsNothing);
    expect(find.text('第 1 轮'), findsOneWidget); // 思考行在第 1 轮
  });

  testWidgets('T5 chip 上方热区:点 chip 上缘外命中 chip,不穿透成整条开合', (tester) async {
    final c = buildItems();
    final u = c.items.whereType<UserMsg>().first;
    await pump(tester, c);

    final rect = tester.getRect(
      find
          .ancestor(
            of: find.byIcon(Icons.groups),
            matching: find.byType(InkWell),
          )
          .first,
    );
    // chips 行上下各留 8px:点这个区曾穿透到外层条 InkWell 收起清筛选,
    // 现在应命中最近的 chip(展开 + 筛选)
    await tester.tapAt(Offset(rect.center.dx, rect.top - 6));
    await tester.pumpAndSettle();
    expect(u.runOpen, true);
    expect(u.runFilter, 'child');
  });

  testWidgets('T6 chip 间隙死区:点 ☁ 与 🧠 之间命中最近 chip,不穿透', (tester) async {
    final c = buildItems();
    final u = c.items.whereType<UserMsg>().first;
    await pump(tester, c);

    final cloud = tester.getRect(
      find
          .ancestor(
            of: find.byIcon(Icons.cloud_outlined),
            matching: find.byType(InkWell),
          )
          .first,
    );
    final brain = tester.getRect(
      find
          .ancestor(
            of: find.byIcon(Icons.psychology_alt),
            matching: find.byType(InkWell),
          )
          .first,
    );
    // 两胶囊之间的中点(左右各 2px 内边距 + 2px gap):曾穿透收起,
    // 现在应命中水平距离最近的 chip(同距取先者,这里严格中点 → ☁)
    await tester.tapAt(Offset((cloud.right + brain.left) / 2, cloud.center.dy));
    await tester.pumpAndSettle();
    expect(u.runOpen, true);
    expect(u.runFilter, anyOf('req', 'think'));
  });

  testWidgets('T7 读屏语义:条节点带 tap 动作,chip 是带 tap 的按钮', (tester) async {
    final c = buildItems();
    // 框架在测试体结束时校验句柄已释放(teardown 晚于校验),必须在体内显式 dispose
    final h = tester.ensureSemantics();
    await pump(tester, c);

    // 条节点:外层 InkWell 的 onTap 与条 label 合并在同一节点(explicitChildNodes
    // 会把 onTap 拆成无 label 的独立节点,条丢失 tap 动作)
    final strip = tester.getSemantics(find.bySemanticsLabel(RegExp('点按展开')));
    expect(strip.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    // chip 节点:自带 tap + 按钮 flag
    final chip = tester.getSemantics(find.bySemanticsLabel(RegExp('子代理 1 个')));
    expect(chip.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    expect(chip.getSemanticsData().hasFlag(SemanticsFlag.isButton), isTrue);
    h.dispose();
  });

  testWidgets('T8 💬 筛选含收起时跳过的末轮文本行;非筛选视图仍跳过', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    final u = UserMsg('run')..ts = 1000;
    c.items.add(u);
    // 单轮已收敛:1 工具 + 末轮文本(答案气泡展示,非筛选时间轴不铺)
    final a = AssistantMsg()
      ..streaming = false
      ..ts = 2000
      ..text = '最终答案';
    a.tools.add(
      ToolItem(id: 't1', name: 'bash', title: '列目录')..running = false,
    );
    c.items.add(a);
    await pump(tester, c);

    // 点 💬:计数 1,末轮文本行必须真的在时间轴里(带轮次胶囊),
    // 不能出现「还没有这类内容」
    await tapChip(tester, Icons.chat_bubble_outline);
    expect(u.runOpen, true);
    expect(u.runFilter, 'reply');
    expect(find.textContaining('回复 ·'), findsOneWidget);
    expect(find.text('第 1 轮'), findsOneWidget);
    expect(find.text('还没有这类内容'), findsNothing);

    // chevron 收起再展开:无筛选,skipLastText 行为不变(末轮文本行不铺)
    await tapChevron(tester);
    expect(u.runOpen, false);
    expect(u.runFilter, null);
    await tapChevron(tester);
    await tester.pumpAndSettle();
    expect(u.runOpen, true);
    expect(u.runFilter, null);
    expect(find.textContaining('回复 ·'), findsNothing);
  });

  testWidgets('T9 chevron 收起即清筛选:再展开是全部行', (tester) async {
    final c = buildItems();
    final u = c.items.whereType<UserMsg>().first;
    await pump(tester, c);

    await tapChip(tester, Icons.groups);
    expect(u.runFilter, 'child');
    // 带筛选收起:开合状态与筛选一起清
    await tapChevron(tester);
    expect(u.runOpen, false);
    expect(u.runFilter, null);
    // 再展开:无筛选,全部行回来(普通工具行可见),无筛选条与轮次胶囊
    await tapChevron(tester);
    await tester.pumpAndSettle();
    expect(u.runOpen, true);
    expect(u.runFilter, null);
    expect(find.textContaining('列目录'), findsOneWidget);
    expect(find.textContaining('读文件'), findsOneWidget);
    expect(find.textContaining('仅显示', findRichText: true), findsNothing);
    expect(find.text('第 1 轮'), findsNothing);
  });

  testWidgets('T10 选中态与运行胶囊同几何:chip 外扩 横1/竖7,清除后无选中底', (tester) async {
    final c = buildItems();
    final u = c.items.whereType<UserMsg>().first;
    await pump(tester, c);

    // 选中底改由 _PhaseRow 绘制层画(与运行胶囊同一公式):chip 自身不再包
    // decoration,真机上不再紧贴图标
    await tapChip(tester, Icons.groups);
    expect(u.runFilter, 'child');

    final ro = tester.renderObject(phaseRow()) as dynamic;
    final pr = tester.getRect(phaseRow());
    final chip = tester.getRect(
      find
          .ancestor(
            of: find.byIcon(Icons.groups),
            matching: find.byType(InkWell),
          )
          .first,
    );
    // goal 公式:子项矩形外扩 横1/竖7(_vPad=7,由 chips 行 Padding(vertical:8) 撑住)
    expect(ro.debugSelected, isNotNull);
    final sel = (ro.debugSelected as Rect).shift(pr.topLeft);
    final want = Rect.fromLTWH(
      chip.left - 1,
      chip.top - 7,
      chip.width + 2,
      chip.height + 14,
    );
    expect(sel.left, closeTo(want.left, .01));
    expect(sel.top, closeTo(want.top, .01));
    expect(sel.width, closeTo(want.width, .01));
    expect(sel.height, closeTo(want.height, .01));

    // 再点同一 chip 清除筛选:选中底消失(与运行胶囊不同,无活动 chip 时无底)
    await tapChip(tester, Icons.groups);
    expect(u.runFilter, null);
    expect(ro.debugSelected, isNull);
  });

  testWidgets('T11 轮次胶囊在状态图标左侧、不占行宽:展开后代码块不被挤窄', (tester) async {
    final c = buildItems();
    final u = c.items.whereType<UserMsg>().first;
    await pump(tester, c);

    await tapChip(tester, Icons.build_outlined);
    expect(u.runFilter, 'tool');
    // 第一行是第 1 轮的 bash 行:'第 1 轮'有两处(第 1 轮还有子代理行),取首个
    final tagRect = tester.getRect(find.text('第 1 轮').first);
    final checkRect = tester.getRect(find.byIcon(Icons.check).first);
    // 胶囊在行头状态图标(✓)左侧,✓ 与箭头保持在行尾成对
    expect(tagRect.topRight.dx, lessThan(checkRect.topLeft.dx));

    // 展开首个工具行:代码块右缘 ≥ 行内容右缘 − 4。
    // tag 在 _tlToolHead 行头内部(Expanded 标题让位),不占行宽 ⇒ 代码块满宽
    final b1 = c.items.whereType<AssistantMsg>().first.tools.first;
    await tester.tap(
      find
          .ancestor(
            of: find.textContaining('bash · 列目录'),
            matching: find.byType(InkWell),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(b1.open, true);
    final cb = tester.getRect(find.byType(CodeBlockView).first);
    // 行内容右缘:✓ 所在行的 Padding 祖先(头部 Padding(vertical:3) 与内容
    // Padding(bottom:16) 同宽,右缘一致)
    final rowPad = tester.getRect(
      find
          .ancestor(
            of: find.byIcon(Icons.check).first,
            matching: find.byType(Padding),
          )
          .first,
    );
    expect(cb.right, greaterThanOrEqualTo(rowPad.right - 4));
  });

  // ---- ✋ 插话 chip:折叠条出 chip + 时间轴筛选(插话行/回答行) ----

  // 带轮内插话的 run:思考+工具+文本的第 1 轮,插话挂在其后(at=1),
  // 第 2 轮被认领为「插话的回答」
  ChatController buildSteerRun({int steerCount = 1}) {
    final c = ChatController();
    addTearDown(c.dispose);
    c.items.add(UserMsg('run')..ts = 1000);
    final a1 = AssistantMsg()
      ..thinking = 'x' * 25
      ..thinkSegs = 1
      ..streaming = false
      ..ts = 2000;
    a1.tools.add(
      ToolItem(id: 'b1', name: 'bash', title: '列目录')..running = false,
    );
    a1.text = '第一段回复';
    c.items.add(a1);
    for (var i = 0; i < steerCount; i++) {
      c.items.add(
        UserMsg('进度?')
          ..ts = 3000 + i
          ..steered = true
          ..echoed = true,
      );
    }
    c.items.add(
      AssistantMsg()
        ..streaming = false
        ..ts = 5000
        ..text = '插话的答复内容',
    );
    return c;
  }

  testWidgets('折叠条 ✋ chip:有轮内插话才出现,计数 1 走语义标签、2 条显 ×2', (tester) async {
    // 框架在测试体结束时校验句柄已释放,必须在体内显式 dispose
    final h = tester.ensureSemantics();
    // 1 条插话:时间轴收着,✋ 图标只可能是 chip;计数 1 不显 ×N 文本
    await pump(tester, buildSteerRun());
    expect(find.byIcon(Icons.front_hand_outlined), findsOneWidget);
    expect(find.text('×1'), findsNothing);
    expect(find.bySemanticsLabel(RegExp('插话 1 个')), findsOneWidget);

    // 无插话:不出 ✋(图标与 chip 语义标签都没有;正则锚定 chip 标签格式,
    // 免得撞上末轮回复预览文本里恰好含「插话」字样)
    await pump(tester, buildSteerRun(steerCount: 0));
    expect(find.byIcon(Icons.front_hand_outlined), findsNothing);
    expect(find.bySemanticsLabel(RegExp(r'^插话 \d+ 个')), findsNothing);

    // 2 条插话:✋ chip 内显 ×2(☁×2/💬×2 也在,必须圈定到 ✋ chip 内断言)
    await pump(tester, buildSteerRun(steerCount: 2));
    expect(find.byIcon(Icons.front_hand_outlined), findsOneWidget);
    final steerChip = find
        .ancestor(
          of: find.byIcon(Icons.front_hand_outlined),
          matching: find.byType(InkWell),
        )
        .first;
    expect(
      find.descendant(of: steerChip, matching: find.text('×2')),
      findsOneWidget,
    );
    h.dispose();
  });

  testWidgets('点 ✋ chip:只剩插话行与「插话的回答」行,思考/工具/普通回复不可见', (tester) async {
    final c = buildSteerRun();
    final u = c.items.whereType<UserMsg>().first;
    await pump(tester, c);

    await tapChip(tester, Icons.front_hand_outlined);
    expect(u.runOpen, true);
    expect(u.runFilter, 'steer');
    // 插话行(行头+全文)与被认领的回答行;回答行带轮次胶囊,插话行不带(旧规一致)
    expect(find.text('插话'), findsOneWidget);
    expect(find.text('进度?'), findsOneWidget);
    expect(find.text('插话的回答'), findsOneWidget);
    expect(find.text('第 2 轮'), findsOneWidget);
    // 思考/工具/普通回复行都不在
    expect(find.textContaining('思考'), findsNothing);
    expect(find.textContaining('列目录'), findsNothing);
    expect(find.textContaining('回复 ·'), findsNothing);
    // 筛选条与出口
    expect(find.textContaining('仅显示', findRichText: true), findsOneWidget);
    expect(find.text('显示全部'), findsOneWidget);
  });

  testWidgets('✋ 筛选中点「显示全部」:恢复全部行,插话行保留', (tester) async {
    final c = buildSteerRun();
    final u = c.items.whereType<UserMsg>().first;
    await pump(tester, c);

    await tapChip(tester, Icons.front_hand_outlined);
    expect(u.runFilter, 'steer');
    await tester.tap(find.text('显示全部'));
    await tester.pumpAndSettle();
    expect(u.runFilter, null);
    // 全部行回来:思考/工具/普通回复/插话/回答;无筛选条与轮次胶囊
    expect(find.textContaining('思考 ·'), findsOneWidget);
    expect(find.textContaining('列目录'), findsOneWidget);
    expect(find.textContaining('回复 ·'), findsOneWidget);
    expect(find.text('插话'), findsOneWidget);
    expect(find.text('插话的回答'), findsOneWidget);
    expect(find.textContaining('仅显示', findRichText: true), findsNothing);
    expect(find.text('显示全部'), findsNothing);
    expect(find.text('第 1 轮'), findsNothing);
  });

  testWidgets('简洁模式:轮内插话保持右侧气泡,不出 ✋ chip 与时间轴', (tester) async {
    final c = buildSteerRun()..settings.compact = true;
    await pump(tester, c);

    // 插话仍是用户气泡(带「已插入当前轮」tag),不出插话行/✋ chip/折叠条
    expect(find.text('进度?'), findsOneWidget);
    expect(find.textContaining('已插入当前轮'), findsOneWidget);
    expect(find.text('插话'), findsNothing);
    expect(find.byIcon(Icons.front_hand_outlined), findsNothing);
    expect(find.byIcon(Icons.expand_more), findsNothing);
  });
}
