import 'package:flutter/foundation.dart' show Uint8List, listEquals;

// ---------------- 消息模型 ----------------
/// One rendered row in the transcript.
abstract class ChatItem {}

class UserMsg extends ChatItem {
  String text; // 可被服务端回显改写(/skill: 展开成 <skill> 块):改写 = 换新实例
  bool runOpen = false; // expand the hidden middle of this run
  // 展开时间轴只显示该类行(null=全部),key 同折叠条 chip(req/think/ask/tool/child/fail/img/reply)
  String? runFilter;
  int? ts; // unix ms,来自服务端消息
  bool steered = false; // ⚡插话:回显前待送达,回显即已注入当前运行轮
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
      if (w == attachMark &&
          i + 1 < toks.length &&
          _attachPathRe.hasMatch(toks[i + 1])) {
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
  factory Quote.fromJson(Map<String, dynamic> j) => Quote(
    (j['text'] ?? '') as String,
    (j['source'] ?? 'assistant') as String,
  );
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
  final body = splitQuotes(raw.replaceFirst(RegExp(r'^/skill:\S+\s*'), ''))
      .text;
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

/// 子代理一次运行(ToolItem.children 的元素;live 靠 child_* 事件推进,历史靠 toolResult.child 合档)
class ChildRun {
  final String runId;
  final String agent;
  final String task;
  String status; // running | completed | failed | aborted
  int steps; // 已完成的工具调用数
  int elapsedMs;
  String curTool; // 正在跑的工具名(live);历史重建为空
  int steers; // 用户中途插话数
  ChildRun({
    required this.runId,
    required this.agent,
    required this.task,
    this.status = 'running',
    this.steps = 0,
    this.elapsedMs = 0,
    this.curTool = '',
    this.steers = 0,
  });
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
  final List<ChildRun> children = []; // subagent 工具的运行记录(并行时 >1)
  int childRev = 0; // 子代理进度版本号:child_* 事件即 bump,工具行指纹据此重绘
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

  /// SSE ui_request / 快照 asks 统一入口:新服务端带 req 对象(与 /api/status
  /// 同形);旧服务端是平铺投影(reqId/title/options/…),兜底解析
  factory UiRequest.fromEvent(Map<String, dynamic> ev) {
    final r = ev['req'];
    if (r is Map) return UiRequest.fromJson(r.cast<String, dynamic>());
    return UiRequest(
      id: (ev['reqId'] ?? '') as String,
      title: (ev['title'] ?? '') as String,
      message: ev['message'] is String ? ev['message'] as String : null,
      options: [
        for (final o in (ev['options'] ?? const []) as List)
          if (o is String && o.isNotEmpty) o,
      ],
      recommended: ev['recommended'] is int && (ev['recommended'] as int) > 0
          ? ev['recommended'] as int
          : 0,
      deadline: ev['deadline'] is int ? ev['deadline'] as int : null,
    );
  }

  /// 内容级相同(不含 id):快照与重放重复投递时免闪烁
  bool sameContent(UiRequest o) =>
      (message ?? '').trim() == (o.message ?? '').trim() &&
      recommended == o.recommended &&
      deadline == o.deadline &&
      listEquals(options, o.options);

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

// ---------------- Pi 包来源解析 ----------------
// 与服务端 packages.mjs 的 sourceKind/packageName 同口径(服务端是权威,这里为
// 安装前拦截明显打错的输入 + 各页共用短名显示;原先三处各抄一份,已收敛到此)

/// 来源分类:'npm' | 'git' | 'local';空串/打错的输入返回 null
String? packageSourceKind(String s) {
  s = s.trim();
  if (s.isEmpty) return null;
  if (RegExp(r'^npm:@?[A-Za-z0-9_./-]+(?:@[A-Za-z0-9_.^~*-]+)?$').hasMatch(s)) {
    return 'npm';
  }
  if (RegExp(r'^git:\S+$').hasMatch(s) ||
      RegExp(r'^https?://\S+$').hasMatch(s)) {
    return 'git';
  }
  if (s.startsWith('/') || s.startsWith('~')) return 'local';
  return null;
}

/// 来源 → 短名:npm:pi-tidy → pi-tidy;git:github.com/x/y → x/y;本地路径 → 末段
String packageShortName(String source) {
  var s = source.trim();
  if (s.startsWith('npm:')) {
    s = s.substring(4);
    final at = s.lastIndexOf('@');
    return at > 0 ? s.substring(0, at) : s;
  }
  final isGit = s.startsWith('git:') || s.contains('://');
  if (s.startsWith('git:')) s = s.substring(4);
  final scheme = s.indexOf('://');
  if (scheme >= 0) s = s.substring(scheme + 3);
  final hash = s.indexOf('#');
  if (hash >= 0) s = s.substring(0, hash);
  final at = s.lastIndexOf('@');
  if (at > s.lastIndexOf('/')) s = s.substring(0, at);
  if (s.endsWith('.git')) s = s.substring(0, s.length - 4);
  final segs = s
      .split('/')
      .where((x) => x.isNotEmpty && x != '.' && x != '..')
      .toList();
  if (segs.isEmpty) return s;
  return (isGit && segs.length > 2
          ? segs.sublist(segs.length - 2)
          : isGit
          ? segs
          : [segs.last])
      .join('/');
}
