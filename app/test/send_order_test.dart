import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _json(HttpRequest req, Object body) async {
  req.response.headers.contentType = ContentType.json;
  req.response.write(jsonEncode(body));
  await req.response.close();
}

/// flutter_test 的 binding 会装一个永返回 400 的全局 HttpClient mock;
/// 本文件要用真 socket 打进程内 stub server,直接卸掉它
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  SharedPreferences.setMockInitialValues({});

  // 回归:懒创建期间连发第二条,原实现会再建一个会话(消息发散)。
  // 命令链 + _creating 后:第二条按排队处理,链轮到时并入同一会话,严格保序
  test('懒创建期间连发两条:只建一个会话,消息按序到达,第二条排队', () async {
    final sessionCreates = <String>[];
    final messagePosts = <Map<String, dynamic>>[];
    var createGate = Completer<void>(); // 拖住第一次懒创建,制造竞态窗口

    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(server.close);
    late final ChatController c;
    server.listen((req) async {
      final path = req.uri.path;
      final method = req.method;
      Future<Map<String, dynamic>> body() async {
        final s = await utf8.decoder.bind(req).join();
        return s.isEmpty
            ? <String, dynamic>{}
            : (jsonDecode(s) as Map).cast<String, dynamic>();
      }

      if (method == 'POST' && path == '/api/sessions') {
        final b = await body();
        sessionCreates.add((b['cwd'] ?? '') as String);
        await createGate.future;
        await _json(req, {'id': 's1'});
      } else if (method == 'POST' && path == '/api/sessions/s1/message') {
        final b = await body();
        messagePosts.add(b);
        await _json(req, {'queued': messagePosts.length > 1});
      } else if (path == '/api/sessions/s1/events') {
        req.response.statusCode = 401;
        await req.response.close(); // SSE 立即断 → 走重连,dispose 收尾
      } else {
        await _json(req, <String, dynamic>{});
      }
    });

    c = ChatController();
    addTearDown(c.dispose);
    c.settings.serverUrl = 'http://127.0.0.1:${server.port}';
    c.settings.token = 't';
    c.api = Api(c.settings);

    // 第一条:进入懒创建(被 gate 拖住)
    c.input.text = 'one';
    final f1 = c.send();
    // 第二条:create 还在途 → 必须按排队处理,不进气泡、不建第二个会话
    c.input.text = 'two';
    final f2 = c.send();
    expect(c.pendingQ, ['two']);
    expect(c.items.whereType<UserMsg>().map((m) => m.text), ['one']);

    createGate.complete();
    await f1;
    await f2;

    expect(sessionCreates, hasLength(1)); // 只建一个会话
    expect(messagePosts.map((m) => m['text']), ['one', 'two']); // 严格按序
    // 第二条 POST 返回 queued:true → 留在待发队列,轮到它才落气泡
    expect(c.pendingQ, ['two']);
    expect(c.items.whereType<ErrorMsg>(), isEmpty);
    expect(c.sessionId, 's1');
    expect(c.busy, isTrue);
  });

  // 回归:发送失败原实现 error() 会 busy=false,把正跑的任务误标完成;
  // 现在只标记该条消息+还原草稿,不动会话运行态
  test('发送失败只标记该条:busy 不受牵连,草稿还原可重发', () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(server.close);
    server.listen((req) async {
      final path = req.uri.path;
      if (req.method == 'POST' && path == '/api/sessions/s1/message') {
        await utf8.decoder.bind(req).join();
        req.response.statusCode = 500;
        req.response.write('boom');
        await req.response.close();
      } else if (path == '/api/sessions/s1/events') {
        req.response.statusCode = 401;
        await req.response.close();
      } else {
        await _json(req, <String, dynamic>{});
      }
    });
    final c = ChatController();
    addTearDown(c.dispose);
    c.settings.serverUrl = 'http://127.0.0.1:${server.port}';
    c.settings.token = 't';
    c.api = Api(c.settings);
    c.sessionId = 's1';
    c.busy = false;

    c.input.text = 'hello';
    await c.send();

    final bubble = c.items.whereType<UserMsg>().first;
    expect(bubble.failed, isTrue); // 单条失败标记
    expect(c.busy, isFalse); // 不误置运行态
    expect(c.items.whereType<ErrorMsg>(), isNotEmpty); // 有错误提示
    expect(c.input.text, 'hello'); // 草稿还原,可直接重发
  });
}
