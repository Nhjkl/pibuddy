import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/tokens.dart';
import 'package:pibuddy_app/widgets/radial_send_button.dart';

import 'support/fake_server.dart';

void main() {
  initTestEnv();

  Future<void> pump(WidgetTester t, ChatController c) => t.pumpWidget(
    MaterialApp(
      theme: ThemeData(extensions: [Palette.light]),
      home: Scaffold(
        body: Center(
          child: ListenableBuilder(
            listenable: c,
            builder: (_, _) => RadialSendButton(c),
          ),
        ),
      ),
    ),
  );

  Future<(FakeServer, ChatController)> startBusy(WidgetTester t) async {
    late FakeServer s;
    late ChatController c;
    await t.runAsync(() async {
      s = await FakeServer.start();
      c = ctrlFor(s);
      await c.useSession('s1', 's1');
      await until(() => s.hits.contains('GET /api/sessions/s1/messages'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      c.onEvent({'t': 'busy', 'v': true});
    });
    addTearDown(
      () async => t.runAsync(() async {
        c.dispose();
        await s.close();
      }),
    );
    return (s, c);
  }

  testWidgets('忙时输入为空:显示终止按钮,点按直接 POST abort', (t) async {
    final (s, c) = await startBusy(t);
    await pump(t, c);
    expect(find.byIcon(Icons.stop_rounded), findsOneWidget);

    await t.runAsync(() async {
      await t.tap(find.byType(RadialSendButton));
      await until(() => s.hits.contains('POST /api/sessions/s1/abort'));
    });
    expect(s.hits, contains('POST /api/sessions/s1/abort'));
  });

  testWidgets('忙时有输入:点按直接排队发送,长按弹出插话菜单并发送 steer', (t) async {
    final (s, c) = await startBusy(t);
    c.input.text = '排队消息';
    await pump(t, c);
    expect(find.byIcon(Icons.schedule), findsOneWidget);

    await t.runAsync(() async {
      await t.tap(find.byType(RadialSendButton));
      await until(() => s.bodies.any((b) => b.body['text'] == '排队消息'));
    });
    expect(s.bodies.last.body['steer'], isNot(true));

    c.input.text = '插话消息';
    await t.pump();
    await t.longPress(find.byType(RadialSendButton));
    await t.pumpAndSettle();
    expect(find.text('插话发送'), findsOneWidget);
    expect(find.text('终止任务'), findsOneWidget);

    await t.runAsync(() async {
      await t.tap(find.text('插话发送'));
      await until(() => s.bodies.any((b) => b.body['text'] == '插话消息'));
    });
    expect(s.bodies.last.body['steer'], isTrue);
  });
}
