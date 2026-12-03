import 'dart:convert';

import 'package:flutter/foundation.dart' show Uint8List, kIsWeb;
import 'package:shared_preferences/shared_preferences.dart';

// ---------------- models ----------------

class Settings {
  String serverUrl; // e.g. http://192.168.1.5:8788
  String token;
  String cwd; // workspace path on the server
  bool compact = false; // 简洁模式:隐藏中间过程(思考/工具/轮次),只看最终回答+跳动动画
  Settings({this.serverUrl = '', this.token = '', this.cwd = ''});

  // Pre-configured defaults: Android talks to the VPN/ZeroTier address,
  // the H5 build runs in a browser on the Windows host where only loopback works.
  static const vpnUrl = 'http://192.168.193.99:8788';
  static const localUrl = 'http://127.0.0.1:8788';
  static const defToken = 'pibuddy-7f3a9c2e1d';
  static const defCwd = '/home/sean/.local/learn/docs';
}

/// 一台 Pi 服务器配置。可保存多台,同一时刻仅启用一台(activeId 指向其 id)。
/// cwd 随服务器走:不同机器路径不同。
class ServerProfile {
  String id;
  String name;
  String serverUrl;
  String token;
  String cwd;
  ServerProfile({
    required this.id,
    this.name = '',
    this.serverUrl = '',
    this.token = '',
    this.cwd = '',
  });

  factory ServerProfile.fromJson(Map<String, dynamic> j) => ServerProfile(
    id: (j['id'] ?? '') as String,
    name: (j['name'] ?? '') as String,
    serverUrl: (j['serverUrl'] ?? '') as String,
    token: (j['token'] ?? '') as String,
    cwd: (j['cwd'] ?? '') as String,
  );
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'serverUrl': serverUrl,
    'token': token,
    'cwd': cwd,
  };

  static const kList = 'servers'; // JSON 数组
  static const kActive = 'activeServerId';

  /// 读取全部服务器 + 启用的 id。首次使用(无列表)时从旧版单值键
  /// serverUrl/token/cwd 迁移,或按平台默认值新建,保证老安装无缝升级。
  static Future<(List<ServerProfile>, String)> load(SharedPreferences p) async {
    var list = <ServerProfile>[];
    final raw = p.getString(kList);
    if (raw != null && raw.isNotEmpty) {
      try {
        // 单条损坏只跳过该条,不拖垮整份配置(曾因一条坏数据丢光所有服务器)
        list = (jsonDecode(raw) as List)
            .cast<Map>()
            .map((j) {
              try {
                return ServerProfile.fromJson(j.cast<String, dynamic>());
              } catch (_) {
                return null;
              }
            })
            .whereType<ServerProfile>()
            .toList();
      } catch (_) {} // 损坏则走迁移/默认
    }
    if (list.isEmpty) {
      list = [
        ServerProfile(
          id: 'srv_${DateTime.now().millisecondsSinceEpoch}',
          name: '默认服务器',
          serverUrl:
              p.getString('serverUrl') ??
              (kIsWeb ? Settings.localUrl : Settings.vpnUrl),
          token: p.getString('token') ?? Settings.defToken,
          cwd: p.getString('cwd') ?? Settings.defCwd,
        ),
      ];
    }
    var active = p.getString(kActive);
    if (active == null || !list.any((s) => s.id == active))
      active = list.first.id;
    return (list, active);
  }

  static Future<void> save(
    SharedPreferences p,
    List<ServerProfile> list,
    String activeId,
  ) async {
    await p.setString(kList, jsonEncode(list.map((s) => s.toJson()).toList()));
    await p.setString(kActive, activeId);
  }
}

/// One rendered row in the transcript.
abstract class ChatItem {}

class UserMsg extends ChatItem {
  final String text;
  bool runOpen = false; // expand the hidden middle of this run
  int? ts; // unix ms,来自服务端消息
  bool steered = false; // ⚡插话:已注入当前运行轮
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
  bool textOpen = false; // 时间轴文本行展开态:默认只显示“回复 · N字”标签
  int? ts;
  Map<String, dynamic>?
  usage; // 最后一轮 token 用量(input/cacheRead/cacheWrite/output)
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
  ToolItem({
    required this.id,
    this.title = '',
    this.name = '',
    this.preview = '',
  });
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
  SessionInfo(
    this.id,
    this.name,
    this.path,
    this.modified,
    this.messageCount, {
    this.running = false,
    this.cwd = '',
    this.isTemp = false,
  });
}
