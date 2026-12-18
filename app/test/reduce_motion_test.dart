import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';
import 'package:pibuddy_app/widgets/typing.dart';

import 'support/fake_server.dart';

// A8:系统「减少动画」(MediaQuery.disableAnimations)开启时,
// 打字机直接全文落位、光标/呼吸点为静态,不跑任何动画。

class _RmWrapper extends StatelessWidget {
  final Widget child;
  const _RmWrapper(this.child);
  @override
  Widget build(BuildContext context) {
    return MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: true),
      child: child,
    );
  }
}

void main() {
  tearDown(resetTestEnv);
  testWidgets('减少动画:Typewriter 流式中也立即全文落位', (tester) async {
    final shown = <String>[];
    await tester.pumpWidget(
      _RmWrapper(
        MaterialApp(
          home: Scaffold(
            body: Typewriter(
              text: '这句回答不用逐字打出',
              streaming: true,
              onGrow: () => shown.add('tick'),
              builder: (text) => Text(text),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('这句回答不用逐字打出'), findsOneWidget);
    // 全文落位后不应再有增量回调
    final n = shown.length;
    await tester.pump(const Duration(milliseconds: 300));
    expect(shown.length, n);
  });

  testWidgets('减少动画:流式光标为静态(无重复重建)', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.items.add(
      AssistantMsg()
        ..streaming = true
        ..text = '正在流式输出的内容',
    );
    await tester.pumpWidget(
      _RmWrapper(MaterialApp(home: Scaffold(body: TranscriptView(c)))),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('正在流式输出的内容'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.takeException(), isNull);
  });
}
