import 'dart:async';

import 'sse_error.dart';
import 'sse_url.dart';

import 'dart:convert';
// 浏览器实现本就是 web-only:由 sse.dart 按平台条件导入,原生端不会编进来
// ignore_for_file: avoid_web_libraries_in_flutter
import 'dart:html' show EventSource;

/// SSE over browser EventSource (H5). Auth token goes in the query string —
/// EventSource cannot set headers; server accepts ?token= for this.
/// Emits {'t':'_open'} on open. Native auto-retry is disabled (es.close on
/// error) so the caller's backoff owns reconnection. [idleTimeout] is accepted
/// for signature parity only: browsers surface dead EventSources via onError.
SseHandle connectSse(
  String url,
  String token, {
  Duration idleTimeout = const Duration(seconds: 45),
}) {
  final ctrl = StreamController<Map<String, dynamic>>();
  final es = EventSource(sseUri(url, token).toString());
  var errored = false;
  es.onOpen.listen((_) {
    if (!ctrl.isClosed) ctrl.add({'t': '_open'});
  });
  es.onMessage.listen((m) {
    try {
      ctrl.add(jsonDecode(m.data) as Map<String, dynamic>);
    } catch (_) {} // 非 JSON 行(心跳/注释)跳过;序列缺口由快照对齐补齐
  });
  es.onError.listen((e) {
    if (!errored && !ctrl.isClosed) {
      errored = true;
      es.close();
      ctrl.addError(StateError('SSE 连接失败'));
    }
  });
  return (
    events: ctrl.stream,
    cancel: () async {
      es.close();
      await ctrl.close();
    },
  );
}
