import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/widgets/chip_strip.dart';

import 'support/fake_server.dart';

// ChipStrip(横排 chip 区外壳)/ PendingChip(图标+内容+移除钮胶囊)纯组件测试

Widget _wrap(Widget child) => MaterialApp(
  home: Scaffold(body: Center(child: child)),
);

Padding _stripPadding(WidgetTester tester) => tester.widget<Padding>(
  find.ancestor(of: find.byType(ListView), matching: find.byType(Padding)),
);

void main() {
  tearDown(resetTestEnv);
  group('ChipStrip', () {
    testWidgets('itemCount 0:空 ListView 正常渲染不报错,默认 padding (2,2,2,6)', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(ChipStrip(itemCount: 0, itemBuilder: (_, _) => const SizedBox())),
      );
      expect(tester.takeException(), isNull);
      expect(
        _stripPadding(tester).padding,
        const EdgeInsets.fromLTRB(2, 2, 2, 6),
      );
    });

    testWidgets('padding 可调:排队条只留 top 8', (tester) async {
      await tester.pumpWidget(
        _wrap(
          ChipStrip(
            padding: const EdgeInsets.only(top: 8),
            itemCount: 1,
            itemBuilder: (_, _) => const SizedBox(width: 10, height: 40),
          ),
        ),
      );
      expect(_stripPadding(tester).padding, const EdgeInsets.only(top: 8));
    });
  });

  group('PendingChip', () {
    testWidgets('长文字:chip 宽度封顶 maxWidth、不溢出,移除钮仍在', (tester) async {
      tester.view.physicalSize = const Size(360, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _wrap(
          PendingChip(
            maxWidth: 240,
            icon: Icons.description_outlined,
            onRemove: () {},
            child: Text(
              '很长的待发文件名' * 40,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull); // 省略号失效的话 Row 会溢出抛异常
      expect(
        tester.getSize(find.byType(PendingChip)).width,
        lessThanOrEqualTo(240),
      );
      expect(find.byTooltip('移除'), findsOneWidget);
    });

    testWidgets('无 onTap:点内容区不触发任何回调,点 ✕ 触发 onRemove', (tester) async {
      var removed = 0;
      await tester.pumpWidget(
        _wrap(
          PendingChip(
            maxWidth: 240,
            icon: Icons.description_outlined,
            onRemove: () => removed++,
            child: const Text('a.pdf'),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('a.pdf'));
      await tester.pump();
      expect(removed, 0);
      await tester.tap(find.byTooltip('移除'));
      await tester.pump();
      expect(removed, 1);
    });

    testWidgets('有 onTap:点文字区触发 onTap 而非 onRemove,点 ✕ 才 onRemove', (
      tester,
    ) async {
      var tapped = 0;
      var removed = 0;
      await tester.pumpWidget(
        _wrap(
          PendingChip(
            maxWidth: 240,
            icon: Icons.format_quote_rounded,
            onTap: () => tapped++,
            onRemove: () => removed++,
            child: const Text('引用片段'),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('引用片段'));
      await tester.pump();
      expect(tapped, 1);
      expect(removed, 0);
      await tester.tap(find.byTooltip('移除'));
      await tester.pump();
      expect(tapped, 1);
      expect(removed, 1);
    });
  });
}
