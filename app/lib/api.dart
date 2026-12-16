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
  Future<Map<String, dynamic>> get(
    String path, [
    Map<String, String>? q,
    Duration timeout = _httpTimeout,
  ]) =>
      _withRetry(() async {
        final res = await http
            .get(uri(path, q), headers: headers)
            .timeout(timeout);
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

  /// POST/DELETE 带可选 timeout(包安装/卸载等外部命令要 180s;默认 10s)。
  /// 有副作用(建会话/发消息),不进重试通道
  Future<Map<String, dynamic>> post(
    String path, [
    Map<String, dynamic>? body,
    Duration timeout = _httpTimeout,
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

  Future<Map<String, dynamic>> delete(
    String path, [
    Duration timeout = _httpTimeout,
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

  /// 拉取服务器上的字节资源(已上传图片 /api/file、工具结果图片 /api/toolimg/…)
  Future<Uint8List> getBytes(String path, [Map<String, String>? q]) async {
    final res = await http
        .get(uri(path, q), headers: {'authorization': 'Bearer ${s.token}'})
        .timeout(const Duration(seconds: 20));
    if (res.statusCode >= 400) throw Exception('HTTP ${res.statusCode}');
    return res.bodyBytes;
  }

  /// 已上传图片字节(气泡内回显)
  Future<Uint8List> getFile(String path) =>
      getBytes('/api/file', {'path': path});

  /// 工具结果图片字节:spec `sessionId/toolCallId/idx`,服务端从会话消息现抽
  Future<Uint8List> getToolImgSpec(String spec) {
    final parts = spec.split('/');
    if (parts.length != 3) throw ArgumentError('toolimg spec: $spec');
    return getBytes(
      '/api/toolimg/${Uri.encodeComponent(parts[0])}/${Uri.encodeComponent(parts[1])}/${Uri.encodeComponent(parts[2])}',
    );
  }

  /// 子代理运行详情:snapshot 形状 {runId, agent, task, status, steps, elapsedMs, result, events}
  Future<Map<String, dynamic>> childDetail(String sid, String runId) =>
      get('/api/sessions/$sid/children/$runId');

  /// 中止一个在跑的子代理(服务端按父会话注册表定位)
  Future<Map<String, dynamic>> abortChild(String sid, String runId) =>
      post('/api/sessions/$sid/children/$runId/abort');

  /// 给运行中的子代理插话(steer):当前工具结束后、下一次模型调用前注入其上下文
  Future<Map<String, dynamic>> steerChild(
    String sid,
    String runId,
    String text,
  ) => post('/api/sessions/$sid/children/$runId/steer', {'text': text});

  /// SSE stream of session events. Returns a cancel function.
  /// [lite] = 简洁模式订阅(?lite=1):服务端只推答案类事件,不推思考增量/工具事件/工具结果
  SseHandle events(String sessionId, {bool lite = false}) => connectSse(
    uri('/api/sessions/$sessionId/events', lite ? {'lite': '1'} : null)
        .toString(),
    s.token,
  );

  /// 全局事件流(后台会话完成通知等,与具体会话无关)
  SseHandle globalEvents() =>
      connectSse(uri('/api/events').toString(), s.token);
}
