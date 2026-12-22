import 'models.dart';

/// 转录归约:会话事件 / 历史快照 → 气泡列表(items)+ 待发队列(pendingQ)。
/// 纯归约:不读系统时钟(时间戳由调用方经 now 传入)、不发通知、不碰运行态
/// (busy / queueN / 钟差估计在 ChatController)——调用方每次调用后按原位置 _notify()
class Transcript {
  final List<ChatItem> items = [];

  /// 排队消息原文:不进气泡,轮到开跑才落盘 UI
  final List<String> pendingQ = [];

  /// 历史装载中解析失败被跳过的消息条数:applySnapshot 开头清零,loadHistory 只累加
  /// 不清零(直接调用方多次追加时计数延续)。Transcript 无日志通道,只计数,
  /// 由调用方消费该计数提示用户
  int skippedHistory = 0;

  /// id→工具项:SSE tool_end/长历史装载 O(1) 查找
  final Map<String, ToolItem> _toolIdx = {};

  /// 重连对齐后:首个队列事件只裁剪不落气泡(消息已在拉回的历史里)
  bool _queueJustSynced = false;

  /// 当前流式轮的落点(排队的已不入列,直接找尾部流式中的 assistant)
  AssistantMsg? streamingTurn() {
    final i = items.length - 1;
    if (i >= 0 &&
        items[i] is AssistantMsg &&
        (items[i] as AssistantMsg).streaming) {
      return items[i] as AssistantMsg;
    }
    return null;
  }

  AssistantMsg streamMsg({required int now}) {
    final cur = streamingTurn();
    if (cur != null) return cur;
    final a = AssistantMsg(ts: now);
    items.add(a);
    return a;
  }

  ToolItem? findTool(String id) => _toolIdx[id];

  // ---- SSE 内容事件 ----

  /// thinking 增量:落到当前流式轮(没有则新开);被工具/文本打断后再来算新的一段
  AssistantMsg onThinking(String text, {required int now}) {
    final a = streamMsg(now: now);
    if (!a.thinkOpen) {
      a.thinkOpen = true;
      a.thinkSegs++;
    }
    a.thinking += text;
    return a;
  }

  /// 正文增量:思考段就此收口
  void onDelta(String text, {required int now}) {
    final a = streamMsg(now: now);
    a
      ..thinkOpen = false
      ..text += text;
  }

  void onToolBegin(
    String id,
    String name,
    String title,
    String preview, {
    required int now,
  }) {
    final a = streamMsg(now: now)..thinkOpen = false;
    final t = ToolItem(id: id, name: name, title: title, preview: preview);
    // subagent 工具先挂 preparing 占位:盖住 tool_begin→child_begin 窗口,行渲染
    // 提前走子代理路径(👥 计数/胶囊/顶栏 agent 名);真实 child 事件到达即替换
    if (name == 'subagent') _attachPending(t);
    _addTool(a, t);
  }

  void onToolEnd(String id) {
    findTool(id)?.running = false;
  }

  /// 占位运行记录 runId 前缀:tool_begin→child_begin 窗口与快照重建盲窗里的
  /// 预备记录;首个真实 child 事件或 toolResult 到达时按前缀移除,防 ×2 重复
  static const _pendingPrefix = '~pending/';

  /// 给 subagent 工具挂 preparing 占位运行记录(agent 取工具行 title,真实
  /// agent/task 随后续 child 帧回填):盲窗兜底,让行渲染/👥 计数/胶囊立即生效
  void _attachPending(ToolItem t) {
    t.children.add(
      ChildRun(
        runId: '$_pendingPrefix${t.id}',
        agent: t.title,
        task: '',
        status: 'preparing',
      ),
    );
    t.childRev++;
  }

  /// 移除工具行上的占位运行记录(按 runId 前缀识别);有移除才 bump childRev
  void _dropPending(ToolItem tool) {
    final n0 = tool.children.length;
    tool.children.removeWhere((r) => r.runId.startsWith(_pendingPrefix));
    if (tool.children.length != n0) tool.childRev++;
  }

  /// 子代理进度:child_begin 在工具行下挂运行记录;update/end 按 runId 原地改状态。
  /// 每次变更 bump 工具行 childRev,轮指纹随之变化驱动重绘
  void onChildEvent(Map<String, dynamic> ev, {required int now}) {
    final kind = ev['t'] as String;
    if (kind == 'child_begin') {
      final callId = ev['callId'] as String;
      var tool = findTool(callId);
      if (tool == null) {
        // tool_begin 事件先于/缺失时补建胶囊(与 _applyToolResult 同思路)
        tool = ToolItem(
          id: callId,
          name: 'subagent',
          title: (ev['agent'] ?? '') as String,
        );
        _addTool(streamMsg(now: now)..thinkOpen = false, tool);
      }
      final runId = ev['runId'] as String;
      _dropPending(tool); // 真实记录到达:先清同工具上的占位,防 ×2 重复
      if (tool.children.every((r) => r.runId != runId)) {
        tool.children.add(
          ChildRun(
            runId: runId,
            agent: (ev['agent'] ?? '') as String,
            task: (ev['task'] ?? '') as String,
            // 新协议 child_begin 提前广播:phase=='preparing' 时真实进度未到
            status: (ev['phase'] ?? '') as String == 'preparing'
                ? 'preparing'
                : 'running',
            worktree: _parseWorktree(ev['worktree']),
          ),
        );
        tool.childRev++;
      }
      return;
    }
    // update / end:按 runId 找到运行记录原地改;断线重连后快照重建会丢 children(重放不含
    // child_begin),靠 update/end 新增的 callId 补挂,否则该 run 的进度/终态静默丢失
    final runId = ev['runId'] as String;
    final callId = ev['callId'] as String?;
    ToolItem? owner;
    ChildRun? r;
    int? foundIdx;
    for (final a in items.whereType<AssistantMsg>()) {
      var hit = false;
      for (final tool in a.tools) {
        final idx = tool.children.indexWhere((x) => x.runId == runId);
        if (idx < 0) continue;
        r = tool.children[idx];
        owner = tool;
        foundIdx = idx;
        hit = true;
        break;
      }
      if (hit) break;
    }
    if (r == null && callId != null) {
      var tool = findTool(callId);
      if (tool == null) {
        tool = ToolItem(
          id: callId,
          name: 'subagent',
          title: (ev['agent'] ?? '') as String,
        );
        _addTool(streamMsg(now: now)..thinkOpen = false, tool);
      }
      final nr = ChildRun(
        runId: runId,
        agent: (ev['agent'] ?? '') as String,
        task: (ev['task'] ?? '') as String,
      );
      tool.children.add(nr);
      r = nr;
      owner = tool;
    }
    if (r == null || owner == null) return;
    // update/end 任一路径遇到真实 runId:先清该工具占位(只挂占位、无 child_begin
    // 重放的断线场景在此收敛),有移除才 bump(_dropPending 自判)
    _dropPending(owner);
    // 回填:重连快照重建的工具行没有 children(快照不重放 child_begin),靠 update/end 补挂;
    // 补挂时若帧缺 agent/task 会建出空名字空任务的记录,字段到了就补(ChildRun 字段为 final,整条替换)
    String? na = ev['agent'] as String?;
    if (na != null && na.isEmpty) na = null;
    String? nt = ev['task'] as String?;
    if (nt != null && nt.isEmpty) nt = null;
    if (foundIdx != null &&
        ((r.agent.isEmpty && na != null) || (r.task.isEmpty && nt != null))) {
      final nr = ChildRun(
        runId: r.runId,
        agent: r.agent.isEmpty ? (na ?? r.agent) : r.agent,
        task: r.task.isEmpty ? (nt ?? r.task) : r.task,
        status: r.status,
        steps: r.steps,
        elapsedMs: r.elapsedMs,
        curTool: r.curTool,
        steers: r.steers,
        worktree: r.worktree,
      );
      owner.children[foundIdx] = nr;
      r = nr;
    }
    if (kind == 'child_update') {
      if (r.status == 'preparing') r.status = 'running';
      // 帧带 worktree 时整条替换(字段 final):除 worktree 外照抄旧值,增量照落
      final wt = _parseWorktree(ev['worktree']);
      if (wt != null) {
        final nr = ChildRun(
          runId: r.runId,
          agent: r.agent,
          task: r.task,
          status: r.status,
          steps: ((ev['steps'] ?? 0) as num).toInt(),
          elapsedMs: r.elapsedMs,
          curTool: (ev['curTool'] ?? '') as String,
          steers: ((ev['steers'] ?? 0) as num).toInt(),
          worktree: wt,
        );
        owner.children[owner.children.indexWhere((x) => identical(x, r))] = nr;
        r = nr;
      } else {
        r
          ..steps = ((ev['steps'] ?? 0) as num).toInt()
          ..curTool = (ev['curTool'] ?? '') as String
          ..steers = ((ev['steers'] ?? 0) as num).toInt();
      }
    } else if (kind == 'child_end') {
      r
        ..status = (ev['status'] ?? 'completed') as String
        ..steps = ((ev['steps'] ?? 0) as num).toInt()
        ..elapsedMs = ((ev['elapsedMs'] ?? 0) as num).toInt()
        ..curTool = '';
    }
    owner.childRev++;
  }

  /// 轮收尾(message_end 的完整消息):[endTs] 由调用方按服务端时间轴算好传入;
  /// live 收尾时去重(toolcall_end 可能已建工具胶囊);
  /// 整轮什么都没有(连点都没有)才整条丢弃
  void closeTurn(
    Map<String, dynamic> m, {
    required int endTs,
    required int now,
    Map<String, dynamic>? usage,
  }) {
    final cur = streamingTurn();
    final AssistantMsg a;
    if (cur != null) {
      a = cur;
    } else {
      a = AssistantMsg(ts: now);
      items.add(a);
    }
    a
      ..thinkOpen = false
      ..usage = usage
      ..endTs = endTs
      ..streaming = false;
    // tool calls from the final message (dedupe vs toolcall_end events);
    // 四项全空则丢弃(不留孤点)
    if (!_fillAssistant(a, m, dedupeTools: true)) items.remove(a);
  }

  /// 落一条 toolResult:找到(或补建)工具胶囊并填结果;
  /// 新胶囊依次找宿主:当前流式轮 → 尾部已收尾的轮 → 补一个历史轮(孤儿收容)
  void onToolResult(Map<String, dynamic> m) {
    _applyToolResult(m, hostOf: () => streamingTurn() ?? _defaultToolHost());
  }

  /// 轮次级失败:错误气泡入列(收尾仍按队列/运行态收敛,由调用方做)
  void addError(String text) {
    items.add(ErrorMsg(text));
  }

  // ---- 队列 / 收尾 ----

  /// 以服务端队列长度为准对齐本地挂起队列:轮到的消息开跑,此刻才进消息体
  void syncQueue(int n, {required int now}) {
    if (_queueJustSynced) {
      // 重连对齐后的首个队列事件:被消费的排队消息已在拉回的历史里,只裁剪防重复进气泡
      _queueJustSynced = false;
      if (pendingQ.length > n) pendingQ.removeRange(0, pendingQ.length - n);
      return;
    }
    while (pendingQ.length > n) {
      items.add(UserMsg(pendingQ.removeAt(0), ts: now));
    }
  }

  /// 轮次收尾:工具停转、流式收口(空轮补「已中止」)、去掉空轮次
  void settleTurn() {
    for (final it in items) {
      if (it is AssistantMsg) {
        for (final t2 in it.tools) {
          // 异常收尾(中止/崩溃)时 toolResult 永不到达:running 的 subagent
          // 工具在此清 '~pending/' 占位,否则占位记录永远转圈;_dropPending
          // 无占位自判不动,已完成工具不受影响
          if (t2.running && t2.name == 'subagent') _dropPending(t2);
          t2.running = false;
        }
        if (it.streaming) {
          it.streaming = false;
          if (it.text.isEmpty && it.thinking.isEmpty && it.tools.isEmpty) {
            it.stopNote = '已中止';
          }
        }
      }
    }
    items.removeWhere(
      (it) =>
          it is AssistantMsg &&
          it.text.isEmpty &&
          it.thinking.isEmpty &&
          it.stopNote.isEmpty &&
          it.tools.isEmpty,
    );
  }

  // ---- 用户消息回显对齐 ----

  static final skillCmdRe = RegExp(r'^/skill:(\S+)(?:\s([\s\S]*))?$');
  static final skillBlockRe = RegExp(
    r'^<skill\b[^>]*\bname="([^"]+)"[^>]*>[\s\S]*?</skill\s*>(?:\s+([\s\S]*))?$',
    caseSensitive: false,
  );

  /// 回显对齐用的归一键:原始命令 `/skill:name 参数` 与 SDK 展开后的
  /// `<skill …>…</skill>\n\n参数` 都归一成 (name, 参数),其余文本按全文比
  static (String, String) _echoKey(String text) {
    final m = skillCmdRe.firstMatch(text) ?? skillBlockRe.firstMatch(text);
    if (m == null) return ('', text.trim());
    return (m.group(1)!, (m.group(2) ?? '').trim());
  }

  /// 服务端回显用户消息(SDK 落盘的最终文本):本地气泡在发出时/排队转正时落的是
  /// 原文(`/skill:x 参数`),此刻换成回显文本 → 发出即见 skill 折叠,与重载后一致。
  /// 按 (skill 名, 参数) 归一匹配而不按位置:插话与排队交错时回显次序 ≠ 气泡次序;
  /// 对不上(另一端发的消息、扩展改写过)就不动,维持现状等快照对齐。
  /// 返回 matched = 是否改写了气泡,ts = 该消息的服务端时间戳(没带则 null)
  ({bool matched, int? ts}) onUserEcho(Map<String, dynamic> m) {
    final text = (m['text'] ?? '') as String;
    if (text.isEmpty) return (matched: false, ts: null);
    final key = _echoKey(text);
    for (var i = items.length - 1; i >= 0; i--) {
      final it = items[i];
      if (it is UserMsg &&
          !it.echoed &&
          !it.failed &&
          _echoKey(it.text) == key) {
        final ts = m['ts'];
        final serverTs = ts is num ? ts.toInt() : null;
        it
          ..text =
              text // 换新实例:气泡缓存按 text 身份判变
          ..ts = serverTs ?? it.ts
          ..echoed = true;
        return (matched: true, ts: serverTs);
      }
    }
    return (matched: false, ts: null);
  }

  // ---- 快照 / 历史 ----

  /// 清空转录:[keepQueue] 为 true 时保留待发队列(快照对齐用:排队消息未落盘,
  /// 快照里看不到,得留着等首个 queue 事件裁剪)
  void clear({bool keepQueue = false}) {
    items.clear();
    if (!keepQueue) pendingQ.clear();
    _toolIdx.clear();
    _queueJustSynced = false;
  }

  /// 快照对齐的转录部分:历史入列、半截消息标回 streaming。
  /// 排队中的消息未落盘,快照里看不到:先留着,等首个 queue 事件对齐裁剪
  void applySnapshot(List<dynamic> messages, {required bool running}) {
    skippedHistory = 0;
    clear(keepQueue: true);
    loadHistory(messages);
    if (running) {
      for (final it in items.reversed) {
        if (it is AssistantMsg) {
          it.streaming = true; // 快照含当前轮半截消息:标回流式,delta 续接
          // 盲窗占位:正在跑的 subagent 工具无 toolResult、children 空(重放不含
          // child_begin),要等下一个 child_update 才有记录。挂 preparing 占位,
          // 行渲染/👥 计数/胶囊立即生效;真实 child 事件/toolResult 到达即替换
          for (final t in it.tools) {
            if (t.name == 'subagent' && t.running && t.children.isEmpty) {
              _attachPending(t);
            }
          }
          break;
        }
      }
    }
    _queueJustSynced = true;
  }

  void loadHistory(List<dynamic> messages) {
    for (final raw in messages) {
      // 单条兜底:历史里一条形状不对的消息(ts 是字符串、usage 非 Map、role 缺失等)
      // 只跳过该条并计入 skippedHistory,不整段抛错——快照路径上一抛会被当成
      // 「拉不到」按退避反复重拉,每次都炸在同一坏数据上,最后落成空会话
      // 工具胶囊先于宿主入列就登记进 _toolIdx:本条半途炸掉要按 keysBefore 回滚,
      // 否则留下指向未入列宿主的孤儿索引,findTool 查得到 transcript 里没有的工具
      final keysBefore = _toolIdx.keys.toSet();
      try {
        final m = raw as Map<String, dynamic>;
        final role = m['role'] as String;
        if (role == 'user') {
          items.add(
            UserMsg(
              (m['text'] ?? '') as String,
              ts: m['ts'] as int?,
              echoed: true,
            )..steered = m['steer'] == true,
          );
        } else if (role == 'assistant') {
          final a = AssistantMsg(ts: m['ts'] as int?)
            ..usage = m['usage'] as Map<String, dynamic>?
            ..streaming = false;
          if (!_fillAssistant(a, m)) continue;
          // 历史轮的结束时刻:pi 落盘的 durationMs(模型耗时,timestamp 为起点)
          if (a.ts != null && m['durationMs'] is num) {
            a.endTs = a.ts! + (m['durationMs'] as num).toInt();
          }
          if (a.thinking.isNotEmpty) a.thinkSegs = 1; // 历史每条 assistant 消息即一段
          items.add(a);
        } else if (role == 'toolResult') {
          _applyToolResult(m);
        }
      } catch (_) {
        _toolIdx.removeWhere((k, _) => !keysBefore.contains(k));
        skippedHistory++;
      }
    }
  }

  // ---- 内部 ----

  /// child_begin 帧的 worktree 字段 → ChildRun.worktree:旧服务端/异常帧无该 key
  /// 或非 Map 时返回 null(与无 worktree 派工同形);值非 String 的键丢弃
  static Map<String, String>? _parseWorktree(dynamic raw) {
    if (raw is! Map) return null;
    return {
      for (final e in raw.entries)
        if (e.key is String && e.value is String)
          e.key as String: e.value as String,
    };
  }

  /// 填 assistant 消息体(收尾事件与历史加载共用):正文/思考/停止说明/工具胶囊;
  /// 返回是否值得保留(四项全空 false)
  bool _fillAssistant(
    AssistantMsg a,
    Map<String, dynamic> m, {
    bool dedupeTools = false,
  }) {
    a
      ..text = (m['text'] ?? '') as String
      ..thinking = (m['thinking'] ?? '') as String;
    _applyStopNote(a, m);
    _toolsFromMsg(a, m, dedupe: dedupeTools);
    return a.text.isNotEmpty ||
        a.thinking.isNotEmpty ||
        a.stopNote.isNotEmpty ||
        a.tools.isNotEmpty;
  }

  /// 添加工具项并登记索引(items 里只经此入口加工具,保证索引完整)
  void _addTool(AssistantMsg host, ToolItem t) {
    host.tools.add(t);
    _toolIdx[t.id] = t;
  }

  /// stopReason/errorMessage → 停止说明(历史加载与收尾事件共用)
  void _applyStopNote(AssistantMsg a, Map<String, dynamic> m) {
    final sr = (m['stopReason'] ?? '') as String;
    if (sr == 'aborted') a.stopNote = '已中止';
    if (sr == 'length') a.stopNote = '达到长度上限';
    if ((m['errorMessage'] ?? '') != '') {
      a.stopNote = (m['errorMessage'] as String);
    }
  }

  /// 从消息体补建工具胶囊;live 收尾时去重(toolcall_end 可能已建)
  void _toolsFromMsg(
    AssistantMsg a,
    Map<String, dynamic> m, {
    bool dedupe = false,
  }) {
    for (final tc in ((m['toolCalls'] ?? []) as List)) {
      final c = tc as Map<String, dynamic>;
      if (dedupe && findTool(c['id'] as String) != null) continue;
      _addTool(
        a,
        ToolItem(
          id: c['id'] as String,
          name: c['name'] as String,
          title: (c['title'] ?? '') as String,
          preview: (c['preview'] ?? '') as String,
        ),
      );
    }
  }

  /// 缺宿主轮时补一个已收尾的历史轮(工具结果孤儿收容)
  AssistantMsg _defaultToolHost() {
    if (items.isNotEmpty && items.last is AssistantMsg) {
      return items.last as AssistantMsg;
    }
    final h = AssistantMsg()..streaming = false;
    items.add(h);
    return h;
  }

  /// 落一条 toolResult:找到(或补建)工具胶囊并填结果;hostOf 决定新胶囊挂哪轮
  void _applyToolResult(
    Map<String, dynamic> m, {
    AssistantMsg Function()? hostOf,
  }) {
    var tool = findTool(m['toolCallId'] as String);
    if (tool == null) {
      tool = ToolItem(
        id: m['toolCallId'] as String,
        name: (m['toolName'] ?? '') as String,
      );
      _addTool(hostOf?.call() ?? _defaultToolHost(), tool);
    }
    tool
      ..result = (m['text'] ?? '') as String
      ..imgs = ((m['imgs'] ?? 0) as num).toInt()
      ..isError = m['isError'] == true
      ..running = false;
    // 占位收尾:错误结果/无 child.runs 合档时占位换不来真实记录,直接清掉,
    // 不至于永远转圈
    _dropPending(tool);
    // 子代理合档:simplify 过的 toolResult.child.runs 按行合回对应运行记录(历史重建/快照)
    final child = m['child'];
    if (child is Map && child['runs'] is List) {
      for (final r in child['runs'] as List) {
        if (r is! Map) continue;
        final runId = (r['runId'] ?? '') as String;
        if (runId.isEmpty) continue;
        final idx = tool.children.indexWhere((c) => c.runId == runId);
        final run = idx >= 0
            ? tool.children[idx]
            : ChildRun(
                runId: runId,
                agent: (r['agent'] ?? '') as String,
                task: (r['task'] ?? '') as String,
              );
        if (idx < 0) tool.children.add(run);
        run
          ..status = (r['status'] ?? 'completed') as String
          ..steps = ((r['steps'] ?? 0) as num).toInt()
          ..elapsedMs = ((r['elapsedMs'] ?? 0) as num).toInt()
          ..curTool = '';
        tool.childRev++;
      }
    }
  }
}
