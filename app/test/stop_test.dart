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

/// 回归:stop() 原实现不看服务端状态直接 _finishTurn——
/// 服务端把队列消息重排续跑时,客户端却显示已完成,后续消息丢气泡。
/// 现在 abort 响应带 requeued:>0 保持运行态并对齐队列数
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  SharedPreferences.setMockInitialValues({});

  Future<(HttpServer, List<int>)> stub(int requeued, {int? failStatus}) {
    final abortHits = <int>[];
    return HttpServer.bind('127.0.0.1', 0).then((server) {
      server.listen((req) async {
        final path = req.uri.path;
        if (req.method == 'POST' && path == '/api/sessions/s1/abort') {
          await utf8.decoder.bind(req).join();
          abortHits.add(1);
          if (failStatus != null) {
            req.response.statusCode = failStatus;
            req.response.write('boom');
            await req.response.close();
          } else {
            await _json(req, {'requeued': requeued});
          }
        } else if (path.endsWith('/events')) {
          req.response.statusCode = 401;
          await req.response.close();
        } else {
          await _json(req, <String, dynamic>{});
        }
      });
      return (server, abortHits);
    });
  }

  ChatController _c(HttpServer server) {
    final c = ChatController();
    c.settings.serverUrl = 'http://127.0.0.1:${server.port}';
    c.settings.token = 't';
    c.api = Api(c.settings);
    c.sessionId = 's1';
    c.busy = true;
    return c;
  }

  test('stop:服务端 requeued=1 → 保持运行态并对齐队列数', () async {
    final (server, hits) = await stub(1);
    addTearDown(server.close);
    final c = _c(server);
    addTearDown(c.dispose);

    await c.stop();

    expect(hits, hasLength(1));
    expect(c.busy, isTrue); // 队列还有活:保持运行态
    expect(c.queueN, 1); // 与服务端队列对齐
    expect(c.items.whereType<ErrorMsg>(), isEmpty);
  });

  test('stop:requeued=0 → 收敛运行态', () async {
    final (server, hits) = await stub(0);
    addTearDown(server.close);
    final c = _c(server);
    addTearDown(c.dispose);

    await c.stop();

    expect(hits, hasLength(1));
    expect(c.busy, isFalse);
  });

  test('stop:请求失败只报错,busy 不动', () async {
    final (server, hits) = await stub(0, failStatus: 500);
    addTearDown(server.close);
    final c = _c(server);
    addTearDown(c.dispose);

    await c.stop();

    expect(hits, hasLength(1));
    expect(c.busy, isTrue); // 终止失败不误标完成
    expect(c.items.whereType<ErrorMsg>(), isNotEmpty);
  });
}
