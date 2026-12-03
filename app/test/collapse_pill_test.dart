import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/chat_screen.dart';

void main() {
  testWidgets('中间过程滑出屏顶浮出收起胶囊,点击折叠并回到折叠条', (tester) async {
    final c = ChatController();
    final scroll = ScrollController();
    addTearDown(c.dispose);
    addTearDown(scroll.dispose);

    final u = UserMsg('run1')..runOpen = true;
    c.items.add(u);
    final anchor = c.strips[u] ??= RunStripAnchor();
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

    // 折叠条可见 → 不出胶囊
    expect(pillOpacity(), 0);

    // 滑到时间轴深处,折叠条整体在屏顶以上 → 胶囊浮出
    scroll.jumpTo(600);
    await tester.pumpAndSettle();
    expect(pillOpacity(), 1);
    expect(find.text('收起中间过程'), findsOneWidget);

    // 点击:收起展开态并滚回折叠条
    await tester.tap(find.text('收起中间过程'));
    await tester.pumpAndSettle();
    expect(u.runOpen, false);
    expect(pillOpacity(), 0);
    expect(scroll.offset, lessThan(60));
  });
}
