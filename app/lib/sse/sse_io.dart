import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// SSE over dart:io HttpClient (Android/iOS/desktop).
/// Emits {'t':'_open'} once connected; a dropped/closed stream surfaces as an
/// error so the caller can reconnect.
({Stream<Map<String, dynamic>> events, Future<void> Function() cancel}) connectSse(
    String url, String token) {
  final c = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  final ctrl = StreamController<Map<String, dynamic>>();
  var cancelled = false;
  () async {
    try {
      final req = await c.getUrl(Uri.parse(url));
      req.headers.set('authorization', 'Bearer $token');
      final res = await req.close();
      if (!cancelled) ctrl.add({'t': '_open'});
      var buf = '';
      await for (final chunk in res.transform(utf8.decoder)) {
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
              } catch (_) {}
            }
          }
        }
      }
      if (!cancelled) ctrl.addError(StateError('SSE 连接被关闭'));
    } catch (e) {
      if (!cancelled) ctrl.addError(e);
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
