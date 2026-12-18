/// 会话 SSE 事件的类型化:服务端事件名 ↔ 子类一一对应,`SseEvent.parse` 里做全部
/// 取值/转换,`_handleEvent` 只消费强类型字段。
/// 宽容度约束:原分支会抛的取值(`as String`、`as num`…toInt 收窄)保持会抛(由 onEvent
/// 的 catch 记日志),原带 `?? ''` / `?? 0` 兜底的保持兜底;未知类型得 [UnknownEv],永不抛。
/// 纯 Dart,不 import Flutter:analyze info 基线不得上涨。
library;

/// 子代理轨迹事件的阶段(child_begin / child_update / child_end)
enum ChildKind { begin, update, end }

sealed class SseEvent {
  const SseEvent({required this.seq});

  /// 服务端 SSE 层加的自增序号;`_open` 由客户端合成,无 seq
  final dynamic seq;

  /// 事件线上的名字(诊断用;日志兜底走 [nameOf],坏形状不二次抛)
  String get name;

  static String nameOf(Map<String, dynamic> ev) => '${ev['t']}';

  factory SseEvent.parse(Map<String, dynamic> ev) {
    final t = ev['t'] as String;
    final seq = ev['seq'];
    switch (t) {
      case '_open':
        return OpenEv(seq: seq);
      case 'hello':
        return HelloEv(
          seq: seq,
          busy: ev['busy'] == true,
          queued: ((ev['queued'] ?? 0) as num).toInt(),
          lastSeq: ((ev['lastSeq'] ?? 0) as num).toInt(),
        );
      case 'busy':
        return BusyEv(seq: seq);
      case 'model':
        return ModelEv(seq: seq, id: ev['id'] as String);
      case 'think_level':
      case 'thinking':
        // 服务端用同一事件名发 {level,levels} 与 {text} 两种载荷,按字段区分;
        // think_level 是等级事件的新名字(旧服务端仍发 thinking{level})
        if (t == 'think_level' || ev.containsKey('level')) {
          return ThinkLevelEv(
            seq: seq,
            level: (ev['level'] ?? '') as String,
            levels: ((ev['levels'] ?? []) as List).cast<String>(),
          );
        }
        return ThinkDeltaEv(seq: seq, text: ev['text'] as String);
      case 'delta':
        return DeltaEv(seq: seq, text: ev['text'] as String);
      case 'tool_begin':
        return ToolBeginEv(
          seq: seq,
          id: ev['id'] as String,
          toolName: (ev['name'] ?? '') as String,
          title: (ev['title'] ?? '') as String,
          preview: (ev['preview'] ?? '') as String,
        );
      case 'tool_end':
        return ToolEndEv(seq: seq, id: ev['id'] as String);
      case 'child_begin':
      case 'child_update':
      case 'child_end':
        return ChildEv(
          seq: seq,
          kind: ChildKind.values.firstWhere((k) => 'child_${k.name}' == t),
          raw: ev,
        );
      case 'assistant':
        return AssistantEv(
          seq: seq,
          message: ev['message'] as Map<String, dynamic>,
          usage: ev['usage'] as Map<String, dynamic>?,
        );
      case 'toolResult':
        return ToolResultEv(
          seq: seq,
          message: ev['message'] as Map<String, dynamic>,
        );
      case 'queue':
        return QueueEv(
          seq: seq,
          n: ((ev['n'] ?? 0) as num).toInt(),
          s: ((ev['s'] ?? 0) as num).toInt(),
        );
      case 'user':
        return UserEv(seq: seq, message: ev['message']);
      case 'ui_request':
        return UiRequestEv(seq: seq, req: ev['req']);
      case 'ui_hold':
        return UiHoldEv(seq: seq, id: ev['id']);
      case 'ui_resolve':
        return UiResolveEv(
          seq: seq,
          id: ev['id'],
          auto: ev['auto'] == true,
          raw: ev,
        );
      case 'done':
        return DoneEv(seq: seq);
      case 'error':
        return ErrorEv(seq: seq, message: ev['message']);
      default:
        return UnknownEv(seq: seq, raw: ev);
    }
  }
}

/// 连接建立(SSE 层合成,无 seq):分发处放 seq 门之前,立即触发重连对齐
class OpenEv extends SseEvent {
  const OpenEv({required super.seq});

  @override
  String get name => '_open';
}

/// 订阅首帧:以服务端为准双向对齐忙态/队列/序号基线
class HelloEv extends SseEvent {
  const HelloEv({
    required super.seq,
    required this.busy,
    required this.queued,
    required this.lastSeq,
  });

  final bool busy;
  final int queued;
  final int lastSeq;

  @override
  String get name => 'hello';
}

/// 轮次真开始(服务端 runPrompt);v 字段客户端不消费
class BusyEv extends SseEvent {
  const BusyEv({required super.seq});

  @override
  String get name => 'busy';
}

/// 模型切换(服务端还带 name,客户端不消费,parse 不碰它)
class ModelEv extends SseEvent {
  const ModelEv({required super.seq, required this.id});

  final String id;

  @override
  String get name => 'model';
}

/// 思考等级变化:levels 为空时调用方保持原值(lazy cast,坏元素迭代时才抛)
class ThinkLevelEv extends SseEvent {
  const ThinkLevelEv({
    required super.seq,
    required this.level,
    required this.levels,
  });

  final String level;
  final List<String> levels;

  @override
  String get name => 'thinking';
}

/// 思考增量
class ThinkDeltaEv extends SseEvent {
  const ThinkDeltaEv({required super.seq, required this.text});

  final String text;

  @override
  String get name => 'thinking';
}

/// 正文增量
class DeltaEv extends SseEvent {
  const DeltaEv({required super.seq, required this.text});

  final String text;

  @override
  String get name => 'delta';
}

/// 工具开始(线上的 name 字段落进 toolName:与事件名 getter [name] 让位)
class ToolBeginEv extends SseEvent {
  const ToolBeginEv({
    required super.seq,
    required this.id,
    required this.toolName,
    required this.title,
    required this.preview,
  });

  final String id;
  final String toolName;
  final String title;
  final String preview;

  @override
  String get name => 'tool_begin';
}

/// 工具结束
class ToolEndEv extends SseEvent {
  const ToolEndEv({required super.seq, required this.id});

  final String id;

  @override
  String get name => 'tool_end';
}

/// 子代理轨迹:transcript 仍收 raw map(非目标),kind 仅供识别阶段
class ChildEv extends SseEvent {
  const ChildEv({required super.seq, required this.kind, required this.raw});

  final ChildKind kind;
  final Map<String, dynamic> raw;

  @override
  String get name => 'child_${kind.name}';
}

/// 轮终点消息(usage 兜底取 message.usage 在调用方:parse 时还拿不到 m)
class AssistantEv extends SseEvent {
  const AssistantEv({
    required super.seq,
    required this.message,
    required this.usage,
  });

  final Map<String, dynamic> message;
  final Map<String, dynamic>? usage;

  @override
  String get name => 'assistant';
}

/// 工具结果消息
class ToolResultEv extends SseEvent {
  const ToolResultEv({required super.seq, required this.message});

  final Map<String, dynamic> message;

  @override
  String get name => 'toolResult';
}

/// 队列变化:n=followUp 长度(消费),s=待送达插话数(客户端不消费)
class QueueEv extends SseEvent {
  const QueueEv({required super.seq, required this.n, required this.s});

  final int n;
  final int s;

  @override
  String get name => 'queue';
}

/// 用户消息回显(message 原样透传,形状归 Transcript 校)
class UserEv extends SseEvent {
  const UserEv({required super.seq, required this.message});

  final dynamic message;

  @override
  String get name => 'user';
}

/// 决策卡请求(req 原样透传,非 Map 时调用方静默忽略)
class UiRequestEv extends SseEvent {
  const UiRequestEv({required super.seq, required this.req});

  final dynamic req;

  @override
  String get name => 'ui_request';
}

/// 服务端撤卡倒计时(id 原样透传,isCurrent 只做相等比较)
class UiHoldEv extends SseEvent {
  const UiHoldEv({required super.seq, required this.id});

  final dynamic id;

  @override
  String get name => 'ui_hold';
}

/// 卡唯一终态(value/cancelled 等余量字段在 raw 里,客户端不消费)
class UiResolveEv extends SseEvent {
  const UiResolveEv({
    required super.seq,
    required this.id,
    required this.auto,
    required this.raw,
  });

  final dynamic id;
  final bool auto;
  final Map<String, dynamic> raw;

  @override
  String get name => 'ui_resolve';
}

/// 轮次收尾(at/aborted 附加字段客户端不消费)
class DoneEv extends SseEvent {
  const DoneEv({required super.seq});

  @override
  String get name => 'done';
}

/// 轮次级失败(message 原样透传,插值即文案)
class ErrorEv extends SseEvent {
  const ErrorEv({required super.seq, required this.message});

  final dynamic message;

  @override
  String get name => 'error';
}

/// 未知类型兜底:解析永不抛,分发处直接 return(与原 if-else 链落空同义)
class UnknownEv extends SseEvent {
  const UnknownEv({required super.seq, required this.raw});

  final Map<String, dynamic> raw;

  @override
  String get name => '${raw['t']}';
}
