import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/widgets/ask_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 决策卡(ask_user)客户端闭环:
/// SSE ui_request/ui_resolve → pendingReq;快照 pendingUi 恢复;seq 门免疫重放;
/// answerUi 乐观摘卡 + 410 静默 + 失败恢复;✕/自定义路径;全局流 bgAsks 警示点数据源。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  SharedPreferences.setMockInitialValues({});

  HttpResponse? sseRes;
  HttpResponse? gRes;
  final posts = <({String path, Map<String, dynamic> body})>[];
  final gets = <String>[]; // GET 请求路径,回跳测试用
  int uiResponseStatus = 200; // 每个用例自设

  Future<void> push(Map<String, dynamic> ev) async {
    sseRes!.add(utf8.encode('data: ${jsonEncode(ev)}\n\n'));
    await sseRes!.flush();
  }

  Future<void> pushG(Map<String, dynamic> ev) async {
    gRes!.add(utf8.encode('data: ${jsonEncode(ev)}\n\n'));
    await gRes!.flush();
  }

  setUp(() async {
    sseRes = null;
    gRes = null;
    posts.clear();
    gets.clear();
    uiResponseStatus = 200;
  });

  Future<HttpServer> startServer({Map<String, dynamic>? snapshot}) async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((req) async {
      final path = req.uri.path;
      if (path == '/api/sessions/s9/events') {
        final res = req.response
          ..headers.contentType = ContentType('text', 'event-stream')
          ..bufferOutput = false;
        sseRes = res;
        res.add(utf8.encode(
          'data: ${jsonEncode({'t': 'hello', 'busy': false, 'queued': 0, 'lastSeq': 5})}\n\n',
        ));
        await res.flush();
      } else if (path == '/api/events') {
        final res = req.response
          ..headers.contentType = ContentType('text', 'event-stream')
          ..bufferOutput = false;
        gRes = res;
        await res.flush();
      } else if (path.endsWith('/messages')) {
        await json2(req, snapshot ?? {'messages': [], 'lastSeq': 5, 'running': false, 'queued': 0});
      } else if (path == '/api/sessions' && req.method == 'GET') {
        gets.add(req.uri.toString());
        await json2(req, {
          'sessions': [
            {'id': 'bg1', 'name': '后台会话', 'path': '/w/.pi/sessions/bg1.jsonl', 'cwd': '/w'},
            {'id': 's9', 'name': '本会话', 'path': '/w/.pi/sessions/s9.jsonl', 'cwd': '/w'},
          ],
        });
      } else if (path == '/api/sessions' && req.method == 'POST') {
        posts.add((path: path, body: (jsonDecode(await utf8.decoder.bind(req).join()) as Map).cast<String, dynamic>()));
        await json2(req, {'id': 'bg1', 'running': false});
      } else if (path.endsWith('/ui_response') && req.method == 'POST') {
        final raw = await utf8.decoder.bind(req).join();
        posts.add((path: path, body: (jsonDecode(raw) as Map).cast<String, dynamic>()));
        req.response.statusCode = uiResponseStatus;
        await json2(req, {'ok': true});
      } else {
        await json2(req, <String, dynamic>{});
      }
    });
    return server;
  }

  Future<ChatController> attach(HttpServer server) async {
    final c = ChatController();
    c.settings.serverUrl = 'http://127.0.0.1:${server.port}';
    c.settings.token = 't';
    // 走真实入口:applySettings 建 Api + 连全局流(/api/events),全局流测试才连得上
    await c.applySettings();
    await c.useSession('s9', '测试会话');
    await Future<void>.delayed(const Duration(milliseconds: 80));
    return c;
  }

  test('ui_request 出卡 → ui_resolve 摘卡;seq≤lastSeq 的重放丢弃', () async {
    final server = await startServer();
    addTearDown(server.close);
    final c = await attach(server);
    addTearDown(c.dispose);

    await push({'t': 'ui_request', 'req': _req('r1'), 'seq': 8});
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(c.pendingReq?.id, 'r1');
    expect(c.pendingReq?.options, ['staging', 'production']);

    await push({'t': 'ui_resolve', 'id': 'r1'});
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(c.pendingReq, isNull);

    // 重放保护:seq 门内(≤lastSeq=5)的 ui_request 不出卡
    await push({'t': 'ui_request', 'req': _req('r1'), 'seq': 5});
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(c.pendingReq, isNull);
  });

  test('快照 pendingUi:断线重连/重进会话恢复挂起卡', () async {
    final snapshot = {
      'messages': <Map<String, dynamic>>[],
      'lastSeq': 5,
      'running': false,
      'queued': 0,
      'pendingUi': [_req('r1')],
    };
    final server = await startServer(snapshot: snapshot);
    addTearDown(server.close);
    final c = await attach(server);
    addTearDown(c.dispose);
    // attach 时 GET messages 带 pendingUi → 决策卡恢复
    expect(c.pendingReq?.id, 'r1');
  });

  test('answerUi 乐观摘卡;410 静默;500 恢复卡片+提示', () async {
    final server = await startServer();
    addTearDown(server.close);
    final c = await attach(server);
    addTearDown(c.dispose);

    await push({'t': 'ui_request', 'req': _req('r1'), 'seq': 8});
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await c.answerUi('  staging  ');
    expect(posts.single.body, {'id': 'r1', 'value': 'staging'}); // AC-08 trim
    expect(c.pendingReq, isNull); // 乐观摘卡

    // 500:卡片恢复 + 提示重试
    uiResponseStatus = 500;
    await push({'t': 'ui_request', 'req': _req('r2'), 'seq': 12});
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await c.answerUi('x');
    expect(c.pendingReq?.id, 'r2'); // 恢复原卡
    expect(c.notice?.text, contains('HTTP 500'));

    // 410:另一端已处理,静默
    uiResponseStatus = 410;
    await push({'t': 'ui_request', 'req': _req('r3'), 'seq': 16});
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await c.answerUi('y');
    expect(c.pendingReq, isNull);
    expect(c.notice?.text, isNot(contains('HTTP 410')));
  });

  test('cancelUi:cancelled:true 路径,✕ 无二次确认', () async {
    final server = await startServer();
    addTearDown(server.close);
    final c = await attach(server);
    addTearDown(c.dispose);
    await push({'t': 'ui_request', 'req': _req('r1'), 'seq': 8});
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await c.cancelUi();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(posts.single.body, {'id': 'r1', 'cancelled': true});
    expect(c.pendingReq, isNull);
  });

  test('切会话清卡:决策卡属于会话,不串台', () async {
    final server = await startServer();
    addTearDown(server.close);
    final c = await attach(server);
    addTearDown(c.dispose);
    await push({'t': 'ui_request', 'req': _req('r1'), 'seq': 8});
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(c.pendingReq, isNotNull);
    // 切到新会话(空快照)→ 决策卡不跟着走;切回旧会话由快照恢复
    await c.useSession('s10', '另一个会话');
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(c.pendingReq, isNull);
  });

  test('openAsk 通知回跳:按 cwd+path 重开会话并切换;本会话 payload 直接忽略', () async {
    final server = await startServer();
    addTearDown(server.close);
    final c = await attach(server);
    addTearDown(c.dispose);

    // 本会话 payload:直接忽略,不发任何请求
    await c.openAsk('s9|q9|/w|/w/.pi/sessions/s9.jsonl');
    expect(gets, isEmpty);
    expect(posts, isEmpty);

    // 后台会话 payload:GET 列表 → POST {cwd,path} → useSession 切换
    await c.openAsk('bg1|q1|/w|/w/.pi/sessions/bg1.jsonl');
    expect(gets.single.contains('cwd=%2Fw'), isTrue); // /api/sessions?cwd=/w
    expect(posts.single.body, {'cwd': '/w', 'path': '/w/.pi/sessions/bg1.jsonl'});
    expect(c.sessionId, 'bg1'); // stub POST 返回新 id
    expect(c.sessionName, '后台会话');
  });

  test('全局流:后台会话 ui_request 进 bgAsks,ui_resolve/task_done 摘除;本会话不进', () async {
    final server = await startServer();
    addTearDown(server.close);
    final c = await attach(server);
    addTearDown(c.dispose);

    await pushG({'t': 'ui_request', 'id': 'other1', 'reqId': 'q1', 'title': '选哪个?', 'cwd': '/w', 'path': '/w/.pi/sessions/other1.jsonl'});
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(c.bgAsks['other1'], '选哪个?');
    expect(c.bgAskMeta['other1'], {
      'reqId': 'q1',
      'cwd': '/w',
      'path': '/w/.pi/sessions/other1.jsonl',
    }); // 通知回跳凭据

    // 当前会话的卡不进 bgAsks(自己正看着)
    await pushG({'t': 'ui_request', 'id': 's9', 'reqId': 'q2', 'title': '本会话'});
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(c.bgAsks.containsKey('s9'), isFalse);

    await pushG({'t': 'ui_resolve', 'id': 'other1', 'reqId': 'q1'});
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(c.bgAsks.containsKey('other1'), isFalse);
    expect(c.bgAskMeta.containsKey('other1'), isFalse); // 凭据同步摘除

    // task_done 兜底摘除
    await pushG({'t': 'ui_request', 'id': 'other2', 'reqId': 'q3', 'title': 't'});
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await pushG({'t': 'task_done', 'id': 'other2', 'name': 'x'});
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(c.bgAsks.containsKey('other2'), isFalse);
  });

  test('task_done 托盘通知:带凭据可回跳;name 缺失按列表反查', () async {
    final server = await startServer();
    addTearDown(server.close);
    final c = await attach(server);
    addTearDown(c.dispose);

    // 新服务端:task_done 带 name/path → 托盘条目带回跳凭据
    await pushG({'t': 'task_done', 'id': 'bg1', 'cwd': '/w', 'name': '后台会话', 'path': '/w/.pi/sessions/bg1.jsonl'});
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(c.notices.length, 1);
    final n = c.notices.single;
    expect(n.name, '后台会话');
    expect((n.sid, n.cwd, n.path), ('bg1', '/w', '/w/.pi/sessions/bg1.jsonl'));

    // 「查看」回跳:GET 列表 → POST {cwd,path} → 切到该会话(进入即清同会话未读)
    await c.openSession(sid: 'bg1', cwd: '/w', path: '/w/.pi/sessions/bg1.jsonl');
    expect(posts.single.body, {'cwd': '/w', 'path': '/w/.pi/sessions/bg1.jsonl'});
    expect(c.sessionId, 'bg1');
    expect(c.notices, isEmpty, reason: '进入会话即清该会话未读');

    // 老服务端:不带 name/path → 按列表反查名字,仍可凭 sid+cwd 跳(id 匹配)
    await c.useSession('s9', '测试会话'); // 回到 s9:bg1 不再是当前会话,task_done 才会提醒
    await Future<void>.delayed(const Duration(milliseconds: 80));
    gets.clear();
    posts.clear();
    await pushG({'t': 'task_done', 'id': 'bg1', 'cwd': '/w'});
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(c.notices.single.name, '后台会话'); // 反查拿到 bg1 的名字
    expect(c.notices.single.path, isNull);
    await c.openSession(sid: 'bg1', cwd: '/w');
    expect(gets.length, 2); // 反查名字一次 + 回跳列表一次
    expect(gets.last.contains('cwd=%2Fw'), isTrue);
    expect(posts.single.body, {'cwd': '/w', 'path': '/w/.pi/sessions/bg1.jsonl'});
    expect(c.sessionId, 'bg1');
  });

  /// [settle]=false 给带倒计时的卡:ticker 常驻时 pumpAndSettle 永不收敛,改走定长 pump
  Future<({HttpServer server, ChatController c})> bootWithCard(
    WidgetTester tester,
    String id, {
    int seq = 8,
    Map<String, dynamic>? req,
    bool settle = true,
  }) async {
    late HttpServer server;
    late ChatController c;
    await tester.runAsync(() async {
      server = await startServer();
      c = await attach(server);
      await push({'t': 'ui_request', 'req': req ?? _req(id), 'seq': seq});
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    addTearDown(() => tester.runAsync(() => server.close()));
    addTearDown(c.dispose);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: AskCard(c))));
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300)); // 入场动画走完
    }
    return (server: server, c: c);
  }

  testWidgets('AskCard:✕ 取消无确认,POST cancelled;标题/选项/背景渲染', (tester) async {
    final (:server, :c) = await bootWithCard(tester, 'r1');
    expect(find.text('部署到哪个环境?'), findsOneWidget);
    expect(find.text('背景说明'), findsOneWidget);
    expect(find.text('staging'), findsOneWidget);
    // ✕ 取消:无确认框直接发 cancelled(乐观摘卡不等网络);每用例首个 tap,手势干净
    await tester.runAsync(() async {
      await tester.tap(find.byIcon(Icons.close));
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    expect(c.pendingReq, isNull);
    expect(posts.single.body, {'id': 'r1', 'cancelled': true});
  });

  testWidgets('AskCard:自定义展开/空白禁发/trim 发送', (tester) async {
    final (:server, :c) = await bootWithCard(tester, 'r1');
    // 自定义入口 tap(用例首个 tap)→ 输入 → 发送按钮 tap → POST;中途无任何应答,无污染
    await tester.runAsync(() async {
      await tester.tap(find.text('自定义回答'));
      await tester.pumpAndSettle();
      // 空白禁发送:按钮禁用
      expect(
        tester
            .widget<IconButton>(
              find.ancestor(
                of: find.byIcon(Icons.arrow_upward_rounded),
                matching: find.byType(IconButton),
              ),
            )
            .onPressed,
        isNull,
      );
      await tester.enterText(find.byType(TextField), '  影子表灰度  ');
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    expect(c.pendingReq, isNull);
    expect(posts.single.body, {'id': 'r1', 'value': '影子表灰度'}); // AC-08 trim
  });

  testWidgets('AskCard:点选项即应答', (tester) async {
    final (:server, :c) = await bootWithCard(tester, 'r1');
    await tester.runAsync(() async {
      await tester.tap(find.text('staging'));
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    expect(c.pendingReq, isNull);
    expect(posts.single.body, {'id': 'r1', 'value': 'staging'});
  });

  test('ui_resolve(auto) 延迟 450ms 摘卡(推荐行闪选中可见);ui_hold → pendingReqHeld', () async {
    final server = await startServer();
    addTearDown(server.close);
    final c = await attach(server);
    addTearDown(c.dispose);
    await push({'t': 'ui_request', 'req': _autoReq('r1'), 'seq': 8});
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(c.pendingReq?.id, 'r1');
    expect(c.pendingReqLive, isTrue); // 现场到达:倒计时从满格起
    expect(c.pendingReqHeld, isFalse);

    // 另一端碰了卡:服务端撤倒计时 → 本机一起停表
    await push({'t': 'ui_hold', 'id': 'r1'});
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(c.pendingReqHeld, isTrue);
    expect(c.pendingReq, isNotNull); // 不摘卡,等用户

    // 服务端到点自动应答:先停 450ms 让"选了哪个"看得见,再收
    await push({'t': 'ui_resolve', 'id': 'r1', 'value': 'staging', 'auto': true});
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(c.pendingReq?.id, 'r1');
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(c.pendingReq, isNull);

    // 非自动 resolve 立即摘,不等
    await push({'t': 'ui_request', 'req': _autoReq('r2'), 'seq': 10});
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await push({'t': 'ui_resolve', 'id': 'r2', 'value': 'production'});
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(c.pendingReq, isNull);
  });

  test('manualUi:POST {id,manual} 只发一次;410 静默;500 提示倒计时可能继续', () async {
    final server = await startServer();
    addTearDown(server.close);
    final c = await attach(server);
    addTearDown(c.dispose);
    await push({'t': 'ui_request', 'req': _autoReq('r1'), 'seq': 8});
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await c.manualUi();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(posts.single.body, {'id': 'r1', 'manual': true});
    expect(c.pendingReqHeld, isTrue);
    expect(c.pendingReq, isNotNull);
    await c.manualUi(); // 已是手动:不重复发
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(posts.length, 1);

    uiResponseStatus = 410; // 服务端已到期应答:静默,ui_resolve 马上到
    await push({'t': 'ui_request', 'req': _autoReq('r2'), 'seq': 10});
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await c.manualUi();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(c.notice?.text, isNot(contains('410')));

    uiResponseStatus = 500;
    await push({'t': 'ui_request', 'req': _autoReq('r3'), 'seq': 12});
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await c.manualUi();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(c.notice?.text, contains('HTTP 500'));
    expect(c.pendingReq?.id, 'r3'); // 卡不动
  });

  testWidgets('AskCard:倒计时卡=推荐标+秒数+改手动提示;到点闪选中,ui_resolve 不来则兜底 POST auto', (tester) async {
    final (:server, :c) = await bootWithCard(tester, 'r1', req: _autoReq('r1'), settle: false);
    expect(find.text('推荐'), findsOneWidget);
    expect(find.textContaining('秒后按推荐继续'), findsOneWidget);
    expect(find.textContaining('点一下改手动'), findsOneWidget);
    // 快进到倒计时走完:推荐行进入"选中"态,文案变"已按推荐继续",卡先留着等服务端。
    // 在 runAsync 里快进:到期后的兜底 Timer 与 HTTP 都落在真实异步区(fake 区里发起的 I/O 不会回来)
    await tester.runAsync(() async {
      await tester.pump(const Duration(milliseconds: 3100));
      expect(find.text('已按推荐继续'), findsOneWidget);
      expect(find.textContaining('点一下改手动'), findsNothing);
      expect(c.pendingReq?.id, 'r1');
      expect(posts, isEmpty); // 还在等服务端 ui_resolve
      // 1.5s 内 ui_resolve 仍没来(SSE 断了):客户端兜底 POST,带 auto 标记,乐观摘卡
      await Future<void>.delayed(const Duration(milliseconds: 1700));
    });
    expect(c.pendingReq, isNull);
    expect(posts.single.body, {'id': 'r1', 'value': 'staging', 'auto': true});
  });

  testWidgets('AskCard:倒计时卡 — 碰卡身不转手动(C9),真交互(点选项)才撤倒计时', (tester) async {
    final (:server, :c) = await bootWithCard(tester, 'r1', req: _autoReq('r1'), settle: false);
    // C9:碰背景说明文字不再转手动,倒计时继续走
    await tester.runAsync(() async {
      await tester.tap(find.text('背景说明'));
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    expect(posts, isEmpty);
    expect(find.textContaining('秒后按推荐继续'), findsOneWidget);
    // 点选项 = 真实选择,直接应答(无需先转手动)
    await tester.runAsync(() async {
      await tester.tap(find.text('production'));
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    expect(posts.single.body, {'id': 'r1', 'value': 'production'});
    expect(c.pendingReq, isNull);
  });

  testWidgets('AskCard:展开自定义输入入口 → 转手动(撤服务端倒计时)但不应答', (tester) async {
    final (:server, :c) = await bootWithCard(tester, 'r1', req: _autoReq('r1'), settle: false);
    await tester.runAsync(() async {
      await tester.tap(find.text('自定义回答'));
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    expect(posts.single.body, {'id': 'r1', 'manual': true});
    expect(c.pendingReqHeld, isTrue);
    expect(find.text('已改为手动，等你选择'), findsOneWidget);
    expect(find.textContaining('秒后按推荐继续'), findsNothing);
    // 转手动后快进很久也不会自动应答
    await tester.pump(const Duration(seconds: 20));
    expect(c.pendingReq, isNotNull);
    expect(posts.length, 1);
  });

  testWidgets('AskCard:无倒计时的卡(不可逆决策)只有推荐标,没有计时条', (tester) async {
    final req = {..._req('r1'), 'recommended': 1};
    await bootWithCard(tester, 'r1', req: req);
    expect(find.text('推荐'), findsOneWidget);
    expect(find.textContaining('秒后按推荐继续'), findsNothing);
    expect(find.textContaining('点一下改手动'), findsNothing);
  });
}

/// 带倒计时的卡:服务端给了 autoDelaySec(阅读下限已算进去)与推荐索引
Map<String, dynamic> _autoReq(String id) => {
  'id': id,
  'kind': 'ask',
  'title': '部署到哪个环境?',
  'message': '背景说明',
  'options': ['staging', 'production'],
  'allowCustom': true,
  'recommended': 0,
  'autoDelaySec': 3,
  'deadline': DateTime.now().millisecondsSinceEpoch + 3000,
};

Map<String, dynamic> _req(String id) => {
  'id': id,
  'kind': 'ask',
  'title': '部署到哪个环境?',
  'message': '背景说明',
  'options': ['staging', 'production'],
  'allowCustom': true,
};

Future<void> json2(HttpRequest req, Object body) async {
  req.response.headers.contentType = ContentType.json;
  req.response.write(jsonEncode(body));
  await req.response.close();
}
