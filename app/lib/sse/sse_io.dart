import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'sse_error.dart';

/// SSE over dart:io HttpClient (Android/iOS/desktop).
/// Emits {'t':'_open'} once the response status is 200; a dropped/closed stream
/// surfaces as an error so the caller can reconnect. Non-200 responses become
/// [SseHttpException] (dart:io does not throw on 404/401), transport failures
/// become [SseUnreachable]. [idleTimeout] is the half-open guard: the server
/// beats every 15s, so no bytes for 3 beats means the TCP link is dead even
/// though no FIN/RST ever arrived (phone sleep, NAT timeout) → error → caller's ladder.
SseHandle connectSse(
  String url,
  String token, {
  Duration idleTimeout = const Duration(seconds: 45),
}) {
  final c = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  final ctrl = StreamController<Map<String, dynamic>>();
  var cancelled = false;
  () async {
    try {
      final req = await c.getUrl(Uri.parse(url));
      req.headers.set('authorization', 'Bearer $token');
      final res = await req.close();
      if (res.statusCode != 200) {
        // dart:io 对 404/401 不抛错:不检查就把错误响当成流打开,控制器以为连上了
        // (Android 端曾因此对 404 的 /events 每 2s 发一次 _open,永远走不到 revive)
        var body = '';
        try {
          body = await res.transform(utf8.decoder).join();
        } catch (_) {} // 错误体读不到就带空 body 抛类型化异常,状态码仍准确
        throw SseHttpException(res.statusCode, body);
      }
      if (!cancelled) ctrl.add({'t': '_open'});
      var buf = '';
      await for (final chunk
          in res
              .transform(utf8.decoder)
              .timeout(
                idleTimeout,
                onTimeout: (sink) => sink.addError(StateError('SSE 心跳超时')),
              )) {
        if (cancelled) break;
        buf += chunk;
        while (true) {
          final i = buf.indexOf('\n\n');
          if (i < 0) break;
          final block = buf.substring(0, i);
          buf = buf.substring(i + 2);
          for (final line in block.split('\n')) {
            if (line.startsWith('data: ')) {
              try {
                ctrl.add(jsonDecode(line.substring(6)) as Map<String, dynamic>);
              } catch (_) {} // 非 JSON 行(心跳/注释)跳过;序列缺口由快照对齐补齐
            }
          }
        }
      }
      if (!cancelled) ctrl.addError(StateError('SSE 连接被关闭'));
    } catch (e) {
      // 连接层错误归一成类型化异常:控制器不能 import dart:io,靠类型区分"服务不可达"
      if (!cancelled) {
        ctrl.addError(
          e is SocketException ||
                  e is TimeoutException ||
                  e
                      is HttpException // 连接被对端掐断/半开等协议层失败:同样不可达
              ? SseUnreachable('$e')
              : e,
        );
      }
    } finally {
      await ctrl.close();
      c.close();
    }
  }();
  return (
    events: ctrl.stream,
    cancel: () async {
      cancelled = true;
      c.close(force: true);
    },
  );
}
