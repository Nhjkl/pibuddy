import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 回归:恢复期快照拉取失败(服务端卡顿/弱网,10s 超时×重试一次仍失败)后,
/// 原实现静默放弃 → transcript 永远空白且无提示(实机复现:跑 flutter test
/// 把事件循环饿死 58s,两次快照尝试双双超时)。现在按退避定时重拉直到成功,
/// 代际门保证旧尝试作废、重试窗口内的事件先暂存后按 seq 门统一应用。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  SharedPreferences.setMockInitialValues({});

  test('快照失败退避重试:前两次 500,第三次成功 → 历史最终加载', () async {
    HttpResponse? sseRes;
    var messagesHits = 0;

    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(server.close);
    addTearDown(() async {
      try {
        await sseRes?.close();
      } catch (_) {}
    });
    server.listen((req) async {
      final path = req.uri.path;
      if (path == '/api/sessions/s9/events') {
        final res = req.response;
        res.headers.contentType = ContentType('text', 'event-stream');
        res.bufferOutput = false;
        sseRes = res;
        res.add(utf8.encode(
          'data: ${jsonEncode({'t': 'hello', 'busy': true, 'queued': 0, 'lastSeq': 5})}\n\n',
        ));
        await res.flush();
        return;
      } else if (path == '/api/sessions/s9/messages') {
        messagesHits++;
        if (messagesHits <= 2) {
          // 前两次失败:500(ApiException 不走传输层重试,直接判定快照失败)
          req.response.headers.contentType = ContentType.json;
          req.response.statusCode = 500;
          await req.response.close();
          return;
        }
        await _json(req, {
          'messages': [
            {'role': 'user', 'text': 'q', 'ts': 1},
            {'role': 'assistant', 'text': 'par', 'ts': 2},
          ],
          'lastSeq': 7,
          'running': true,
          'queued': 0,
        });
      } else {
        await _json(req, <String, dynamic>{});
      }
    });

    final c = ChatController();
    addTearDown(c.dispose);
    c.settings.serverUrl = 'http://127.0.0.1:${server.port}';
    c.settings.token = 't';
    c.resyncBackoffMs = 50; // 测试提速:退避 50/100/200ms…
    c.api = Api(c.settings);

    await c.useSession('s9', '旧会话');

    // 首次失败后 items 为空,但重试已排上;轮询等待第三次成功
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (c.items.isEmpty && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    expect(messagesHits, greaterThanOrEqualTo(3)); // 确实重试过
    expect(c.items, hasLength(2));
    expect((c.items[1] as AssistantMsg).streaming, isTrue); // running 快照语义保持
    expect(c.busy, isTrue);
  });
}

Future<void> _json(HttpRequest req, Object body) async {
  req.response.headers.contentType = ContentType.json;
  req.response.write(jsonEncode(body));
  await req.response.close();
}
