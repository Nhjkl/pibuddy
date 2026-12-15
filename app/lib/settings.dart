import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;

import 'store.dart';

// 连接配置:Settings 是当前启用服务器的运行时值,ServerProfile 是持久化的多台服务器列表。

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
  // 仓库公开,默认 token 留空:真实 token 只在服务端 systemd 单元环境,新装设备在设置里手填
  static const defToken = '';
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

  /// 最近切换过的工作目录(最新在前,≤kMaxRecent,可含尚无会话的目录):
  /// 服务端列表只派生「有会话」的 cwd,这里兑底补上刚切、还没发过消息的
  List<String> recentCwds;

  /// cwd → 最近打开的会话文件路径:切回工作区时恢复现场
  Map<String, String> lastSession;
  ServerProfile({
    required this.id,
    this.name = '',
    this.serverUrl = '',
    this.token = '',
    this.cwd = '',
    List<String>? recentCwds,
    Map<String, String>? lastSession,
  }) : recentCwds = recentCwds ?? [],
       lastSession = lastSession ?? {};

  static const kMaxRecent = 12;

  factory ServerProfile.fromJson(Map<String, dynamic> j) => ServerProfile(
    id: (j['id'] ?? '') as String,
    name: (j['name'] ?? '') as String,
    serverUrl: (j['serverUrl'] ?? '') as String,
    token: (j['token'] ?? '') as String,
    cwd: (j['cwd'] ?? '') as String,
    recentCwds: [
      for (final v in (j['recentCwds'] ?? []) as List)
        if (v is String) v,
    ],
    lastSession: {
      for (final e in ((j['lastSession'] ?? const {}) as Map).entries)
        if (e.key is String && e.value is String)
          e.key as String: e.value as String,
    },
  );
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'serverUrl': serverUrl,
    'token': token,
    'cwd': cwd,
    'recentCwds': recentCwds,
    'lastSession': lastSession,
  };

  static const kList = 'servers'; // JSON 数组
  static const kActive = 'activeServerId';

  /// 读取全部服务器 + 启用的 id。首次使用(无列表)时从旧版单值键
  /// serverUrl/token/cwd 迁移,或按平台默认值新建,保证老安装无缝升级。
  static Future<(List<ServerProfile>, String)> load() async {
    final p = Store.instance;
    var list = <ServerProfile>[];
    final raw = await p.getString(kList);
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
              await p.getString(K.serverUrl) ??
              (kIsWeb ? Settings.localUrl : Settings.vpnUrl),
          token: await p.getString(K.token) ?? Settings.defToken,
          cwd: await p.getString(K.cwd) ?? Settings.defCwd,
        ),
      ];
    }
    var active = await p.getString(kActive);
    if (active == null || !list.any((s) => s.id == active)) {
      active = list.first.id;
    }
    return (list, active);
  }

  static Future<void> save(List<ServerProfile> list, String activeId) async {
    final p = Store.instance;
    await p.setString(kList, jsonEncode(list.map((s) => s.toJson()).toList()));
    await p.setString(kActive, activeId);
  }
}
