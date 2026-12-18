import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/main.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/tokens.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';
import 'package:pibuddy_app/widgets/typing.dart';

import 'support/fake_server.dart';

void main() {
  tearDown(resetTestEnv);
  bool isType(Widget w, String name) => w.runtimeType.toString() == name;

  Future<void> pumpTurn(WidgetTester tester, AssistantMsg m) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.items.add(UserMsg('q'));
    c.items.add(m);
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

  testWidgets('详细模式流式中无文本:不出空气泡与三点(活动归折叠条)', (tester) async {
    final m = AssistantMsg()
      ..streaming = true
      ..thinking = 't';
    await pumpTurn(tester, m);
    expect(
      find.byWidgetPredicate((w) => isType(w, '_CompactDots')),
      findsNothing,
    );
    expect(find.byWidgetPredicate((w) => isType(w, '_Caret')), findsNothing);
  });

  testWidgets('简洁模式流式中无文本:答案卡显示三点呼吸,不出光标', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.settings.compact = true;
    final m = AssistantMsg()
      ..streaming = true
      ..thinking = 't';
    c.items.add(UserMsg('q'));
    c.items.add(m);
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
    expect(
      find.byWidgetPredicate((w) => isType(w, '_CompactDots')),
      findsOneWidget,
    );
    expect(find.byWidgetPredicate((w) => isType(w, '_Caret')), findsNothing);
  });

  testWidgets('流式中有文本:文末带呼吸光标,不出三点', (tester) async {
    final m = AssistantMsg()
      ..streaming = true
      ..text = '部分回答';
    await pumpTurn(tester, m);
    // mount 时文本已存在 → 直接落位(历史恢复/重建不重打)
    expect(find.textContaining('部分回答'), findsWidgets);
    expect(find.byWidgetPredicate((w) => isType(w, '_Caret')), findsOneWidget);
    expect(
      find.byWidgetPredicate((w) => isType(w, '_CompactDots')),
      findsNothing,
    );
  });

  testWidgets('打字机:mount 后新到的 delta 逐帧打字,单调增长到全文', (tester) async {
    final full = '一二三四五六七八九十' * 6; // 60 字
    final seen = <String>[];
    var text = '';
    late StateSetter setOuter;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              setOuter = setState;
              return _TypewriterProbe(text: text, onShown: seen.add);
            },
          ),
        ),
      ),
    );
    expect(seen.last, '');
    // 模拟流式 delta 到达
    setOuter(() => text = full);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pump(const Duration(milliseconds: 60));
    final mid = seen.last;
    expect(mid.length, greaterThan(0));
    expect(mid.length, lessThan(full.length));
    expect(full.startsWith(mid), isTrue); // 只显示前缀
    await tester.pump(const Duration(seconds: 1));
    expect(seen.last, full);
    // 单调不减
    for (var i = 1; i < seen.length; i++) {
      expect(seen[i].length, greaterThanOrEqualTo(seen[i - 1].length));
    }
  });

  testWidgets('流式结束:三点与光标都消失', (tester) async {
    final m = AssistantMsg()
      ..streaming = false
      ..text = '完整回答';
    await pumpTurn(tester, m);
    expect(
      find.byWidgetPredicate(
        (w) => isType(w, '_CompactDots') || isType(w, '_Caret'),
      ),
      findsNothing,
    );
  });

  test('主题:深浅两套 Palette 都挂进 ThemeData', () {
    final dark = buildTheme(Brightness.dark);
    final light = buildTheme(Brightness.light);
    expect(dark.extension<Palette>(), same(Palette.dark));
    expect(light.extension<Palette>(), same(Palette.light));
    expect(dark.brightness, Brightness.dark);
    expect(light.brightness, Brightness.light);
    expect(dark.colorScheme.primary, Palette.dark.accent);
    expect(light.colorScheme.primary, Palette.light.accent);
  });

  test('主题偏好:字符串与 ThemeMode 双向转换,未知值/老的 system 回落到深色', () {
    for (final m in [ThemeMode.light, ThemeMode.dark]) {
      expect(parseThemeMode(themeModeKey(m)), m);
    }
    expect(parseThemeMode(null), ThemeMode.dark);
    expect(parseThemeMode('nonsense'), ThemeMode.dark);
    expect(parseThemeMode('system'), ThemeMode.dark);
    expect(themeModeKey(ThemeMode.system), 'dark');
  });
}

/// 记录每次 build 时打字机给出的文本
class _TypewriterProbe extends StatelessWidget {
  final String text;
  final void Function(String) onShown;
  const _TypewriterProbe({required this.text, required this.onShown});
  @override
  Widget build(BuildContext context) => Typewriter(
    text: text,
    streaming: true,
    builder: (shown) {
      onShown(shown);
      return Text(shown);
    },
  );
}
