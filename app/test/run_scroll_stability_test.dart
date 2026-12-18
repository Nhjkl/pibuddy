// B 方案回归:折叠条开合/筛选的滚动稳定(暂停贴底/收起原位/高度锁定)。
// 走真实 ChatScreen 路径(胶囊/置底按钮/stick 门/帧后重估都在),不 dynamic 调私有方法。
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/store.dart';
import 'package:pibuddy_app/widgets/chat_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_server.dart';

dynamic _st(WidgetTester t) => t.state(find.byType(ChatScreen)) as dynamic;

/// 一轮带思考+工具的收敛 run(折叠条+时间轴),前后垫普通问答把条推进列表中部
void _seed(dynamic c, {int before = 3, int tools = 2, int after = 3}) {
  c.items.clear();
  for (var i = 0; i < before; i++) {
    c.items.add(UserMsg('前问$i', ts: 1700000000000 + i * 60000));
    c.items.add(
      AssistantMsg()
        ..streaming = false
        ..ts = 1700000001000 + i * 60000
        ..text = '前答$i。' * 60,
    );
  }
  final u = UserMsg('run1', ts: 1700000100000);
  c.items.add(u);
  final a1 = AssistantMsg()
    ..thinking = 'x' * 25
    ..thinkSegs = 1
    ..streaming = false
    ..ts = 1700000101000
    ..text = 'run1 的答案。';
  for (var i = 0; i < tools; i++) {
    a1.tools.add(
      ToolItem(id: 't$i', name: 'bash', title: '工具$i')..running = false,
    );
  }
  c.items.add(a1);
  for (var i = 0; i < after; i++) {
    c.items.add(UserMsg('后问$i', ts: 1700000200000 + i * 60000));
    c.items.add(
      AssistantMsg()
        ..streaming = false
        ..ts = 1700000201000 + i * 60000
        ..text = '后答$i。' * 60,
    );
  }
}

Future<void> _pumpApp(WidgetTester t) async {
  // defToken 现为空串:不种配置会弹设置页盖住聊天页
  // 用 setMockInitialValues 保留 flutter_test 的 HTTP 400 mock:启动链探测
  // 请求拿 ApiException 干净收敛,不挂真 socket 等 10s 超时(pending timer)。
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

/// 折叠条在视口里的 y(条 RenderBox 相对视口顶)
double _stripVpY(dynamic st, UserMsg u) {
  final box =
      st.c.scroll.strips[u].key.currentContext.findRenderObject() as RenderBox;
  final vp =
      st.scroll.position.context.storageContext.findRenderObject() as RenderBox;
  return box.localToGlobal(Offset.zero).dy - vp.localToGlobal(Offset.zero).dy;
}

double _panelH(dynamic st, UserMsg u) =>
    (st.c.scroll.strips[u].panelKey.currentContext.findRenderObject()
            as RenderBox)
        .size
        .height;

double _answerTop(WidgetTester t) => t.getRect(find.text('run1 的答案。')).top;

// 展开面板底边在视口里的 y(面板盒底 = 盒顶 + 盒高)
double _panelBottom(dynamic st, UserMsg u) {
  final box =
      st.c.scroll.strips[u].panelKey.currentContext.findRenderObject()
          as RenderBox;
  final g = box.localToGlobal(Offset.zero);
  return g.dy + box.size.height;
}

Finder _stripMat() => find
    .ancestor(
      of: find.byIcon(Icons.cloud_outlined),
      matching: find.byType(Material),
    )
    .first;

// 点折叠条 chevron(整条开合);时间轴 fold bar 用同名图标,不能直接 find
Future<void> _tapStrip(WidgetTester t) async {
  await t.tap(
    find
        .descendant(
          of: _stripMat(),
          matching: find.byWidgetPredicate(
            (w) =>
                w is Icon &&
                (w.icon == Icons.expand_more || w.icon == Icons.expand_less),
          ),
        )
        .first,
    warnIfMissed: false,
  );
  await t.pumpAndSettle();
}

// 点指定折叠条 chevron(整条开合);时间轴 fold bar 用同名图标,不能直接 find。
// settle=false 用于流式中(busy 有常驻动画,不能 pumpAndSettle)
Future<void> _tapStripOf(
  WidgetTester t,
  dynamic c,
  UserMsg u, {
  bool settle = true,
}) async {
  await t.tap(
    find
        .descendant(
          of: find.byKey(c.scroll.strips[u].key),
          matching: find.byWidgetPredicate(
            (w) =>
                w is Icon &&
                (w.icon == Icons.expand_more || w.icon == Icons.expand_less),
          ),
        )
        .first,
    warnIfMissed: false,
  );
  if (settle) {
    await t.pumpAndSettle();
  } else {
    await t.pump();
    await t.pump();
  }
}

// 点折叠条上的类别 chip:直接点图标本体(hit 透传到 chip 的 InkWell)
Future<void> _tapChip(
  WidgetTester t,
  IconData icon, {
  bool settle = true,
}) async {
  // 展开后同名图标出现两颗(条 chip + 时间轴 filterBar),树上靠前的是条 chip
  await t.tap(find.byIcon(icon).first, warnIfMissed: false);
  // settle=false:面板含 ChildRun/流式行有常驻动画,用定长 pump
  if (settle) {
    await t.pumpAndSettle();
  } else {
    await t.pump(const Duration(milliseconds: 300));
  }
}

void main() {
  setUp(resetTestEnv);
  tearDown(resetTestEnv);
  testWidgets('T1 流式中展开折叠条:暂停贴底,增量不拽底,手动回底恢复', (tester) async {
    _useSurface(tester);
    await _pumpApp(tester);
    final st = _st(tester);
    final c = st.c;
    _seed(c, before: 0, tools: 2, after: 0);
    c.refresh();
    await tester.pump(); // 挂载列表(空态未挂 scroll view)
    for (var i = 0; i < 3; i++) {
      st.scroll.jumpTo(st.scroll.position.maxScrollExtent);
      await tester.pump();
    } // 落定到底(stick=true),避免种子追逐干扰
    final u = c.scroll.strips.keys.first;
    final streaming = AssistantMsg()..ts = 1700000300000;
    streaming.text = '流式开头。';
    c.items.add(streaming);
    c.busy = true;
    c.refresh();
    await tester.pump();
    await tester.pump();
    expect(st.stick, true); // 前提:贴底中

    final y0 = _stripVpY(st, u);
    await tester.tap(
      find
          .descendant(
            of: _stripMat(),
            matching: find.byWidgetPredicate(
              (w) =>
                  w is Icon &&
                  (w.icon == Icons.expand_more || w.icon == Icons.expand_less),
            ),
          )
          .first,
      warnIfMissed: false,
    );
    await tester.pump();
    await tester.pump();
    expect(u.runOpen, true);
    expect(c.scroll.stickHold, true); // hold 生效
    expect(st.stick, false); // stick 门关掉
    expect(find.byIcon(Icons.arrow_downward_rounded), findsOneWidget); // 置底按钮出现
    expect(_stripVpY(st, u), closeTo(y0, 0.5)); // 展开:条原位,无滚动

    for (var f = 0; f < 5; f++) {
      streaming.text += '继续输出。' * 20;
      c.refresh();
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pump(const Duration(milliseconds: 16));
    expect(c.scroll.stickHold, true);
    expect(_stripVpY(st, u), closeTo(y0, 0.5)); // 流式增量不拽底

    // 手动回底:恢复贴底并清 hold
    for (var i = 0; i < 3; i++) {
      st.scroll.jumpTo(st.scroll.position.maxScrollExtent);
      await tester.pump();
    }
    expect(c.scroll.stickHold, false);
    expect(st.stick, true);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('T2 展开后收起(下方够填):条视口位置不变,无滚动动画', (tester) async {
    _useSurface(tester);
    await _pumpApp(tester);
    final st = _st(tester);
    final c = st.c;
    _seed(c, before: 1, tools: 6, after: 3); // before=1 保证条在首屏内(懒构建)
    st.stick = false; // 种子后不自动贴底,避免追逐干扰定位
    c.refresh();
    await tester.pumpAndSettle();
    final u = c.scroll.strips.keys.first;

    final top = st.c.scroll.strips[u].top!; // 列表坐标(pixels=0 时量得)
    st.scroll.jumpTo(top - 300); // 条落到视口 y=300
    await tester.pumpAndSettle();
    expect(_stripVpY(st, u), closeTo(300, 2));

    await _tapStrip(tester); // 展开(+reveal 滚到视口顶下 12px)
    expect(u.runOpen, true);
    expect(_stripVpY(st, u), lessThan(60));
    expect(c.scroll.strips[u].panelH, isNotNull); // 胶囊已量到面板高度

    await _tapStrip(tester); // 收起
    expect(u.runOpen, false);
    expect(_stripVpY(st, u), lessThan(60)); // 原位不动
    expect(
      st.scroll.position.isScrollingNotifier.value,
      false,
      reason: '收起不得触发滚动动画',
    );
    await tester.pumpAndSettle();
    expect(_stripVpY(st, u), lessThan(60));
    expect(st.scroll.position.isScrollingNotifier.value, false);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('T3 收起时下方不够填:一次 jumpTo 落底,stick 恢复 true', (tester) async {
    _useSurface(tester);
    await _pumpApp(tester);
    final st = _st(tester);
    final c = st.c;
    _seed(c, before: 1, tools: 6, after: 0); // 条可见;下方内容少于面板高(收起后落底)
    st.stick = false;
    c.refresh();
    await tester.pumpAndSettle();
    final u = c.scroll.strips.keys.first;

    await _tapStrip(tester); // 展开
    // 回到底部(条被推出视口),贴底状态恢复(hold 清)
    for (var i = 0; i < 4; i++) {
      st.scroll.jumpTo(st.scroll.position.maxScrollExtent);
      await tester.pump();
    }
    expect(st.stick, true);
    expect(c.scroll.stickHold, false);

    // 从胶囊收起:下方内容不够填,一次 jumpTo 落底
    await tester.tap(find.text('收起中间过程'));
    await tester.pump();
    await tester.pump();
    expect(u.runOpen, false);
    expect(
      st.scroll.position.isScrollingNotifier.value,
      false,
      reason: '收起不得触发滚动动画',
    );
    for (var i = 0; i < 3; i++) {
      st.scroll.jumpTo(st.scroll.position.maxScrollExtent);
      await tester.pump();
    }
    final pos = st.scroll.position;
    expect(pos.maxScrollExtent - pos.pixels, lessThanOrEqualTo(0.5)); // 落底
    expect(st.stick, true);
    expect(c.scroll.stickHold, false);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('T4 筛选锁定面板高度:「显示全部」仍锁,收起重开释放', (tester) async {
    _useSurface(tester);
    await _pumpApp(tester);
    final st = _st(tester);
    final c = st.c;
    _seed(c, before: 0, tools: 2, after: 2);
    st.stick = false;
    c.refresh();
    await tester.pumpAndSettle();
    final u = c.scroll.strips.keys.first;

    await _tapStrip(tester); // 展开
    final h0 = _panelH(st, u);
    final ansY = _answerTop(tester);
    expect(h0, greaterThan(0));

    await _tapChip(tester, Icons.psychology_alt); // 筛选:思考
    expect(u.runFilter, 'think');
    expect(c.scroll.strips[u].lockH, h0); // 首次筛选:锁=展开时高度
    expect(_panelH(st, u), closeTo(h0, 0.5)); // 行数骤减面板不塌陷
    expect(_answerTop(tester), ansY); // 下方答案气泡不动

    await tester.tap(find.text('显示全部'));
    await tester.pumpAndSettle();
    expect(u.runFilter, isNull);
    expect(c.scroll.strips[u].lockH, h0); // 清筛选不释放锁
    expect(_panelH(st, u), closeTo(h0, 0.5));
    expect(_answerTop(tester), ansY);

    await _tapStrip(tester); // 收起
    expect(c.scroll.strips[u].lockH, isNull); // 收起释放锁
    await _tapStrip(tester); // 再展开
    expect(c.scroll.strips[u].lockH, isNull);
    expect(_panelH(st, u), closeTo(h0, 0.5)); // 回自然高度

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('T5 流式中展开矮面板(<60px):帧后重估不得解 hold,增量不拽底', (tester) async {
    _useSurface(tester);
    await _pumpApp(tester);
    final st = _st(tester);
    final c = st.c;
    // 一条很短的思考行、无工具行:面板只有 ~57px,展开后距底进 60px 判 pinned。
    // 文本行必须清空:追加了流式轮后答案气泡归流式轮,原轮文本行不再 skip,
    // 面板变两行(~135px)就超出 60px 判定窗了
    _seed(c, before: 0, tools: 0, after: 0);
    c.items.whereType<AssistantMsg>().first..text = '';
    c.refresh();
    await tester.pump(); // 挂载列表(空态未挂 scroll view)
    for (var i = 0; i < 3; i++) {
      st.scroll.jumpTo(st.scroll.position.maxScrollExtent);
      await tester.pump();
    } // 落定到底(stick=true),避免种子追逐干扰
    final u = c.scroll.strips.keys.first;
    final streaming = AssistantMsg()..ts = 1700000300000;
    // 流式轮文本先留空:live 轮(bubble=null)的文本行会在时间轴铺出,
    // 置空让它不占行(增量步再填字,面板长高但不拽底,不影响断言)
    c.items.add(streaming);
    c.busy = true;
    c.refresh();
    await tester.pump();
    await tester.pump();
    expect(st.stick, true); // 前提:贴底中

    // 同一帧窗内:先一条流式通知把帧后重估排进队列,用户随即点开矮面板——
    // 重估跑在 hold 置上之后,旧逻辑会把 pinned 误当手动回底清 hold
    final y0 = _stripVpY(st, u);
    c.refresh(); // 此刻 hold 还没置上,_scrollDown 进帧后队列
    await tester.tap(
      find
          .descendant(
            of: find.byKey(c.scroll.strips[u].key),
            matching: find.byWidgetPredicate(
              (w) =>
                  w is Icon &&
                  (w.icon == Icons.expand_more || w.icon == Icons.expand_less),
            ),
          )
          .first,
      warnIfMissed: false,
    );
    await tester.pump(); // 帧后重估在本帧末:hold 在,不得恢复贴底
    await tester.pump();
    expect(u.runOpen, true);
    expect(c.scroll.stickHold, true); // 关键:重估不得清 hold
    expect(st.stick, false);
    expect(find.byIcon(Icons.arrow_downward_rounded), findsOneWidget);
    expect(_panelH(st, u), lessThan(60)); // 前提:矮面板
    expect(
      st.scroll.position.maxScrollExtent - st.scroll.position.pixels,
      lessThan(60),
    ); // 重估看到的就是距底 <60(pinned),清 hold 纯属误判
    expect(_stripVpY(st, u), closeTo(y0, 0.5)); // 条原位

    // 下一条流式增量:不拽底。文本要足够长把内容撑出视口——内容不足一屏时
    // maxScrollExtent 恒为 0,末尾手动回底的 jumpTo 是 no-op,滚动监听不触发,
    // hold 永远解不掉
    streaming.text += '继续输出。' * 200;
    c.refresh();
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    expect(c.scroll.stickHold, true);
    expect(st.stick, false);
    expect(_stripVpY(st, u), closeTo(y0, 0.5));

    // 手动回底:恢复贴底并清 hold
    for (var i = 0; i < 3; i++) {
      st.scroll.jumpTo(st.scroll.position.maxScrollExtent);
      await tester.pump();
    }
    expect(c.scroll.stickHold, false);
    expect(st.stick, true);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('T6 收起只作用于被点条:另一条展开不受牵连,视口位置不动', (tester) async {
    _useSurface(tester);
    await _pumpApp(tester);
    final st = _st(tester);
    final c = st.c;
    _seed(c, before: 0, tools: 0, after: 0);
    // 第二条 run + 尾部普通问答:保证有可滚动余量,两条条都在首屏内
    c.items.add(UserMsg('run2', ts: 1700000110000));
    c.items.add(
      AssistantMsg()
        ..thinking = 'y' * 25
        ..thinkSegs = 1
        ..streaming = false
        ..ts = 1700000120000
        ..text = 'run2 的答案。',
    );
    for (var i = 0; i < 3; i++) {
      c.items.add(UserMsg('尾问$i', ts: 1700000300000 + i * 60000));
      c.items.add(
        AssistantMsg()
          ..streaming = false
          ..ts = 1700000310000 + i * 60000
          ..text = '尾答$i。' * 60,
      );
    }
    st.stick = false;
    c.refresh();
    await tester.pumpAndSettle();
    final u1 = c.scroll.strips.keys.first;
    final u2 = c.scroll.strips.keys.last;
    expect(c.scroll.strips.length, 2); // 前提:两条折叠条

    st.scroll.jumpTo(0.0); // dynamic 调用不做字面量 int→double 转换,须写 0.0
    await tester.pumpAndSettle();
    await _tapStripOf(tester, c, u1); // 展开第一条
    // u1 的时间轴把 u2 条顶出列表下沿(视口主轴仅 ~372px),向下滚一点带回可见区
    st.scroll.jumpTo(80.0);
    await tester.pumpAndSettle();
    await _tapStripOf(tester, c, u2); // 展开第二条
    expect(u1.runOpen, true);
    expect(u2.runOpen, true);
    await tester.pumpAndSettle();
    final y2 = _stripVpY(st, u2);
    final pxBefore = st.scroll.position.pixels;

    await _tapStripOf(tester, c, u2); // 只收第二条(close(only))
    expect(u2.runOpen, false);
    expect(u1.runOpen, true); // 关键:另一条不被误收
    await tester.pumpAndSettle();
    expect(_stripVpY(st, u2), closeTo(y2, 2)); // 第二条视口位置不变
    expect(_panelH(st, u1), greaterThan(0)); // 第一条面板仍展开着
    expect(
      st.scroll.position.pixels,
      moreOrLessEquals(pxBefore, epsilon: 2),
    ); // 收起不引发自动滚

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('T7 贴底展开高面板:帧后用新 max 换算,条滚到视口顶下 12px', (tester) async {
    _useSurface(tester);
    await _pumpApp(tester);
    final st = _st(tester);
    final c = st.c;
    _seed(c, before: 3, tools: 2, after: 0);
    // 面板必须足够高:展开带来的 max 增量 ≥ 条距视口顶的距离,
    // 否则 reveal 目标被 clamp 回 pixels,条留在原位
    // thinking 非空串才有面板;非空判定不能写 != null(String 非空类型,恒真)
    // 时间轴思考行折叠开关是 metaOpen(默认 false,正文不渲染,_foldBody 限高 260)
    c.items.whereType<AssistantMsg>().firstWhere(
        (AssistantMsg a) => a.thinking.isNotEmpty,
      )
      ..thinking = 'x' * 3000
      ..metaOpen = true;
    c.refresh();
    await tester.pump();
    for (var i = 0; i < 5; i++) {
      st.scroll.jumpTo(st.scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
    } // 贴底(stick 初始即 true);多轮迭代收敛懒列表估算,保证条已构建
    final u = c.scroll.strips.keys.first;
    final y0 = _stripVpY(st, u);
    // 前提:reveal 会触发(run_anchor 只跳过视口上部 40%);边距调整后条变高,
    // 阈值跟生产门走不写死
    final vp =
        st.scroll.position.context.storageContext.findRenderObject()
            as RenderBox;
    expect(y0, greaterThan(vp.size.height * 0.4));
    expect(st.stick, true);

    await _tapStripOf(tester, c, u); // 展开:滚动换算发生在布局后的帧
    expect(u.runOpen, true);
    expect(c.scroll.stickHold, true);
    expect(_stripVpY(st, u), closeTo(12, 1)); // 条顶 = 视口顶下 12px
    final pbox =
        st.c.scroll.strips[u].panelKey.currentContext.findRenderObject()
            as RenderBox;
    expect(pbox.localToGlobal(Offset.zero).dy, lessThan(600)); // 面板在视口内
    expect(_panelH(st, u), greaterThan(400)); // 前提:高面板

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('T8 折叠态点 chip 不吃残留高度;展开态切换 chip 锁实测高', (tester) async {
    _useSurface(tester);
    await _pumpApp(tester);
    final st = _st(tester);
    final c = st.c;
    _seed(c, before: 0, tools: 0, after: 2);
    // 长思考把自然面板撑高;子代理工具让 👥 chip 存在
    final a1 =
        c.items.whereType<AssistantMsg>().firstWhere(
            (AssistantMsg a) => a.thinking.isNotEmpty,
          )
          ..thinking = 'x' * 800
          ..metaOpen = true; // 思考行默认折叠,不开正文自然面板撑不高
    final child = ToolItem(id: 's0', name: 'task');
    child.children.add(
      ChildRun(runId: 'cr0', agent: 'scout', task: '查一查')
        ..status = 'completed', // 运行中的子代理行走常驻动画,会卡死 pumpAndSettle
    );
    a1.tools.add(child);
    st.stick = false;
    c.refresh();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final u = c.scroll.strips.keys.first;
    expect(_stripVpY(st, u), lessThan(240)); // 前提:条在首屏上部(reveal 不触发)

    // ① 展开量自然高 → 收起:panelH/lockH 一并清
    await _tapStripOf(tester, c, u, settle: false);
    await tester.pump(const Duration(milliseconds: 300)); // reveal 滚动走完
    final h0 = _panelH(st, u);
    expect(h0, greaterThan(200)); // 前提:自然面板高(长思考)
    await _tapStripOf(tester, c, u, settle: false);
    await tester.pump(const Duration(milliseconds: 300));
    expect(u.runOpen, false);
    expect(c.scroll.strips[u].panelH, isNull);
    expect(c.scroll.strips[u].lockH, isNull);

    // ② 折叠态点 👥:不吃残留高度,面板=自然高,下方无预留空白
    await _tapChip(tester, Icons.groups, settle: false);
    expect(u.runOpen, true);
    expect(c.scroll.strips[u].lockH, isNull); // 关键:折叠态不锁
    final childOnly = _panelH(st, u);
    expect(childOnly, lessThan(h0 - 100)); // 前提:子代理筛选面板矮
    expect(_answerTop(tester) - _panelBottom(st, u), lessThan(40)); // 紧邻无空陪

    // ③ 展开态切 🧠:锁=切换时实测高(childOnly),思考行自然铺开不被压矮
    await _tapChip(tester, Icons.psychology_alt, settle: false);
    expect(c.scroll.strips[u].lockH, closeTo(childOnly, 0.5));
    expect(_panelH(st, u), greaterThan(childOnly + 50));

    // ④ 再切回 👥:行数骤减,面板锁在切换时高度不塌
    final hThink = _panelH(st, u);
    await _tapChip(tester, Icons.groups, settle: false);
    expect(c.scroll.strips[u].lockH, closeTo(hThink, 0.5));
    expect(_panelH(st, u), closeTo(hThink, 1));

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('T9 贴底流式中收起最后展开条:hold 清,贴底重估免滚动恢复 stick', (tester) async {
    _useSurface(tester);
    await _pumpApp(tester);
    final st = _st(tester);
    final c = st.c;
    _seed(c, before: 3, tools: 2, after: 1);
    c.refresh();
    await tester.pump();
    for (var i = 0; i < 3; i++) {
      st.scroll.jumpTo(st.scroll.position.maxScrollExtent);
      await tester.pump();
    } // 贴底
    final u = c.scroll.strips.keys.first;
    // 流式中:下方只有一组普通问答+流式气泡,收起前后都贴底(收起 jumpTo 为无位移)
    final streaming = AssistantMsg()..ts = 1700000300000;
    streaming.text = '流式开头。';
    c.items.add(streaming);
    c.busy = true;
    c.refresh();
    await tester.pump();
    await tester.pump();
    expect(st.stick, true); // 前提:贴底中
    expect(_stripVpY(st, u), greaterThan(0)); // 条可见可点

    await _tapStripOf(tester, c, u, settle: false); // 展开(流式中不能 pumpAndSettle)
    await tester.pump(const Duration(milliseconds: 300)); // reveal 滚动走完
    expect(u.runOpen, true);
    expect(c.scroll.stickHold, true);
    expect(st.stick, false);
    expect(find.byIcon(Icons.arrow_downward_rounded), findsOneWidget); // 置底按钮

    await _tapStripOf(tester, c, u, settle: false); // 收起:最后一条展开条
    expect(u.runOpen, false);
    expect(c.scroll.stickHold, false); // 关键:收起即清 hold
    await tester.pump();
    await tester.pump(); // 帧后重估:贴底 → 恢复 stick,无需用户滚动
    expect(st.stick, true);
    expect(find.byIcon(Icons.arrow_downward_rounded), findsNothing);
    expect(c.scroll.strips[u].panelH, isNull);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('T10 切会话清 stickHold:hold 不残留,新会话恢复贴底', (tester) async {
    _useSurface(tester);
    await _pumpApp(tester);
    final st = _st(tester);
    final c = st.c;
    _seed(
      c,
      before: 0,
      tools: 2,
      after: 2,
    ); // 条在首屏上部能构建;展开面板后内容仍超一屏,回底监听不会误清 hold
    st.stick = false;
    c.refresh();
    await tester.pumpAndSettle();
    final u = c.scroll.strips.keys.first;
    await _tapStripOf(tester, c, u); // 开面板 → hold
    expect(c.scroll.stickHold, true);
    expect(st.stick, false);

    await c.useSession('sess-2', '会话2'); // 切会话:_clearTranscript 清 strips+hold
    await tester.pump();
    await tester.pump();
    expect(c.scroll.stickHold, false); // 关键:hold 不残留到新会话
    expect(c.items, isEmpty);
    expect(st.stick, true); // 切会话分支直接置回贴底(空会话无 clients,不经重估)

    await tester.pumpWidget(const SizedBox());
  });
}
