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
    expect(c.notice, contains('HTTP 500'));

    // 410:另一端已处理,静默
    uiResponseStatus = 410;
    await push({'t': 'ui_request', 'req': _req('r3'), 'seq': 16});
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await c.answerUi('y');
    expect(c.pendingReq, isNull);
    expect(c.notice, isNot(contains('HTTP 410')));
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

  Future<({HttpServer server, ChatController c})> bootWithCard(WidgetTester tester, String id, {int seq = 8}) async {
    late HttpServer server;
    late ChatController c;
    await tester.runAsync(() async {
      server = await startServer();
      c = await attach(server);
      await push({'t': 'ui_request', 'req': _req(id), 'seq': seq});
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    addTearDown(() => tester.runAsync(() => server.close()));
    addTearDown(c.dispose);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: AskCard(c))));
    await tester.pumpAndSettle();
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
}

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
