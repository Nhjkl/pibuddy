// 消息模型:ChatItem 实体(UserMsg/AssistantMsg/ToolItem…)与附件、引用的解析/序列化函数
part of 'models.dart';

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
  // running | preparing | completed | failed | aborted;preparing = 占位/child_begin
  // phase 预备态:真实进度(首条 child_update)未到,UI 按运行中转圈
  String status;
  int steps; // 已完成的工具调用数
  int elapsedMs;
  String curTool; // 正在跑的工具名(live);历史重建为空
  int steers; // 用户中途插话数
  final Map<String, String>?
  worktree; // 运行所在 git worktree{name,path,branch};worktree 派工才有,否则 null
  ChildRun({
    required this.runId,
    required this.agent,
    required this.task,
    this.status = 'running',
    this.steps = 0,
    this.elapsedMs = 0,
    this.curTool = '',
    this.steers = 0,
    this.worktree,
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
