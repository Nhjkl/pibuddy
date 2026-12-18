import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/main.dart' show PiBuddyApp;
import 'package:pibuddy_app/settings.dart';
import 'package:pibuddy_app/store.dart';
import 'package:pibuddy_app/widgets/chat_screen.dart';
import 'package:pibuddy_app/widgets/history_skeleton.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_server.dart';

/// 从新会话切到历史会话:快照回来之前 transcript 为空,原来停在新会话空态像是卡住;
/// 现在用骨架屏占位,快照落位后撤下。空历史 / 减少动画 / 载入失败各有分支。
class _FakeApi extends Api {
  _FakeApi(super.serverUrl, super.token);

  Completer<Map<String, dynamic>>? gate; // 挂住 /messages,模拟慢网
  bool fail = false; // /messages 直接抛错,模拟服务端不可达

  @override
  Future<Map<String, dynamic>> get(
    String path, [
    Map<String, String>? q,
    Duration timeout = const Duration(seconds: 10),
  ]) async {
    if (path.endsWith('/messages')) {
      if (fail) throw Exception('网络不可达');
      return gate?.future ?? {'messages': []};
    }
    return {};
  }

  @override
  Future<Map<String, dynamic>> post(
    String path, [
    Map<String, dynamic>? body,
    Duration timeout = const Duration(seconds: 10),
  ]) async => {};

  @override
  ({Stream<Map<String, dynamic>> events, Future<void> Function() cancel})
  events(String sessionId, {bool lite = false}) =>
      (events: const Stream<Map<String, dynamic>>.empty(), cancel: () async {});
}

const _twoTurns = {
  'messages': [
    {'role': 'user', 'text': '历史提问', 'ts': 1},
    {'role': 'assistant', 'text': '历史回答正文', 'ts': 2},
  ],
};

void main() {
  setUp(resetTestEnv);
  tearDown(resetTestEnv);

  Future<(ChatController, _FakeApi)> host(
    WidgetTester tester, {
    bool reduceMotion = false,
  }) async {
    // 预置一台服务器:否则 load() 判定 needsSetup 并把设置页推到聊天页上面。
    // 用 setMockInitialValues 保留 flutter_test 的 HTTP 400 mock:启动链探测
    // 请求拿 ApiException 干净收敛,不挂真 socket 等 10s 超时(pending timer)。
    SharedPreferences.setMockInitialValues({
      K.servers: jsonEncode([
        ServerProfile(
          id: 'a',
          name: '测试',
          serverUrl: 'http://127.0.0.1:1',
          token: 'x',
          cwd: '/',
        ).toJson(),
      ]),
      K.activeServerId: 'a',
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: PiBuddyApp.light,
        home: Builder(
          // 只改 disableAnimations,保留真实视口尺寸(骨架按屏宽算假气泡宽度)
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(disableAnimations: reduceMotion),
            child: const ChatScreen(),
          ),
        ),
      ),
    );
    // 等 load()/applySettings 跑完(期间会换成真 Api、恢复上次会话),再换成假的
    await tester.pumpAndSettle();
    final st = tester.state(find.byType(ChatScreen)) as dynamic;
    final c = st.c as ChatController;
    final fake = _FakeApi(c.settings.serverUrl, c.settings.token);
    c.api = fake;
    return (c, fake);
  }

  /// ChatController._notify 是微任务合并的:通知落在 pump 的帧之后,再 pump 一帧才重建
  Future<void> twoPumps(WidgetTester tester) async {
    await tester.pump();
    await tester.pump();
  }

  testWidgets('切到历史会话:快照回来前显示骨架屏而非新会话空态,回来后撤下', (tester) async {
    final (c, fake) = await host(tester);
    fake.gate = Completer();
    expect(find.byType(HistorySkeleton), findsNothing, reason: '新会话不显示骨架屏');

    final opening = c.useSession('s1', '历史会话'); // 不 await:快照还挂着
    await twoPumps(tester);
    expect(c.loadingHistory, isTrue);
    expect(find.byType(HistorySkeleton), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(HistorySkeleton),
        matching: find.byType(ShaderMask),
      ),
      findsWidgets,
      reason: '微光动画在跑',
    );
    expect(
      find.textContaining('你的 AI 编程助手'),
      findsNothing,
      reason: '不该停在新会话空态',
    );

    fake.gate!.complete(_twoTurns);
    await opening;
    await tester.pumpAndSettle();
    expect(c.loadingHistory, isFalse);
    expect(find.byType(HistorySkeleton), findsNothing);
    expect(find.textContaining('历史回答正文'), findsOneWidget);
  });

  testWidgets('空历史会话(还没发过消息):快照回来后骨架屏撤下,回到空态', (tester) async {
    final (c, fake) = await host(tester);
    fake.gate = Completer();
    final opening = c.useSession('s1', '空会话');
    await twoPumps(tester);
    expect(find.byType(HistorySkeleton), findsOneWidget);

    fake.gate!.complete({'messages': []});
    await opening;
    await tester.pumpAndSettle();
    expect(
      find.byType(HistorySkeleton),
      findsNothing,
      reason: 'loadingHistory 翻 false 要触发整页重建',
    );
    expect(find.textContaining('你的 AI 编程助手'), findsOneWidget);
  });

  testWidgets('系统"减少动画":骨架屏静态呈现,不起微光', (tester) async {
    final (c, fake) = await host(tester, reduceMotion: true);
    fake.gate = Completer();
    final opening = c.useSession('s1', '历史会话');
    await twoPumps(tester);
    expect(find.byType(HistorySkeleton), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(HistorySkeleton),
        matching: find.byType(ShaderMask),
      ),
      findsNothing,
    );
    fake.gate!.complete(_twoTurns);
    await opening;
  });

  testWidgets('快照重试耗尽:空态顶部给出"载入失败 · 重试",重试成功后撤下', (tester) async {
    final (c, fake) = await host(tester);
    c.resyncBackoffMs = 1; // 退避缩到毫秒级,pumpAndSettle 内跑完 6 次
    fake.fail = true;
    await c.useSession('s1', '历史会话');
    await tester.pumpAndSettle();
    expect(c.historyFailed, isTrue);
    expect(find.text('历史消息载入失败'), findsOneWidget);
    expect(find.byType(HistorySkeleton), findsNothing, reason: '失败态不再假装在载入');

    fake.fail = false;
    fake.gate = Completer();
    await tester.tap(find.text('重试'));
    await twoPumps(tester);
    expect(c.historyFailed, isFalse);
    expect(find.byType(HistorySkeleton), findsOneWidget, reason: '重试期间回到骨架屏');
    fake.gate!.complete(_twoTurns);
    await tester.pumpAndSettle();
    expect(find.textContaining('历史回答正文'), findsOneWidget);
  });
}
