import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/tokens.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';
import 'package:pibuddy_app/widgets/input_bar.dart';

import 'support/fake_server.dart';

// 主聊天输入卡的插话条:忙时可见,chip 直发固定文本不动草稿,
// 待送达计数跟随服务端 queue.s / hello.steering;气泡 tag 区分待送达/已交付。

void main() {
  initTestEnv();

  /// 真会话(懒创建走完,sessionId 就绪):插话与 queue 事件都要有会话可挂
  Future<(FakeServer, ChatController)> startSession(WidgetTester t) async {
    late FakeServer s;
    late ChatController c;
    await t.runAsync(() async {
      s = await FakeServer.start();
      c = ctrlFor(s);
      await c.useSession('s1', 's1');
      await until(() => s.hits.contains('GET /api/sessions/s1/messages'));
      // 预拉技能列表:TTL 变 fresh,输入面板 post-frame 的 ensureSkills 不再发请求,
      // 免留 10s 超时 Timer(挂起 Timer 会让 testWidgets 判负)
      await c.ensureSkills();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    addTearDown(
      () async => t.runAsync(() async {
        c.dispose();
        await s.close();
      }),
    );
    return (s, c);
  }

  Future<void> pumpBar(WidgetTester t, ChatController c) => t.pumpWidget(
    MaterialApp(
      theme: ThemeData(extensions: [Palette.light]),
      home: Scaffold(
        body: ListenableBuilder(listenable: c, builder: (_, _) => InputBar(c)),
      ),
    ),
  );

  Map<String, dynamic> lastMessageBody(FakeServer s) =>
      s.bodies.lastWhere((b) => b.path.endsWith('/message')).body;

  testWidgets('空闲不显示插话条;忙时点 chip 直发 steer,不动草稿', (t) async {
    final (s, c) = await startSession(t);
    await pumpBar(t, c);
    expect(find.text('进度?'), findsNothing);

    c.busy = true;
    c.notifyListeners();
    await t.pump();
    expect(find.text('进度?'), findsOneWidget);
    expect(find.text('继续'), findsOneWidget);

    c.input.text = '草稿不动';
    await t.pump();
    await t.runAsync(() async {
      await t.tap(find.text('进度?'));
      await until(() => s.bodies.any((b) => b.body['text'] == '进度?'));
    });
    final body = lastMessageBody(s);
    expect(body['steer'], isTrue);
    expect(body['text'], '进度?');
    final bubble = c.items.whereType<UserMsg>().last;
    expect(bubble.text, '进度?');
    expect(bubble.steered, isTrue);
    expect(c.input.text, '草稿不动'); // chip 直发不碰输入框
  });

  testWidgets('输入框有字时出现「插话发送」,点按 steer 发送;清空后消失', (t) async {
    final (s, c) = await startSession(t);
    c.busy = true;
    c.input.text = '排队消息';
    await pumpBar(t, c);
    expect(find.text('插话发送'), findsOneWidget);

    await t.runAsync(() async {
      await t.tap(find.text('插话发送'));
      await until(() => s.bodies.any((b) => b.body['text'] == '排队消息'));
    });
    expect(lastMessageBody(s)['steer'], isTrue);

    c.input.clear();
    await t.pump();
    expect(find.text('插话发送'), findsNothing);
  });

  testWidgets('steerPending > 0 显示待送达计数', (t) async {
    final (_, c) = await startSession(t);
    c.busy = true;
    await pumpBar(t, c);
    expect(find.textContaining('条插话待送达'), findsNothing);

    c.steerPending = 2;
    c.notifyListeners();
    await t.pump();
    expect(find.text('2 条插话待送达'), findsOneWidget);
  });

  testWidgets('steered 气泡:回显前「插话·待送达」,回显后「已插入当前轮」', (t) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.items.add(UserMsg('继续推进')..steered = true);
    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: [Palette.light]),
        home: Scaffold(body: TranscriptView(c)),
      ),
    );
    await t.pump();
    expect(find.text('插话·待送达'), findsOneWidget);
    expect(find.text('已插入当前轮'), findsNothing);

    c.transcript.onUserEcho({'text': '继续推进', 'role': 'user'});
    c.notifyListeners(); // 真实路径 _onUserEcho 收尾也 _notify
    await t.pump();
    expect(find.text('已插入当前轮'), findsOneWidget);
    expect(find.text('插话·待送达'), findsNothing);
  });

  test('queue 事件的 s 字段同步 steerPending', () async {
    final server = await FakeServer.start();
    addTearDown(server.close);
    final c = ctrlFor(server);
    addTearDown(c.dispose);
    await c.useSession('s1', 's1');
    await until(() => server.hits.contains('GET /api/sessions/s1/messages'));
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(c.steerPending, 0);
    c.onEvent({'t': 'queue', 'n': 0, 's': 1, 'seq': 1});
    expect(c.steerPending, 1);
  });
}
