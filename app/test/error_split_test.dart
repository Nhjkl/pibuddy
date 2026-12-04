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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  SharedPreferences.setMockInitialValues({});

  ChatController _c(HttpServer server) {
    final c = ChatController();
    c.settings.serverUrl = 'http://127.0.0.1:${server.port}';
    c.settings.token = 't';
    c.api = Api(c.settings);
    return c;
  }

  Future<HttpServer> _stub500(String method, String path) async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((req) async {
      if (req.uri.path == path && req.method == method) {
        await utf8.decoder.bind(req).join();
        req.response.statusCode = 500;
        req.response.write('boom');
        await req.response.close();
      } else if (req.uri.path.endsWith('/events')) {
        req.response.statusCode = 401;
        await req.response.close();
      } else {
        await _json(req, <String, dynamic>{});
      }
    });
    return server;
  }

  // 回归:命令失败(切模型 500)原实现走 error() → busy=false,
  // 正在跑的任务被误标完成。commandError 只报错,运行态保持
  test('pickModel 失败只报错:busy 保持 true', () async {
    final server = await _stub500('POST', '/api/sessions/s1/model');
    addTearDown(server.close);
    final c = _c(server);
    addTearDown(c.dispose);
    c.sessionId = 's1';
    c.busy = true;

    await c.pickModel('m2');

    expect(c.busy, isTrue); // 不被误置
    expect(c.items.whereType<ErrorMsg>(), isNotEmpty);
    expect(c.curModel, isNull); // 失败不采纳
  });

  test('pickThink 失败只报错:busy 保持 true', () async {
    final server = await _stub500('POST', '/api/sessions/s1/thinking');
    addTearDown(server.close);
    final c = _c(server);
    addTearDown(c.dispose);
    c.sessionId = 's1';
    c.busy = true;

    await c.pickThink('high');

    expect(c.busy, isTrue);
    expect(c.items.whereType<ErrorMsg>(), isNotEmpty);
  });

  test('撤回排队消息失败:回填原位+报错,busy 不动', () async {
    final server = await _stub500('DELETE', '/api/sessions/s1/queue');
    addTearDown(server.close);
    final c = _c(server);
    addTearDown(c.dispose);
    c.sessionId = 's1';
    c.busy = true;
    c.pendingQ.add('queued-msg');

    await c.unqueue(0);

    expect(c.pendingQ, ['queued-msg']); // 失败回填
    expect(c.busy, isTrue);
    expect(c.items.whereType<ErrorMsg>(), isNotEmpty);
  });
}
