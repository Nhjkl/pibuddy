// CircleIconButton:圆钮骨架(44 热区 + 40 圆 + 图标 + tooltip)的独立回归
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/widgets/circle_icon_button.dart';

import 'support/fake_server.dart';

void main() {
  tearDown(resetTestEnv);
  Widget host(Widget child) => MaterialApp(home: Scaffold(body: child));

  testWidgets('渲染图标与 tooltip 文案,触发模式默认 manual', (tester) async {
    await tester.pumpWidget(
      host(
        CircleIconButton(
          icon: Icons.add_comment_outlined,
          iconSize: 20,
          tooltip: '新会话（长按临时会话）',
          onTap: () {},
        ),
      ),
    );
    expect(find.byIcon(Icons.add_comment_outlined), findsOneWidget);
    expect(find.byTooltip('新会话（长按临时会话）'), findsOneWidget);
    final tooltip = tester.widget<Tooltip>(find.byType(Tooltip));
    expect(tooltip.message, '新会话（长按临时会话）');
    expect(tooltip.triggerMode, TooltipTriggerMode.manual);
  });

  testWidgets('tap 触发 onTap,长按触发 onLongPress;未传长按则长按不炸也不误触', (tester) async {
    var taps = 0;
    var longs = 0;
    await tester.pumpWidget(
      host(
        Column(
          children: [
            CircleIconButton(
              icon: Icons.add,
              iconSize: 20,
              tooltip: '带长按',
              onTap: () => taps++,
              onLongPress: () => longs++,
            ),
            CircleIconButton(
              icon: Icons.remove,
              iconSize: 20,
              tooltip: '无长按',
              onTap: () => taps++,
            ),
          ],
        ),
      ),
    );
    await tester.tap(find.byIcon(Icons.add));
    await tester.pump();
    expect(taps, 1);
    expect(longs, 0);
    await tester.longPress(find.byIcon(Icons.add));
    await tester.pump();
    expect(taps, 1);
    expect(longs, 1);

    // 没传 onLongPress:长按不抛错(InkResponse 语义下指针抬起是否计 tap 不锁定)
    await tester.longPress(find.byIcon(Icons.remove));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(longs, 1); // 长按计数仍只来自第一个钮
  });

  testWidgets('尺寸:Ink 40×40 正圆,外层热区 44×44', (tester) async {
    await tester.pumpWidget(
      host(
        CircleIconButton(
          icon: Icons.add,
          iconSize: 20,
          tooltip: '尺寸',
          onTap: () {},
        ),
      ),
    );
    expect(tester.getSize(find.byType(Ink)), const Size(40, 40));
    final deco =
        tester.widget<Ink>(find.byType(Ink)).decoration as BoxDecoration;
    expect(deco.shape, BoxShape.circle);
    final hotZone = find.byWidgetPredicate(
      (w) => w is SizedBox && w.width == 44.0 && w.height == 44.0,
    );
    expect(hotZone, findsOneWidget);
    expect(tester.getSize(hotZone), const Size(44, 44));
  });
}
