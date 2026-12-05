import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/main.dart' show PiBuddyApp;
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';

// 主题切换即时生效:切深浅外观后,块缓存(_wCache)按"内容指纹+亮度"失效,
// _MemoMarkdown 按 data+亮度+样式表三重判新旧,且 p/列表/表格色显式绑定 cs.onSurface
// (不依赖 fromTheme 默认色),气泡立即重烘 palette,不再需要点伸缩按钮才变色。

RichText answerRich(WidgetTester tester) {
  return tester
      .widgetList<RichText>(find.byType(RichText))
      .firstWhere((r) => r.text.toPlainText().contains('回答内容'));
}

void main() {
  testWidgets('切换深浅主题:答案气泡文字颜色立即跟随,无需交互触发', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.items.add(
      AssistantMsg()
        ..streaming = false
        ..text = '回答内容:validator 缺失。',
    );

    Widget host(ThemeMode mode) => MaterialApp(
      // 用应用真实主题(自定义 Palette 扩展);裸 MaterialApp 深浅默认色相同,区分不出
      theme: PiBuddyApp.light,
      darkTheme: PiBuddyApp.dark,
      themeMode: mode,
      // 故意保留 MaterialApp 默认的主题渐变动画(200ms):真机复现的正是动画中途
      // (亮度刚翻转那一帧)把插值色烘进块缓存、之后被短路永久停留的问题
      home: Scaffold(body: TranscriptView(c)),
    );

    await tester.pumpWidget(host(ThemeMode.light));
    await tester.pump();
    final lightColor = answerRich(tester).text.style?.color;
    expect(lightColor, PiBuddyApp.light.colorScheme.onSurface);

    await tester.pumpWidget(host(ThemeMode.dark));
    await tester.pump(); // 动画起点(仍是浅色)
    await tester.pump(const Duration(milliseconds: 120)); // 过半:亮度已翻转,颜色仍是插值中间态
    await tester.pumpAndSettle(); // 动画走完
    final darkColor = answerRich(tester).text.style?.color;
    expect(
      darkColor,
      PiBuddyApp.dark.colorScheme.onSurface,
      reason: '动画走完后应是深色主题的最终色,不能停在渐变中途烘进的插值色',
    );

    await tester.pumpWidget(host(ThemeMode.light));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pumpAndSettle();
    expect(
      answerRich(tester).text.style?.color,
      PiBuddyApp.light.colorScheme.onSurface,
      reason: '切回浅色后应恢复原色(往返一致性)',
    );
  });
}
