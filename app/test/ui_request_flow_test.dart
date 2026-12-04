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

/// 远程确认通路:真 socket stub server(同 first_send_test,普通 test 跑同步 IO)。
/// 验证:快照恢复 pendingUi → 应答 POST 带对 body → SSE ui_request 装卡 →
/// ui_resolve 摘卡(含他端应答场景)。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  SharedPreferences.setMockInitialValues({});

  test('确认通路:快照恢复、POST 应答体、SSE 装卡/摘卡', () async {
    final uiPosts = <Map<String, dynamic>>[];
    IOSink? sse; // 会话事件流:测试内推送事件
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(server.close);
    late final ChatController c;
    server.listen((req) async {
      final path = req.uri.path;
      Future<Map<String, dynamic>> body() async {
        final s = await utf8.decoder.bind(req).join();
        return s.isEmpty
            ? <String, dynamic>{}
            : (jsonDecode(s) as Map).cast<String, dynamic>();
      }

      if (req.method == 'GET' && path == '/api/sessions/s1/messages') {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({
          'messages': <Map<String, dynamic>>[],
          'pendingUi': [
            {
              'id': 'r1',
              'kind': 'confirm',
              'title': 'bash',
              'message': 'echo hi\n工作目录 /tmp',
              'options': <String>[],
            }
          ],
        }));
        await req.response.close();
      } else if (req.method == 'POST' && path == '/api/sessions/s1/ui_response') {
        uiPosts.add(await body());
        await _json(req, {'ok': true});
        // 服务端应答后广播 ui_resolve(本端摘卡场景靠响应乐观摘,这里模拟他端时序)
        sse?.add(utf8.encode('data: {"t":"ui_resolve","id":"r1"}\n\n'));
      } else if (req.method == 'GET' && path == '/api/sessions/s1/events') {
        final res = req.response;
        res.headers.contentType = ContentType('text', 'event-stream');
        res.bufferOutput = false;
        sse = res;
        res.add(utf8.encode('data: {"t":"hello","busy":false,"queued":0}\n\n'));
        // 挂住连接,由 addTearDown 关闭
        await res.flush();
        await res.done.catchError((_) {});
      } else if (req.method == 'GET' && path == '/api/events') {
        final res = req.response;
        res.headers.contentType = ContentType('text', 'event-stream');
        res.bufferOutput = false;
        res.add(utf8.encode('data: {"t":"hi"}\n\n'));
        await res.flush();
        await res.done.catchError((_) {});
      } else if (req.method == 'GET' && path == '/api/sessions/s1/model') {
        await _json(req, {'id': 'm1', 'levels': <String>[]});
      } else if (req.method == 'GET' && path == '/api/sessions/s1/thinking') {
        await _json(req, {'level': 'off', 'levels': <String>[]});
      } else {
        await _json(req, <String, dynamic>{});
      }
    });

    final port = server.port;
    final api = Api(Settings(
      serverUrl: 'http://127.0.0.1:$port',
      token: 't',
      cwd: '/tmp',
    ));
    c = ChatController();
    addTearDown(c.dispose);
    c.api = api;

    // 1) 进会话:快照里的 pendingUi 恢复成卡片
    await c.useSession('s1', '测试');
    Future<bool> until(bool Function() f, [int tries = 100]) async {
      for (var i = 0; i < tries; i++) {
        if (f()) return true;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      return false;
    }

    expect(await until(() => c.pendingUi?.id == 'r1'), isTrue,
        reason: '快照 pendingUi 应恢复');
    expect(c.pendingUi!.message, contains('echo hi'));

    // 2) 应答:POST body 必须带 confirmed:true,乐观摘卡
    final req1 = c.pendingUi!;
    final answered = c.respondUi(req1, confirmed: true);
    expect(await until(() => uiPosts.isNotEmpty), isTrue);
    expect(uiPosts.single, {'id': 'r1', 'confirmed': true});
    expect(c.pendingUi, isNull, reason: '乐观摘卡');
    await answered;

    // 3) SSE ui_request 装新卡(r2)+状态文本;再 ui_resolve 摘掉
    sse?.add(utf8.encode(
        'data: {"t":"ui_request","req":{"id":"r2","kind":"select","title":"选","message":"","options":["a"]}}\n\n'));
    expect(await until(() => c.pendingUi?.id == 'r2'), isTrue,
        reason: 'SSE ui_request 应装卡');
    expect(c.status, '等待你确认…');
    sse?.add(utf8.encode('data: {"t":"ui_resolve","id":"r2"}\n\n'));
    expect(await until(() => c.pendingUi == null), isTrue);
    expect(c.status, '', reason: '确认态状态文本应随摘卡清掉');
  });
}
