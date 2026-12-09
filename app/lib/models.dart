import 'dart:convert';

import 'package:flutter/foundation.dart' show Uint8List, kIsWeb;
import 'store.dart';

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
    if (active == null || !list.any((s) => s.id == active))
      active = list.first.id;
    return (list, active);
  }

  static Future<void> save(
    List<ServerProfile> list,
    String activeId,
  ) async {
    final p = Store.instance;
    await p.setString(kList, jsonEncode(list.map((s) => s.toJson()).toList()));
    await p.setString(kActive, activeId);
  }
}

/// One rendered row in the transcript.
abstract class ChatItem {}

class UserMsg extends ChatItem {
  String text; // 可被服务端回显改写(/skill: 展开成 <skill> 块):改写 = 换新实例
  bool runOpen = false; // expand the hidden middle of this run
  int? ts; // unix ms,来自服务端消息
  bool steered = false; // ⚡插话:已注入当前运行轮
  bool failed = false; // 发送失败:气泡打标,草稿已还原输入框,可重发
  bool echoed = false; // 文本已与服务端落盘文本对齐(回显过,或来自历史快照)
  UserMsg(this.text, {this.ts, this.echoed = false});
}

/// 已上传待发送的图片:缩略图字节 + 服务器路径
class PendingImage {
  final String serverPath;
  final Uint8List thumb;
  PendingImage(this.serverPath, this.thumb);
}

/// 单个附件上限(与服务端 UPLOAD_MAX 一致;超限在前端就拦,不白传一遍)
const int attachMaxBytes = 15 * 1024 * 1024;

/// 已上传待发送的文件(非图片):原名 + 大小 + 服务器路径。
/// 发送时与图片一样以 `[附件] <path>` 行拼进消息,AI 按扩展名选工具读。
class PendingFile {
  final String name;
  final int size;
  final String serverPath;
  PendingFile(this.name, this.size, this.serverPath);
}

/// 在途上传进度(输入栏 chip 显示)
class UploadProgress {
  final String name;
  final int sent;
  final int total;
  const UploadProgress(this.name, this.sent, this.total);
}

/// 附件消息行前缀:气泡按 `<前缀> <绝对路径>` 识别附件,其余文字原样显示
const attachMark = '[附件]';

final _attachPathRe = RegExp(r'^/\S+$');
final _imgPathRe = RegExp(
  r'^/\S+\.(?:jpe?g|png|gif|webp|bmp)$',
  caseSensitive: false,
);

/// 文件名里的扩展名(小写,不含点;无扩展名返回 '')
String fileExt(String name) {
  final base = name.split('/').last;
  final i = base.lastIndexOf('.');
  return i > 0 ? base.substring(i + 1).toLowerCase() : '';
}

/// 路径是 AI 能直接看的图片(read 工具支持 jpg/png/gif/webp/bmp)
bool isImagePath(String p) => _imgPathRe.hasMatch(p);

/// 用户消息文本 → (剩余文字, 附件路径列表)。每行按空白切分:
/// `[附件] <绝对路径>` 两个 token 合成一个附件;裸图片路径(旧消息)也算附件。
({String text, List<String> attachments}) parseAttachments(String raw) {
  final attachments = <String>[];
  final lines = <String>[];
  for (final line in raw.split('\n')) {
    final toks = line.split(RegExp(r'\s+'));
    final words = <String>[];
    for (var i = 0; i < toks.length; i++) {
      final w = toks[i];
      if (w.isEmpty) continue;
      if (w == attachMark && i + 1 < toks.length && _attachPathRe.hasMatch(toks[i + 1])) {
        i++;
        attachments.add(toks[i]);
        continue;
      }
      if (_imgPathRe.hasMatch(w)) {
        attachments.add(w);
        continue;
      }
      words.add(w);
    }
    lines.add(words.join(' '));
  }
  return (text: lines.join('\n'), attachments: attachments);
}

// ---------------- 选区引用 ----------------

/// 输入框里待发送的一段引用(长按答案选区 →「引用」)。发送时序列化成引用块
/// 放在正文前,气泡再按引用块渲染成卡片;服务端只当普通文本,零改动
class Quote {
  final String text;
  final String source; // 'assistant' | 'user'
  const Quote(this.text, this.source);
  factory Quote.fromJson(Map<String, dynamic> j) =>
      Quote((j['text'] ?? '') as String, (j['source'] ?? 'assistant') as String);
  Map<String, dynamic> toJson() => {'text': text, 'source': source};

  @override
  bool operator ==(Object other) =>
      other is Quote && other.text == text && other.source == source;
  @override
  int get hashCode => Object.hash(text, source);
}

const int quoteMaxLen = 2000; // 单条引用上限:超出截断(chip 标「已截断」)
const int quoteMax = 3; // 每条消息最多带几段引用

/// 引用块线格式(沿用 OhMyBuddy 的 blockquote,模型 / pi CLI / 网页端裸看都成立):
/// ```
/// > [Quoted text · assistant]
/// > 被引用的那一段
/// > 第二行
///
/// 正文……
/// ```
/// 只认消息开头的连续引用块(首行标记 + 若干 `> ` 行 + 空行),之后的文字原样返回
final _quoteHeadRe = RegExp(r'^> \[Quoted text · (assistant|user)\]$');
final _quoteLineRe = RegExp(r'^> ?(.*)$');

/// 用户消息原文 → (引用列表, 其余文字)。其余文字含 `[附件]` 行,交由 parseAttachments
({List<Quote> quotes, String text}) splitQuotes(String raw) {
  final quotes = <Quote>[];
  final lines = raw.split('\n');
  var i = 0;
  while (i < lines.length) {
    final h = _quoteHeadRe.firstMatch(lines[i]);
    if (h == null) break;
    final buf = <String>[];
    i++;
    while (i < lines.length) {
      final m = _quoteLineRe.firstMatch(lines[i]);
      if (m == null) break;
      buf.add(m.group(1)!);
      i++;
    }
    quotes.add(Quote(buf.join('\n'), h.group(1)!));
    // 块与正文(或下一块)之间的空行
    if (i < lines.length && lines[i].trim().isEmpty) i++;
  }
  return (quotes: quotes, text: lines.sublist(i).join('\n'));
}

/// 引用列表 → 引用块文本;每块 = 标记行 + `> ` 逐行 + 空行。无引用返回 ''
String serializeQuotes(List<Quote> quotes) {
  final sb = StringBuffer();
  for (final q in quotes) {
    sb.writeln('> [Quoted text · ${q.source}]');
    for (final line in q.text.split('\n')) {
      sb.writeln('> $line');
    }
    sb.writeln();
  }
  return sb.toString();
}

/// 排队 chip 的标签:去掉 `/skill:` 前缀与引用块后的正文(换行折空);
/// 只有引用没有正文时给个占位,不让 chip 空着
String queueLabel(String raw) {
  final body = splitQuotes(raw.replaceFirst(RegExp(r'^/skill:\S+\s*'), '')).text;
  final l = body.replaceAll('\n', ' ').trim();
  return l.isEmpty ? '(仅引用)' : l;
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
  int? ts; // 轮开始时刻(unix ms):实时 = 首个事件到达,历史 = 服务端 timestamp
  int? endTs; // 轮结束时刻:实时 = message_end 到达;历史 = ts + 服务端 durationMs。折叠条耗时用它算收敛值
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
  int imgs = 0; // 结果里的图片数(字节按需经 /api/toolimg 拉,不随 messages 接口传输)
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

  /// 末条消息摘要(服务端从 jsonl 提取;旧服务端没有 → '')
  final String preview;

  /// 未读凭据:该会话最后一次 PiBuddy 收尾的时间(ms)/是否中止;旧服务端没有 → 0/false
  final int settledAt;
  final bool settledAborted;
  SessionInfo(
    this.id,
    this.name,
    this.path,
    this.modified,
    this.messageCount, {
    this.running = false,
    this.cwd = '',
    this.isTemp = false,
    this.preview = '',
    this.settledAt = 0,
    this.settledAborted = false,
  });

  /// 服务端 /api/sessions 行 → 实体(缺字段给安全默认值;cwd 缺省退回 [cwdFallback])
  factory SessionInfo.fromMap(
    Map j, {
    String cwdFallback = '',
    bool temp = false,
  }) => SessionInfo(
    (j['id'] ?? '') as String,
    (j['name'] ?? '') as String,
    (j['path'] ?? '') as String,
    (j['modified'] ?? '') as String,
    ((j['messageCount'] ?? 0) as num).toInt(),
    running: j['running'] == true,
    cwd: (j['cwd'] ?? cwdFallback) as String,
    isTemp: temp,
    preview: (j['preview'] ?? '') as String,
    settledAt: ((j['settledAt'] ?? 0) as num).toInt(),
    settledAborted: j['settledAborted'] == true,
  );

  /// 不可变实体:改字段用 copyWith
  SessionInfo copyWith({String? name}) => SessionInfo(
    id,
    name ?? this.name,
    path,
    modified,
    messageCount,
    running: running,
    cwd: cwd,
    isTemp: isTemp,
    preview: preview,
    settledAt: settledAt,
    settledAborted: settledAborted,
  );
}

/// 决策卡(ask_user):SSE ui_request 的 req 载荷 → 输入区上方的单选卡片。
/// 服务端 sequential 保证同会话至多一张挂起;应答走 ui_response,取消 resolve undefined。
class UiRequest {
  final String id; // reqId:应答回传、旧回调免疫、快照/SSE 重复投递去重
  final String title; // 问题本体
  final String? message; // 可选背景说明(hint),非第二问
  final List<String> options; // 2-4 个互斥选项
  final bool allowCustom; // 服务端恒 true:永远允许自定义文本回答
  final int recommended; // 推荐项索引:卡片高亮 + 倒计时到期的默认选择(旧服务端没发 → 0)
  final int? autoDelaySec; // 倒计时秒数;null = 服务端不倒计时,卡一直等用户
  final int? deadline; // 服务端时钟的到期 epoch ms(快照恢复时折算剩余;手机时钟可能与服务端有偏差,只做夹紧)
  UiRequest({
    required this.id,
    required this.title,
    this.message,
    required this.options,
    this.allowCustom = true,
    this.recommended = 0,
    this.autoDelaySec,
    this.deadline,
  });

  /// 推荐项(索引越界退回第一项;无选项 null)
  String? get recommendedOption => options.isEmpty
      ? null
      : options[recommended.clamp(0, options.length - 1)];

  factory UiRequest.fromJson(Map<String, dynamic> j) => UiRequest(
    id: (j['id'] ?? '') as String,
    title: (j['title'] ?? '') as String,
    message: j['message'] is String ? j['message'] as String : null,
    options: [
      for (final o in (j['options'] ?? const []) as List)
        if (o is String && o.isNotEmpty) o,
    ],
    allowCustom: j['allowCustom'] != false,
    recommended: j['recommended'] is int && (j['recommended'] as int) > 0
        ? j['recommended'] as int
        : 0,
    autoDelaySec: j['autoDelaySec'] is int && (j['autoDelaySec'] as int) > 0
        ? j['autoDelaySec'] as int
        : null,
    deadline: j['deadline'] is int ? j['deadline'] as int : null,
  );
}

/// 工作区一行(GET /api/workspaces 的 workspaces[] 项):
/// 服务端从会话文件派生,fromRecent = 客户端刚切、服务端还没有会话
class WorkspaceInfo {
  final String cwd, name, parent;
  final int sessionCount, running;
  final int modified; // 最新会话时间 ms;0 = 还没有会话
  final bool pinned, fromRecent;
  const WorkspaceInfo({
    required this.cwd,
    required this.name,
    required this.parent,
    this.sessionCount = 0,
    this.running = 0,
    this.modified = 0,
    this.pinned = false,
    this.fromRecent = false,
  });

  factory WorkspaceInfo.fromJson(Map<String, dynamic> j) => WorkspaceInfo(
    cwd: (j['cwd'] ?? '') as String,
    name: (j['name'] ?? '') as String,
    parent: (j['parent'] ?? '') as String,
    sessionCount: ((j['sessionCount'] ?? 0) as num).toInt(),
    running: ((j['running'] ?? 0) as num).toInt(),
    modified: ((j['modified'] ?? 0) as num).toInt(),
    pinned: j['pinned'] == true,
    fromRecent: j['fromRecent'] == true,
  );
}

/// 工作区排序:置顶(按 pins 顺序)→ 最近切换(按客户端顺序)→ 其余按最近会话时间倒序;
/// 同 cwd 只保留一条。纯函数,可单测
List<WorkspaceInfo> orderWorkspaces(
  List<WorkspaceInfo> list,
  List<String> pins,
  List<String> recentCwds,
) {
  final pool = <String, WorkspaceInfo>{for (final w in list) w.cwd: w};
  final out = <WorkspaceInfo>[];
  void take(String cwd) {
    final w = pool.remove(cwd);
    if (w != null) out.add(w);
  }

  for (final p in pins) {
    take(p);
  }
  for (final r in recentCwds) {
    take(r);
  }
  final rest = pool.values.toList()
    ..sort((a, b) => b.modified.compareTo(a.modified));
  out.addAll(rest);
  return out;
}
