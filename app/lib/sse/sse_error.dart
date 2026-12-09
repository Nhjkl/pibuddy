import 'dart:async';

/// SSE 连接层的类型化错误:`sse_io` 抛出,`chat_controller` 按类型分类处理。
/// 单独成文件:`chat_controller` 不能 import `dart:io`(web 构建),而复用
/// `api.dart` 的 `ApiException` 会让 api ↔ sse 互相 import。
/// SSE 连接句柄:事件流 + 取消函数(connectSse 三平台实现共用签名)
typedef SseHandle = ({
  Stream<Map<String, dynamic>> events,
  Future<void> Function() cancel,
});

class SseHttpException implements Exception {
  const SseHttpException(this.status, this.body);

  /// 非 200 的状态码:401 配置错 / 404 会话不在服务端内存 / 5xx
  final int status;

  /// 响应体原文(服务端的 JSON 错误说明),只进日志
  final String body;

  @override
  String toString() => 'SSE HTTP $status${body.isEmpty ? '' : ': $body'}';
}

class SseUnreachable implements Exception {
  const SseUnreachable(this.cause);

  /// 底层错误原文(SocketException / TimeoutException)
  final String cause;

  @override
  String toString() => 'SSE 服务不可达: $cause';
}
