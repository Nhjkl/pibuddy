// 两个线上问题的回归测试:
// 1) 处理中(流式)慢速拖动被逐帧贴底吞掉,必须快速上划才划得动
// 2) 点置底偶发“黑屏”:animateTo(懒加载估算 max)越界飞行,视口停在内容外
// 说明:不通过 dynamic 调私有方法(Dart 私有名按库修饰,跨库动态调用必 noSuchMethod),
// 全部走真实 UI 路径(FAB 点击/手势)+ 公开字段(stick/scroll/c)断言。
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/store.dart';
import 'package:pibuddy_app/widgets/chat_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_server.dart';

dynamic _st(WidgetTester t) => t.state(find.byType(ChatScreen)) as dynamic;

void _seed(dynamic c, {required List<double> heights}) {
  c.items.clear();
  for (var i = 0; i < heights.length; i++) {
    c.items.add(UserMsg('问题$i', ts: 1700000000000 + i * 60000));
    final a = AssistantMsg()..ts = 1700000000000 + i * 60000 + 1000;
    a.text = '回答$i。' * (heights[i] * 20).round();
    c.items.add(a);
  }
}

Future<void> _pumpApp(WidgetTester t) async {
  // defToken 现为空串(仓库公开不内置 token):不种配置会弹设置页盖住聊天页,拖动打不到列表
  // 用 setMockInitialValues 而非 initTestEnv:保留 flutter_test 的 HTTP 400 mock,
  // 启动链的探测请求才会在假时钟区干净地拿到 ApiException,而不是挂真 socket
  // 等 10s 超时定时器到拆树时报 pending timer。
  SharedPreferences.setMockInitialValues({
    K.serverUrl: 'http://127.0.0.1:9',
    K.token: 'test-token',
    K.cwd: '/tmp',
  });
  await t.pumpWidget(const MaterialApp(home: ChatScreen()));
  await t.pump(); // _boot microtask
}

void _useSurface(WidgetTester t) {
  t.view.physicalSize = const Size(800, 600);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
}

/// 贴平并等懒加载估算落定(单次 jumpTo 后 max 可能再变一截)
Future<void> _settleAtBottom(WidgetTester t, dynamic st) async {
  for (var i = 0; i < 4; i++) {
    st.scroll.jumpTo(st.scroll.position.maxScrollExtent);
    await t.pump();
  }
}

Future<void> _tapFab(WidgetTester t) async {
  await t.tap(find.byIcon(Icons.arrow_downward_rounded));
  await t.pump(const Duration(milliseconds: 16));
}

void main() {
  setUp(resetTestEnv);
  tearDown(resetTestEnv);
  testWidgets('处理中慢速拖动不再被逐帧拉回(问题2)', (tester) async {
    _useSurface(tester);
    await _pumpApp(tester);
    final st = _st(tester);
    final c = st.c;

    _seed(c, heights: List.filled(10, 1.0));
    c.refresh();
    await tester.pump();
    await tester.pump();
    st.scroll.jumpTo(st.scroll.position.maxScrollExtent);
    await tester.pump();

    // 追加一条流式消息,贴底
    final streaming = AssistantMsg()..ts = 1800000000000;
    streaming.text = '流式回答开头。';
    c.items.add(streaming);
    c.refresh();
    await tester.pump();
    await tester.pump();
    st.scroll.jumpTo(st.scroll.position.maxScrollExtent);
    await tester.pump();
    expect(st.stick, true);

    final start = st.scroll.offset;
    final offsets = <double>[start];
    final g = await tester.startGesture(
      tester.getCenter(find.byType(ListView).first),
    );
    // 手指每帧 4px、共 60 帧(240px):修复前每帧被 jumpTo(max) 拉回,位移为 0
    for (var f = 0; f < 60; f++) {
      await g.moveBy(const Offset(0, 4)); // 往回翻(指向更早内容)
      if (f % 3 == 0) {
        streaming.text += '继续输出。';
        c.refresh();
      }
      await tester.pump(const Duration(milliseconds: 16));
      offsets.add(st.scroll.offset);
    }
    await g.up();
    await tester.pump();

    final moved = start - st.scroll.offset; // 向列表头部移动为正
    expect(moved, greaterThan(150), reason: '慢速拖动 240px 应能实际移动列表');
    for (var i = 1; i < offsets.length; i++) {
      expect(
        offsets[i],
        lessThanOrEqualTo(offsets[i - 1] + 0.5),
        reason: '拖动过程中 offset 不得被程序化拉回(第 $i 帧)',
      );
    }
    expect(st.stick, false, reason: '离开底部后贴底应解除');

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('置底追逐:估算 max 偏大也不越界,并落到真实底部(问题1)', (tester) async {
    _useSurface(tester);
    await _pumpApp(tester);
    final st = _st(tester);
    final c = st.c;

    // 头部 3 轮超长、其余极短:滚到顶部时懒加载估算 max >> 真实 max,
    // 修复前 animateTo(估算值) 全程越界飞行(视口只剩背景,即“黑屏”)
    _seed(c, heights: [40, 40, 40, ...List.filled(22, 0.1)]);
    c.refresh();
    await tester.pump();
    await tester.pump();
    st.scroll.jumpTo(0.0);
    await tester.pump();
    await tester.pump();
    expect(st.stick, false);
    expect(find.byIcon(Icons.arrow_downward_rounded), findsOneWidget);

    final violations = <double>[];
    st.scroll.addListener(() {
      final pos = st.scroll.position;
      if (pos.pixels > pos.maxScrollExtent + 0.5) {
        violations.add(pos.pixels - pos.maxScrollExtent);
      }
    });

    await _tapFab(tester);
    expect(st.stick, true);
    expect(find.byIcon(Icons.arrow_downward_rounded), findsNothing);

    // 追逐期间流式继续增长,max 也在变;全程不得越界,最终落点=最新真实底部
    final streaming = c.items.last as AssistantMsg;
    for (var f = 0; f < 40; f++) {
      if (f % 5 == 0) {
        streaming.text += '增长。';
        c.refresh();
      }
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(violations, isEmpty, reason: '逐帧追逐不得越过 maxScrollExtent');
    expect(
      (st.scroll.offset - st.scroll.position.maxScrollExtent).abs(),
      lessThan(1.0),
      reason: '最终应停在真实底部',
    );
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('大估算误差时逐帧步长受视口约束且全程有内容(黑屏根因)', (tester) async {
    _useSurface(tester);
    await _pumpApp(tester);
    final st = _st(tester);
    final c = st.c;

    // 模拟真实大会话:头部超长让估算 max 虚高数倍。步长无上限时首帧
    // 一步跳出真实末尾,sliver 一帧内构建剩余全部块 = 冻结/黑屏。
    _seed(c, heights: [60, 60, 60, ...List.filled(100, 0.2)]);
    c.refresh();
    await tester.pump();
    await tester.pump();
    st.scroll.jumpTo(0.0);
    await tester.pump();
    await tester.pump();

    final viewport = st.scroll.position.viewportDimension;
    final lvRo = tester.renderObject(find.byType(ListView));
    RenderSliverMultiBoxAdaptor? sliverOf(RenderObject ro) {
      if (ro is RenderSliverMultiBoxAdaptor) return ro;
      RenderSliverMultiBoxAdaptor? found;
      ro.visitChildren((ch) => found ??= sliverOf(ch));
      return found;
    }

    final sliver = sliverOf(lvRo)!;
    await _tapFab(tester);

    var prev = st.scroll.offset;
    var blackFrames = 0;
    for (var f = 0; f < 60; f++) {
      await tester.pump(const Duration(milliseconds: 16));
      final now = st.scroll.offset;
      final advance = now - prev;
      prev = now;
      // 单帧步长不得超过 6 视口 + 容差(落在夹回帧的回退不算超步)
      expect(
        advance,
        lessThan(viewport * 6 + 2.0),
        reason: '第 $f 帧前进了 $advance px,超过 6 视口上限(一帧构建过多)',
      );
      var children = 0;
      sliver.visitChildren((ch) => children++);
      if (children == 0) blackFrames++;
      if ((st.scroll.position.maxScrollExtent - now).abs() < 1.0) break;
    }
    expect(blackFrames, 0, reason: '全程视口内都应有已构建的子块(无黑帧)');
    expect(
      (st.scroll.offset - st.scroll.position.maxScrollExtent).abs(),
      lessThan(1.0),
      reason: '最终应停在真实底部',
    );
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('拖动能取消进行中的置底追逐(不和手势打架)', (tester) async {
    _useSurface(tester);
    await _pumpApp(tester);
    final st = _st(tester);
    final c = st.c;

    _seed(c, heights: List.filled(40, 1.6));
    c.refresh();
    await tester.pump();
    await tester.pump();
    st.scroll.jumpTo(0.0);
    await tester.pump();

    await _tapFab(tester); // 长列表大间隙 → 追逐需要多帧推进
    final chasing = st.scroll.offset;
    await tester.pump(const Duration(milliseconds: 16));
    expect(st.scroll.offset, greaterThan(chasing), reason: '前提:追逐确实在推进');

    final g = await tester.startGesture(
      tester.getCenter(find.byType(ListView).first),
    );
    await g.moveBy(const Offset(0, 4));
    await tester.pump();
    expect(st.stick, false, reason: '手指一落,贴底/追逐立即让位');

    // 手指按住不动几帧:offset 不得继续被推回底部
    final frozen = st.scroll.offset;
    for (var f = 0; f < 5; f++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(st.scroll.offset, moreOrLessEquals(frozen, epsilon: 0.5));

    await g.up();
    await tester.pump();

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('清空消息后置底按钮隐藏,不再点出未挂载异常', (tester) async {
    _useSurface(tester);
    await _pumpApp(tester);
    final st = _st(tester);
    final c = st.c;

    _seed(c, heights: List.filled(6, 1.0));
    c.refresh();
    await tester.pump();
    await tester.pump();
    st.scroll.jumpTo(0.0);
    await tester.pump();
    expect(find.byIcon(Icons.arrow_downward_rounded), findsOneWidget);

    c.items.clear();
    c.refresh();
    await tester.pump();
    expect(find.byIcon(Icons.arrow_downward_rounded), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
  });

  // 浏览器深测发现(5a):展开折叠条后 stick 被置 false,此时切会话
  // 不重置贴底 → 列表停在旧偏移(长会话直接落在顶部/中段)。
  // 修复:_onData 检测 sessionId 变化即强制 stick=true,让 chase 重新落底。
  testWidgets('翻过历史后切会话仍强制落底', (tester) async {
    _useSurface(tester);
    await _pumpApp(tester);
    final st = _st(tester);
    final c = st.c;

    // 会话 A:20 条,先贴底再翻回顶部(stick 变 false)
    _seed(c, heights: List.filled(20, 1.0));
    c.sessionId = 'sA';
    c.refresh();
    await tester.pump();
    await tester.pump();
    st.scroll.jumpTo(st.scroll.position.maxScrollExtent);
    await tester.pump();
    st.scroll.jumpTo(0.0);
    await tester.pump();
    expect(st.stick, false);

    // 切到会话 B(不同历史):必须自动落底,而不是停在顶部
    c.items.clear();
    for (var i = 0; i < 30; i++) {
      c.items.add(UserMsg('B问题$i', ts: 1700000000000 + i * 60000));
      final a = AssistantMsg()..ts = 1700000000000 + i * 60000 + 1000;
      a.text = 'B回答$i。' * 200;
      c.items.add(a);
    }
    c.sessionId = 'sB';
    c.refresh();
    for (var f = 0; f < 40; f++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(st.stick, true);
    final max = st.scroll.position.maxScrollExtent;
    // fsMicro 等排版微调会让残余误差略增,断言语义是'已贴底'而非像素级为 0
    expect(max - st.scroll.offset, lessThan(100));

    await tester.pumpWidget(const SizedBox());
  });

  // 已在最底部继续上滑 = 在底边越界。Clamping 物理下 pixels 不变,滚动监听器
  // 不触发;起手若一律置 stick=false 就没有任何路径把它算回来 →
  // 置底按钮冒出来后一直不消失
  testWidgets('贴底时继续上滑(越界)不冒出置底按钮', (tester) async {
    _useSurface(tester);
    await _pumpApp(tester);
    final st = _st(tester);
    final c = st.c;

    _seed(c, heights: List.filled(10, 1.0));
    c.refresh();
    await tester.pump();
    await tester.pump();
    await _settleAtBottom(tester, st);
    final bottom = st.scroll.offset;
    expect(st.scroll.position.maxScrollExtent - bottom, lessThan(0.5));
    expect(st.stick, true);
    expect(find.byIcon(Icons.arrow_downward_rounded), findsNothing);

    final g = await tester.startGesture(
      tester.getCenter(find.byType(ListView).first),
    );
    for (var i = 0; i < 4; i++) {
      await g.moveBy(const Offset(0, -30)); // 手指上滑:朝末尾继续滚 = 越界
      await tester.pump();
    }
    await g.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500)); // 越界指示消退

    expect(
      st.scroll.offset,
      moreOrLessEquals(bottom, epsilon: 0.5),
      reason: '前提:越界手势不改变 pixels',
    );
    expect(st.stick, true, reason: '仍在底部,贴底不应被解除');
    expect(
      find.byIcon(Icons.arrow_downward_rounded),
      findsNothing,
      reason: '在最底部上滑后不应出现置底按钮',
    );
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
  });

  // 贴底时手指按住不放,期间流式内容长高(pixels 没动 → 监听器不触发);
  // 松手时必须按落点重算 stick,否则 stick 仍是 true,下一批流式增量会把列表
  // 一把拽回底部
  testWidgets('按住期间内容长高,松手后不被拽回底部', (tester) async {
    _useSurface(tester);
    await _pumpApp(tester);
    final st = _st(tester);
    final c = st.c;

    _seed(c, heights: List.filled(10, 1.0));
    c.refresh();
    await tester.pump();
    await tester.pump();
    final streaming = c.items.last as AssistantMsg;
    await _settleAtBottom(tester, st);
    expect(st.stick, true);

    final g = await tester.startGesture(
      tester.getCenter(find.byType(ListView).first),
    );
    await g.moveBy(const Offset(0, 30)); // 轻微回翻(仍在 60px 贴底带内)让拖动开始
    await tester.pump();
    // 按住不动,内容长高到远离底部
    for (var f = 0; f < 30; f++) {
      streaming.text += '继续输出。' * 3;
      c.refresh();
      await tester.pump(const Duration(milliseconds: 16));
    }
    await g.up();
    await tester.pump();
    final held = st.scroll.offset;
    expect(
      st.scroll.position.maxScrollExtent - held,
      greaterThan(60),
      reason: '前提:按住期间内容已长高到贴底阈值之外',
    );

    for (var f = 0; f < 10; f++) {
      streaming.text += '继续输出。' * 3;
      c.refresh();
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(
      st.scroll.offset,
      moreOrLessEquals(held, epsilon: 1.0),
      reason: '松手后不得被贴底拽走',
    );
    expect(st.stick, false);
    expect(find.byIcon(Icons.arrow_downward_rounded), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
  });
}
