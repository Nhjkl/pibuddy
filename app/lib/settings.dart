// 连接配置:Settings 是当前启用服务器的运行时值,ServerProfile 是持久化的多台服务器列表
// (列表的读改写与落盘集中在 ServerRegistry)。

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

/// 一台 Pi 服务器配置(不可变:改动经 copyWith 出新对象,由 ServerRegistry 持有与落盘)。
/// 可保存多台,同一时刻仅启用一台(activeId 指向其 id);cwd 随服务器走:不同机器路径不同。
/// 相等性按 id:列表查找/替换与 Radio 选中比较都以 id 为准。
class ServerProfile {
  final String id;
  final String name;
  final String serverUrl;
  final String token;
  final String cwd;

  /// 最近切换过的工作目录(最新在前,≤kMaxRecent,可含尚无会话的目录):
  /// 服务端列表只派生「有会话」的 cwd,这里兑底补上刚切、还没发过消息的
  final List<String> recentCwds;

  /// cwd → 最近打开的会话文件路径:切回工作区时恢复现场
  final Map<String, String> lastSession;
  ServerProfile({
    required this.id,
    this.name = '',
    this.serverUrl = '',
    this.token = '',
    this.cwd = '',
    List<String>? recentCwds,
    Map<String, String>? lastSession,
  }) : recentCwds = recentCwds ?? const [],
       lastSession = lastSession ?? const {};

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

  ServerProfile copyWith({
    String? id,
    String? name,
    String? serverUrl,
    String? token,
    String? cwd,
    List<String>? recentCwds,
    Map<String, String>? lastSession,
  }) => ServerProfile(
    id: id ?? this.id,
    name: name ?? this.name,
    serverUrl: serverUrl ?? this.serverUrl,
    token: token ?? this.token,
    cwd: cwd ?? this.cwd,
    recentCwds: recentCwds ?? this.recentCwds,
    lastSession: lastSession ?? this.lastSession,
  );

  @override
  bool operator ==(Object other) => other is ServerProfile && other.id == id;

  @override
  int get hashCode => id.hashCode;
}
