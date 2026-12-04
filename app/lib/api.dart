import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show Uint8List;
import 'package:http/http.dart' as http;

import 'models.dart';
import 'sse/sse.dart';

// ---------------- API client ----------------

/// 非 2xx 响应:带状态码与响应体,便于上层区分网络异常与服务端报错
class ApiException implements Exception {
  final int status;
  final String body;
  ApiException(this.status, this.body);
  @override
  String toString() => 'HTTP $status: ${body.isEmpty ? '(空响应)' : body}';
}

class Api {
  final Settings s;

  /// 构造时快照连接参数:设置页保存改的是同一个 Settings 实例,
  /// 不快照的话"切服务器前 abort 旧会话"会误打到新地址
  Api(Settings s)
    : s = Settings(serverUrl: s.serverUrl, token: s.token, cwd: s.cwd);

  Uri uri(String path, [Map<String, String>? q]) {
    var base = s.serverUrl.replaceAll(RegExp(r'/+$'), '');
    var u = Uri.parse('$base$path');
    if (q != null) u = u.replace(queryParameters: {...u.queryParameters, ...q});
    return u;
  }

  Map<String, String> get headers => {
    'authorization': 'Bearer ${s.token}',
    'content-type': 'application/json; charset=utf-8',
  };

  Map<String, dynamic> _decode(http.Response res) {
    if (res.body.isEmpty) return <String, dynamic>{};
    final Object v;
    try {
      v = jsonDecode(utf8.decode(res.bodyBytes)) as Object;
    } on FormatException {
      throw ApiException(res.statusCode, '响应不是合法 JSON');
    }
    return v is Map ? v.cast<String, dynamic>() : <String, dynamic>{'data': v};
  }

  // 先查状态码再解析:错误响应的 body 往往不是 JSON,先 decode 会把真错误吞成解析异常
  /// GET 幂等可安全重试:局域网抖动(超时/连接中断)一次性失败太容易误报为“无会话/无模型”
  Future<Map<String, dynamic>> get(String path, [Map<String, String>? q]) =>
      _withRetry(() async {
        final res = await http
            .get(uri(path, q), headers: headers)
            .timeout(const Duration(seconds: 10));
        if (res.statusCode >= 400) throw ApiException(res.statusCode, res.body);
        return _decode(res);
      });

  /// 只重试传输层错误一次;HTTP 状态错误(ApiException)不重试。
  /// POST/DELETE 有副作用(建会话/发消息),不进此通道
  Future<T> _withRetry<T>(Future<T> Function() run) async {
    try {
      return await run();
    } on ApiException {
      rethrow;
    } on TimeoutException {
      // 落到下方重试
    } catch (_) {
      // SocketException / web 的 ClientException 等网络层错误,同样重试一次
    }
    await Future.delayed(const Duration(milliseconds: 300));
    return run();
  }

  Future<Map<String, dynamic>> post(
    String path, [
    Map<String, dynamic>? body,
  ]) async {
    final res = await http
        .post(
          uri(path),
          headers: headers,
          body: utf8.encode(jsonEncode(body ?? {})),
        )
        .timeout(const Duration(seconds: 10));
    if (res.statusCode >= 400) throw ApiException(res.statusCode, res.body);
    return _decode(res);
  }

  Future<Map<String, dynamic>> delete(String path) async {
    final res = await http
        .delete(uri(path), headers: headers)
        .timeout(const Duration(seconds: 10));
    if (res.statusCode >= 400) throw ApiException(res.statusCode, res.body);
    return _decode(res);
  }

  /// 上传图片字节到服务器临时目录,返回绝对路径(拼进消息文本发给 AI)
  Future<String> upload(String name, List<int> bytes) async {
    final res = await http
        .post(
          uri('/api/upload', {'name': name}),
          headers: {
            'authorization': 'Bearer ${s.token}',
            'content-type': 'application/octet-stream',
          },
          body: bytes,
        )
        .timeout(const Duration(seconds: 30));
    if (res.statusCode >= 400) throw ApiException(res.statusCode, res.body);
    final data = _decode(res);
    return data['path'] as String;
  }

  /// 拉取服务器上已上传的图片字节(用于气泡内回显)
  Future<Uint8List> getFile(String path) async {
    final res = await http
        .get(
          uri('/api/file', {'path': path}),
          headers: {'authorization': 'Bearer ${s.token}'},
        )
        .timeout(const Duration(seconds: 20));
    if (res.statusCode >= 400) throw Exception('HTTP ${res.statusCode}');
    return res.bodyBytes;
  }

  /// 拉取工具结果图片字节(按 toolCallId 定位,服务端从会话消息现抽)
  /// spec: `sessionId`/`toolCallId`/`idx`
  Future<Uint8List> getToolImgSpec(String spec) async {
    final parts = spec.split('/');
    if (parts.length != 3) throw ArgumentError('toolimg spec: $spec');
    final res = await http
        .get(
          uri(
            '/api/toolimg/${Uri.encodeComponent(parts[0])}/${Uri.encodeComponent(parts[1])}/${Uri.encodeComponent(parts[2])}',
          ),
          headers: {'authorization': 'Bearer ${s.token}'},
        )
        .timeout(const Duration(seconds: 20));
    if (res.statusCode >= 400) throw Exception('HTTP ${res.statusCode}');
    return res.bodyBytes;
  }

  /// SSE stream of session events. Returns a cancel function.
  ({Stream<Map<String, dynamic>> events, Future<void> Function() cancel})
  events(String sessionId) {
    return connectSse(
      uri('/api/sessions/$sessionId/events').toString(),
      s.token,
    );
  }

  /// 全局事件流(后台会话完成通知等,与具体会话无关)
  ({Stream<Map<String, dynamic>> events, Future<void> Function() cancel})
  globalEvents() {
    return connectSse(uri('/api/events').toString(), s.token);
  }
}
