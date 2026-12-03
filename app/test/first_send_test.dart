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

  // 新会话发首条消息(懒创建路径):
  // 1) 用户气泡不能被 useSession 清掉再重加(屏幕闪烁根因)
  // 2) 新会话前选的模型必须真正 POST 给服务端(v1.1.7 回归:useSession 清 pending 后 send 才读)
  // 3) keepLocal 不回拉空历史(GET /messages 不应出现)
  test('首发懒创建:气泡同一实例不闪、pendingModel 落到服务端、不拉历史', () async {
    final hits = <String>[];
    final modelPosts = <Map<String, dynamic>>[];
    UserMsg? bubbleAtCreate; // POST /api/sessions 到达 stub 时本地已有的气泡

    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(server.close);
    late final ChatController c;
    server.listen((req) async {
      final path = req.uri.path;
      hits.add('${req.method} $path');
      Future<Map<String, dynamic>> body() async {
        final s = await utf8.decoder.bind(req).join();
        return s.isEmpty
            ? <String, dynamic>{}
            : (jsonDecode(s) as Map).cast<String, dynamic>();
      }

      if (req.method == 'POST' && path == '/api/sessions') {
        await body();
        bubbleAtCreate = c.items.isEmpty ? null : c.items.first as UserMsg;
        await _json(req, {'id': 's1'});
      } else if (req.method == 'POST' && path == '/api/sessions/s1/model') {
        final b = await body();
        modelPosts.add(b);
        await _json(req, {'id': b['id']});
      } else if (req.method == 'POST' && path == '/api/sessions/s1/thinking') {
        await body();
        await _json(req, <String, dynamic>{});
      } else if (req.method == 'POST' && path == '/api/sessions/s1/message') {
        await body();
        await _json(req, {'queued': false});
      } else if (path == '/api/sessions/s1/model' ||
          path == '/api/sessions/s1/thinking') {
        await _json(req, <String, dynamic>{});
      } else if (path == '/api/sessions/s1/events') {
        req.response.statusCode = 401;
        await req.response.close(); // SSE 立即断 → 走重连,dispose 收尾
      } else {
        req.response.statusCode = 404;
        await req.response.close();
      }
    });

    c = ChatController();
    addTearDown(c.dispose);
    c.settings.serverUrl = 'http://127.0.0.1:${server.port}';
    c.settings.token = 't';
    c.api = Api(c.settings);
    c.pendingModel = 'm2';
    c.input.text = 'hello';

    final ok = await c.send();
    expect(ok, isTrue);

    // 气泡闪没:旧流程 useSession 清空后重新 add,实例是新的;新流程必须同一实例
    expect(bubbleAtCreate, isNotNull);
    expect(c.items, hasLength(1));
    final after = c.items.first as UserMsg;
    expect(after.text, 'hello');
    expect(identical(after, bubbleAtCreate), isTrue);
    // v1.1.7 回归:pendingModel 必须发到服务端
    expect(modelPosts.map((m) => m['id']), contains('m2'));
    expect(c.curModel, 'm2');
    // keepLocal:不回拉历史
    expect(hits.where((h) => h.contains('/messages')), isEmpty);
    expect(c.sessionId, 's1');
  });

  // 反向验证:普通进入已有会话(keepLocal=false)仍清 transcript 并拉历史
  test('useSession 默认路径仍清空并拉历史', () async {
    final got = <String>[];
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(server.close);
    server.listen((req) async {
      final path = req.uri.path;
      got.add('${req.method} $path');
      if (path == '/api/sessions/s9/events') {
        req.response.statusCode = 401;
        await req.response.close();
      } else if (path == '/api/sessions/s9/messages') {
        await _json(req, {
          'messages': [
            {'role': 'user', 'text': 'old', 'ts': 1},
          ],
        });
      } else {
        await _json(req, <String, dynamic>{});
      }
    });
    final c = ChatController();
    addTearDown(c.dispose);
    c.settings.serverUrl = 'http://127.0.0.1:${server.port}';
    c.settings.token = 't';
    c.api = Api(c.settings);
    c.items.add(UserMsg('local', ts: 1));
    c.pendingModel = 'mKeep';
    await c.useSession('s9', '旧会话');
    expect(got.where((h) => h.contains('/messages')), isNotEmpty);
    expect(c.items, hasLength(1));
    expect((c.items.first as UserMsg).text, 'old'); // 本地气泡被服务端历史替换
    expect(c.pendingModel, isNull); // 旧会话以自身配置为准
  });
}
