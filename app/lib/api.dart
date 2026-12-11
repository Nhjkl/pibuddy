import 'dart:async';
import 'dart:convert';
import 'dart:math' show min;

import 'package:flutter/foundation.dart' show Uint8List;
import 'package:http/http.dart' as http;

import 'sse/sse.dart';
import 'sse/sse_error.dart';
import 'settings.dart';

// ---------------- API client ----------------

/// 非 2xx 响应:带状态码与响应体,便于上层区分网络异常与服务端报错
class ApiException implements Exception {
  final int status;
  final String body;
  ApiException(this.status, this.body);
  @override
  String toString() => 'HTTP $status: ${body.isEmpty ? '(空响应)' : body}';
}

/// POST 请求体按 64KiB 分块、由消费端拉取(async* 生成器跟随 socket 背压):
/// 每块真正送出时回调累计字节数,上行进度不会一上来就跳满。
class _ProgressRequest extends http.StreamedRequest {
  final List<int> _bytes;
  final void Function(int sent)? _onSent;
  static const _chunk = 64 * 1024;

  _ProgressRequest(Uri url, this._bytes, this._onSent) : super('POST', url) {
    contentLength = _bytes.length;
  }

  @override
  http.ByteStream finalize() {
    super.finalize();
    var sent = 0;
    return http.ByteStream(() async* {
      for (var i = 0; i < _bytes.length; i += _chunk) {
        final c = _bytes.sublist(i, min(i + _chunk, _bytes.length));
        sent += c.length;
        _onSent?.call(sent);
        yield c;
      }
    }());
  }
}

/// 上传结果:服务器绝对路径(拼进消息)+ 字节数 + 服务端落地文件名(已消毒)
class Uploaded {
  final String path;
  final int size;
  final String name;
  const Uploaded({required this.path, required this.size, required this.name});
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

  /// 普通接口超时(GET/POST/DELETE 共用;上传/文件拉取另设更长超时)
  static const _httpTimeout = Duration(seconds: 10);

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
  Future<Map<String, dynamic>> _finish(http.Response res) {
    if (res.statusCode >= 400) throw ApiException(res.statusCode, res.body);
    return Future.value(_decode(res));
  }

  /// GET 幂等可安全重试:局域网抖动(超时/连接中断)一次性失败太容易误报为“无会话/无模型”
  Future<Map<String, dynamic>> get(String path, [Map<String, String>? q]) =>
      _withRetry(() async {
        final res = await http
            .get(uri(path, q), headers: headers)
            .timeout(_httpTimeout);
        return _finish(res);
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

  /// 长超时 GET(不自动重试):查包更新等联网慢操作
  Future<Map<String, dynamic>> getLong(
    String path, [
    Map<String, String>? q,
    Duration timeout = const Duration(seconds: 45),
  ]) async {
    final res = await http.get(uri(path, q), headers: headers).timeout(timeout);
    return _finish(res);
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
        .timeout(_httpTimeout);
    return _finish(res);
  }

  /// 长超时 POST:npm/git 包更新等外部命令(默认 180s)
  Future<Map<String, dynamic>> postLong(
    String path, [
    Map<String, dynamic>? body,
    Duration timeout = const Duration(seconds: 180),
  ]) async {
    final res = await http
        .post(
          uri(path),
          headers: headers,
          body: utf8.encode(jsonEncode(body ?? {})),
        )
        .timeout(timeout);
    return _finish(res);
  }

  Future<Map<String, dynamic>> delete(String path) async {
    final res = await http
        .delete(uri(path), headers: headers)
        .timeout(_httpTimeout);
    return _finish(res);
  }

  /// 长超时 DELETE:卸载包会跑 npm uninstall / 删缓存目录(默认 180s)
  Future<Map<String, dynamic>> deleteLong(
    String path, [
    Duration timeout = const Duration(seconds: 180),
  ]) async {
    final res = await http
        .delete(uri(path), headers: headers)
        .timeout(timeout);
    return _finish(res);
  }

  /// 上传附件(图片 / 任意文件)到服务器临时目录,返回服务器路径、大小与落地文件名
  /// (服务端会消毒文件名)。分块流式发送,[onProgress] 回调已送出的字节数
  /// (web 端 http 实现不暴露上行进度,只在收尾时跳一次)。
  Future<Uploaded> upload(
    String name,
    List<int> bytes, {
    void Function(int sent)? onProgress,
  }) async {
    final req =
        _ProgressRequest(uri('/api/upload', {'name': name}), bytes, onProgress)
          ..headers.addAll({
            'authorization': 'Bearer ${s.token}',
            'content-type': 'application/octet-stream',
          });
    final res = await req.send().timeout(const Duration(seconds: 120));
    final body = await res.stream.toBytes().timeout(
      const Duration(seconds: 30),
    );
    if (res.statusCode >= 400) {
      throw ApiException(
        res.statusCode,
        utf8.decode(body, allowMalformed: true),
      );
    }
    final data = _decode(http.Response.bytes(body, res.statusCode));
    return Uploaded(
      path: data['path'] as String,
      size: (data['size'] as num?)?.toInt() ?? bytes.length,
      name: (data['name'] as String?) ?? name,
    );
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
  SseHandle events(String sessionId) =>
      connectSse(uri('/api/sessions/$sessionId/events').toString(), s.token);

  /// 全局事件流(后台会话完成通知等,与具体会话无关)
  SseHandle globalEvents() =>
      connectSse(uri('/api/events').toString(), s.token);

  /// 项目脚本运行流:先补快照再直播
  SseHandle runEvents(String runId) =>
      connectSse(uri('/api/scripts/runs/$runId').toString(), s.token);
}
