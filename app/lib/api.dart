import 'dart:convert';

import 'package:flutter/foundation.dart' show Uint8List;
import 'package:http/http.dart' as http;

import 'models.dart';
import 'sse/sse.dart';

// ---------------- API client ----------------

class Api {
  final Settings s;
  Api(this.s);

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
    return (jsonDecode(utf8.decode(res.bodyBytes)) as Map).cast<String, dynamic>();
  }

  Future<Map<String, dynamic>> get(String path, [Map<String, String>? q]) async {
    final res = await http.get(uri(path, q), headers: headers).timeout(const Duration(seconds: 10));
    final data = _decode(res);
    if (res.statusCode >= 400) throw Exception('HTTP ${res.statusCode}: ${res.body}');
    return data;
  }

  Future<Map<String, dynamic>> post(String path, [Map<String, dynamic>? body]) async {
    final res = await http.post(uri(path), headers: headers, body: utf8.encode(jsonEncode(body ?? {})))
        .timeout(const Duration(seconds: 10));
    final data = _decode(res);
    if (res.statusCode >= 400) throw Exception('HTTP ${res.statusCode}: ${res.body}');
    return data;
  }

  Future<Map<String, dynamic>> delete(String path) async {
    final res = await http.delete(uri(path), headers: headers).timeout(const Duration(seconds: 10));
    final data = _decode(res);
    if (res.statusCode >= 400) throw Exception('HTTP ${res.statusCode}: ${res.body}');
    return data;
  }

  /// 上传图片字节到服务器临时目录,返回绝对路径(拼进消息文本发给 AI)
  Future<String> upload(String name, List<int> bytes) async {
    final res = await http.post(uri('/api/upload', {'name': name}), headers: {
      'authorization': 'Bearer ${s.token}',
      'content-type': 'application/octet-stream',
    }, body: bytes).timeout(const Duration(seconds: 30));
    final data = _decode(res);
    if (res.statusCode >= 400) throw Exception('HTTP ${res.statusCode}: ${res.body}');
    return data['path'] as String;
  }

  /// 拉取服务器上已上传的图片字节(用于气泡内回显)
  Future<Uint8List> getFile(String path) async {
    final res = await http.get(uri('/api/file', {'path': path}), headers: {
      'authorization': 'Bearer ${s.token}',
    }).timeout(const Duration(seconds: 20));
    if (res.statusCode >= 400) throw Exception('HTTP ${res.statusCode}');
    return res.bodyBytes;
  }

  /// SSE stream of session events. Returns a cancel function.
  ({Stream<Map<String, dynamic>> events, Future<void> Function() cancel}) events(String sessionId) {
    return connectSse(uri('/api/sessions/$sessionId/events').toString(), s.token);
  }

  /// 全局事件流(后台会话完成通知等,与具体会话无关)
  ({Stream<Map<String, dynamic>> events, Future<void> Function() cancel}) globalEvents() {
    return connectSse(uri('/api/events').toString(), s.token);
  }
}
