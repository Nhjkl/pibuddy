import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/scroll_pin.dart';
import 'package:pibuddy_app/widgets/chat_screen.dart';

import 'support/fake_server.dart';

void main() {
  tearDown(resetTestEnv);
  testWidgets('有展开的折叠条即浮出收起胶囊(与滚动无关),点击折叠且条原位不动', (tester) async {
    final c = ChatController();
    final scroll = ScrollController();
    addTearDown(c.dispose);
    addTearDown(scroll.dispose);

    final u = UserMsg('run1')..runOpen = true;
    c.items.add(u);
    final anchor = c.scroll.strips[u] ??= RunStripAnchor();
    final key = anchor.key;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              ListView(
                controller: scroll,
                children: [
                  KeyedSubtree(
                    key: key,
                    child: const SizedBox(height: 40, child: Text('strip')),
                  ),
                  const SizedBox(height: 3000),
                ],
              ),
              CollapseRunsPill(c, scroll),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    double pillOpacity() =>
        tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity;

    // 有展开中的折叠条 → 胶囊常驻(哪怕折叠条就在视口内)
    expect(pillOpacity(), 1);
    expect(find.text('收起中间过程'), findsOneWidget);

    // 滚到时间轴深处再滚回来 → 胶囊都不随滚动消失
    scroll.jumpTo(600);
    await tester.pumpAndSettle();
    expect(pillOpacity(), 1);
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(pillOpacity(), 1);

    // 点击:收起展开态,折叠条停在原视口位置不动,胶囊消失
    final stripRect = tester.getRect(find.byKey(key));
    await tester.tap(find.text('收起中间过程'));
    await tester.pumpAndSettle();
    expect(u.runOpen, false);
    expect(pillOpacity(), 0);
    expect(scroll.offset, 0); // 无滚动:视口停在原地
    expect(tester.getRect(find.byKey(key)), stripRect);
  });

  testWidgets('新会话清空后列表切空态(scroll 已卸载),胶囊照常消失', (tester) async {
    final c = ChatController();
    final scroll = ScrollController();
    final empty = ValueNotifier(false);
    addTearDown(c.dispose);
    addTearDown(scroll.dispose);
    addTearDown(empty.dispose);

    final u = UserMsg('run1')..runOpen = true;
    c.items.add(u);
    final anchor = c.scroll.strips[u] ??= RunStripAnchor();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              ValueListenableBuilder<bool>(
                valueListenable: empty,
                builder: (_, e, _) => e
                    ? const SizedBox.shrink() // 空态:无滚动视图
                    : ListView(
                        controller: scroll,
                        children: [
                          KeyedSubtree(
                            key: anchor.key,
                            child: const SizedBox(
                              height: 40,
                              child: Text('strip'),
                            ),
                          ),
                          const SizedBox(height: 3000),
                        ],
                      ),
              ),
              CollapseRunsPill(c, scroll),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    double pillOpacity() =>
        tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity;
    expect(pillOpacity(), 1);

    // 模拟 newSession:清消息+锚点并通知,同时列表切空态(ScrollController 失去 clients)。
    // 回归:此前 _update 因 !hasClients 提前 return,胶囊永远停在浮出态。
    c.items.clear();
    c.scroll.strips.clear();
    c.refresh();
    empty.value = true;
    await tester.pumpAndSettle();
    expect(pillOpacity(), 0);
  });
}
