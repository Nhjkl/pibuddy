import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/sse/sse_io.dart';

/// 回归(docs/plan-reconnect-fix.md 2.7):服务端每 15s 一次心跳,连续 3 个周期没任何字节
/// = 半开连接(手机休眠/NAT 超时,对端从未发 FIN/RST)。原生端原先永不超时:
/// connected 停在 true,reconnectNow 也 no-op,用户看着"在线"却再收不到任何事件
void main() {
  Future<HttpServer> serve(void Function(HttpResponse) onConnect) async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((req) async {
      final res = req.response;
      res.headers.contentType = ContentType('text', 'event-stream');
      res.bufferOutput = false;
      res.add(utf8.encode('data: ${jsonEncode({'t': 'hello'})}\n\n'));
      await res.flush();
      onConnect(res);
    });
    addTearDown(() => server.close(force: true));
    return server;
  }

  test('心跳静默超过 idleTimeout → 流报「SSE 心跳超时」(调用方走重连阶梯)', () async {
    final server = await serve((_) {}); // hello 之后既不发心跳也不关闭
    final sse = connectSse(
      'http://127.0.0.1:${server.port}/api/events',
      't',
      idleTimeout: const Duration(milliseconds: 200),
    );
    final events = <Map<String, dynamic>>[];
    Object? error;
    final ended = Completer<void>();
    sse.events.listen(
      events.add,
      onError: (Object e) {
        error = e;
        ended.complete();
      },
      onDone: () {
        if (!ended.isCompleted) ended.complete();
      },
    );
    await ended.future.timeout(const Duration(seconds: 2));

    expect(events.map((e) => e['t']), ['_open', 'hello']);
    expect(error, isA<StateError>());
    expect('$error', contains('心跳超时'));
    await sse.cancel();
  });

  test('有字节就续命:服务端的「: hb」注释行算活跃;静默后才超时', () async {
    final sw = Stopwatch();
    late HttpServer server;
    server = await serve((res) {
      // 前 400ms 每 60ms 一次心跳(与真实服务端同为注释行),之后停发
      Timer.periodic(const Duration(milliseconds: 60), (t) {
        if (sw.elapsedMilliseconds > 400) {
          t.cancel();
          return;
        }
        res.add(utf8.encode(': hb\n\n'));
      });
    });
    final sse = connectSse(
      'http://127.0.0.1:${server.port}/api/events',
      't',
      idleTimeout: const Duration(milliseconds: 200),
    );
    final errorAt = Completer<int>();
    sw.start();
    sse.events.listen(
      (_) {},
      onError: (Object e) {
        if (!errorAt.isCompleted) errorAt.complete(sw.elapsedMilliseconds);
      },
    );
    final at = await errorAt.future.timeout(const Duration(seconds: 3));

    expect(at, greaterThanOrEqualTo(380), reason: '心跳一直在,不该提前超时');
    expect(at, lessThan(1000), reason: '心跳停后约一个 idleTimeout 内应报错');
    await sse.cancel();
  });
}
