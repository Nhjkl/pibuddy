import 'package:flutter/foundation.dart' show Uint8List;

// ---------------- models ----------------

class Settings {
  String serverUrl; // e.g. http://192.168.1.5:8788
  String token;
  String cwd; // workspace path on the server
  Settings({this.serverUrl = '', this.token = '', this.cwd = ''});

  // Pre-configured defaults: Android talks to the VPN/ZeroTier address,
  // the H5 build runs in a browser on the Windows host where only loopback works.
  static const vpnUrl = 'http://192.168.193.99:8788';
  static const localUrl = 'http://127.0.0.1:8788';
  static const defToken = 'pibuddy-7f3a9c2e1d';
  static const defCwd = '/home/sean/.local/learn/docs';
}

/// One rendered row in the transcript.
abstract class ChatItem {
  String key = DateTime.now().microsecondsSinceEpoch.toString();
}

class UserMsg extends ChatItem {
  final String text;
  bool runOpen = false; // expand the hidden middle of this run
  int? ts; // unix ms,来自服务端消息
  bool queued = false; // followUp 排队中,还没轮到
  UserMsg(this.text, {this.ts});
}

/// 已上传待发送的图片:缩略图字节 + 服务器路径
class PendingImage {
  final String serverPath;
  final Uint8List thumb;
  PendingImage(this.serverPath, this.thumb);
}

class AssistantMsg extends ChatItem {
  String text = '';
  String thinking = ''; // reasoning content
  int thinkSegs = 0; // 思考段数(被工具/文本打断过几次)
  bool thinkOpen = false; // live:当前是否处在思考流中,用于分段计数
  bool streaming = true;
  String stopNote = ''; // e.g. 已中止 / 出错原因
  final List<ToolItem> tools = []; // tool calls made this turn
  bool metaOpen = false; // thinking + tool cards collapsed by default
  int? ts;
  Map<String, dynamic>? usage; // 最后一轮 token 用量(input/cacheRead/cacheWrite/output)
  AssistantMsg({this.ts});
}

class ToolItem {
  final String id; // toolCallId
  String title; // "ls" from live events
  String name; // tool name (history)
  String preview; // args json preview
  String result = '';
  bool isError = false;
  bool running = true;
  bool open = false;
  ToolItem({required this.id, this.title = '', this.name = '', this.preview = ''});

  /// 行显标签:优先实时标题,其次历史参数预览首行,最后工具名(live 与历史统一)
  String get displayText {
    if (title.isNotEmpty) return title;
    if (preview.isNotEmpty) return preview.split('\n').first;
    if (name.isNotEmpty) return name;
    return id;
  }
}

class ErrorMsg extends ChatItem {
  final String text;
  ErrorMsg(this.text);
}

class SessionInfo {
  final String id, name, path, cwd;
  final String modified;
  final int messageCount;
  final bool running, isTemp;
  SessionInfo(this.id, this.name, this.path, this.modified, this.messageCount, {this.running = false, this.cwd = '', this.isTemp = false});
}
