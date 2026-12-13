import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart'
    show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;

import 'api.dart';

export 'util.dart' show fmtMs; // 实现收在 util.dart(与 fmtDur 相邻)

/// 项目快捷按钮(.agents/scripts 规范)的客户端模型 + 控制器。
/// 规范与服务端解析都在 server/project_scripts.mjs;这里只做展示与运行流。
/// 三类:type=run 在服务端执行并推流;send 是提示词(点=发给 AI);open 是跳转。

// ---------- 预置提示词(空态 chip / 「+」菜单发给 AI 的消息,与规范同源) ----------
// 文案以 ~/.agents/skills/project-scripts/SKILL.md 为准;原先服务端随 GET /api/scripts
// 每次回传同一大段固定文案,纯冗余,改客户端自持

final String scriptsGeneratePrompt = [
  '请按 project-scripts 规范为当前项目配置快捷按钮(先加载 skill:project-scripts,按其中的规则与自检清单执行)。',
  '要求:',
  '1. 先扫描项目已有的命令与流程:package.json scripts、Makefile/justfile、CI 配置、README、现有脚本、CLAUDE.md/AGENTS.md 的「常用命令」;已有的优先用 stub 包装,不要重写。',
  '2. 在 .agents/scripts/ 下生成常用按钮:dev / test / build 等项目有的才建,有发布流程再建 release 并加 @confirm;每个脚本写 @title/@desc,长驻服务标 @long 和 @port,产物标 @output,需要 AI 判断而非确定性执行的流程用 .md + @send。',
  '3. 写完自检:头部字段合法、bash -n 语法通过、能空跑的(--help 等)跑一次;不要执行有副作用的命令(构建/发布/安装/部署)。',
  '4. 最后逐个说明生成了哪些按钮、用途、哪些需要参数或确认。按钮会自动出现在 PiBuddy 输入框上方,不用让用户手动刷新。',
].join('\n');

String scriptsRegeneratePrompt(Iterable<String> titles) {
  final list = titles.isEmpty ? '(无)' : titles.join('、');
  return [
    '请按 project-scripts 规范(先加载 skill:project-scripts)重新扫描当前项目,补齐缺失的快捷按钮。',
    '现有按钮:$list。只补缺失的,不删不改已有的(除非明显有错)。',
    '写完自检(头部字段合法、bash -n、能空跑的跑一次;不要执行有副作用的命令),然后说明新增了哪些按钮。',
  ].join('\n');
}

class PbParam {
  final String name;
  final bool required;
  final String desc;
  final String defaultValue;
  final bool hasDefault; // 头部显式写了 [默认](含空串),区别于没写默认
  final List<String> choices;
  const PbParam({
    required this.name,
    required this.required,
    required this.desc,
    required this.defaultValue,
    this.hasDefault = false,
    required this.choices,
  });

  factory PbParam.fromMap(Map<String, dynamic> m) => PbParam(
    name: '${m['name'] ?? ''}',
    required: m['required'] == true,
    desc: '${m['desc'] ?? ''}',
    defaultValue: '${m['default'] ?? ''}',
    hasDefault: m['hasDefault'] == true,
    choices: (m['choices'] as List? ?? []).map((e) => '$e').toList(),
  );
}

class PbScript {
  final String id;
  final String file;
  final String root;
  final String title;
  final String desc;
  final String group;
  final String type;
  final String icon;
  final String confirm;
  final String then;
  final String open;
  final String prompt;
  final bool long;
  final int port;
  final List<String> outputs;
  final List<PbParam> params;
  final String? running; // 正在跑的 runId(同一脚本同时只有一个)

  const PbScript({
    required this.id,
    required this.file,
    required this.root,
    required this.title,
    required this.desc,
    required this.group,
    required this.type,
    required this.icon,
    required this.confirm,
    required this.then,
    required this.open,
    required this.prompt,
    required this.long,
    required this.port,
    required this.outputs,
    required this.params,
    required this.running,
  });

  bool get isRun => type == 'run';
  bool get isSend => type == 'send';
  bool get isOpen => type == 'open';

  factory PbScript.fromMap(Map<String, dynamic> m) => PbScript(
    id: '${m['id'] ?? ''}',
    file: '${m['file'] ?? ''}',
    root: '${m['root'] ?? ''}',
    title: '${m['title'] ?? m['id'] ?? ''}',
    desc: '${m['desc'] ?? ''}',
    group: '${m['group'] ?? ''}',
    type: '${m['type'] ?? 'run'}',
    icon: '${m['icon'] ?? ''}',
    confirm: '${m['confirm'] ?? ''}',
    then: '${m['then'] ?? ''}',
    open: '${m['open'] ?? ''}',
    prompt: '${m['prompt'] ?? ''}',
    long: m['long'] == true,
    port: (m['port'] as num?)?.toInt() ?? 0,
    outputs: (m['outputs'] as List? ?? []).map((e) => '$e').toList(),
    params: (m['params'] as List? ?? [])
        .map((e) => PbParam.fromMap(e as Map<String, dynamic>))
        .toList(),
    running: m['running'] as String?,
  );

  PbScript copyWithRunning(String? runId) => PbScript(
    id: id,
    file: file,
    root: root,
    title: title,
    desc: desc,
    group: group,
    type: type,
    icon: icon,
    confirm: confirm,
    then: then,
    open: open,
    prompt: prompt,
    long: long,
    port: port,
    outputs: outputs,
    params: params,
    running: runId,
  );
}

class RunLine {
  final String s; // out | err
  final String line;
  final int k; // 所属步骤下标(首个 ## 之前 = -1);结束后按它分步折叠
  const RunLine(this.s, this.line, [this.k = -1]);
}

class RunOutput {
  final String path;
  final String name;
  final String rel;
  final int size;
  final bool fresh; // 本次运行新产出
  final bool exists; // 文件现在还在吗(产物历史索引现查,后续构建清掉后 false)
  const RunOutput(
    this.path,
    this.name,
    this.rel,
    this.size,
    this.fresh, [
    this.exists = true,
  ]);

  factory RunOutput.fromMap(Map<String, dynamic> m) => RunOutput(
    '${m['path'] ?? ''}',
    '${m['name'] ?? ''}',
    '${m['rel'] ?? ''}',
    (m['size'] as num?)?.toInt() ?? 0,
    m['fresh'] == true,
    m['exists'] != false,
  );
}

/// 产物历史一条(一次运行的产物清单)。服务端跑完落盘 outputs.jsonl 索引,
/// 内存里的运行 30 分钟就 sweep,重启也没了 —— 靠这个跨重启可查。
class OutputRec {
  final String runId;
  final String scriptId;
  final String title;
  final String state;
  final int startedAt;
  final int endedAt;
  final String cwd;
  final List<RunOutput> outputs;
  const OutputRec(
    this.runId,
    this.scriptId,
    this.title,
    this.state,
    this.startedAt,
    this.endedAt,
    this.cwd,
    this.outputs,
  );

  factory OutputRec.fromMap(Map<String, dynamic> m) => OutputRec(
    '${m['runId'] ?? ''}',
    '${m['scriptId'] ?? ''}',
    '${m['title'] ?? ''}',
    '${m['state'] ?? ''}',
    (m['startedAt'] as num?)?.toInt() ?? 0,
    (m['endedAt'] as num?)?.toInt() ?? 0,
    '${m['cwd'] ?? ''}',
    ((m['outputs'] as List?) ?? [])
        .map((e) => RunOutput.fromMap(e as Map<String, dynamic>))
        .toList(),
  );
}

/// 产物历史:最新在前、只含 cwd;文件本体仍走 /api/scripts/file 白名单下载
Future<List<OutputRec>> fetchOutputs(Api api, String cwd) async {
  final m = await api.get('/api/scripts/outputs', {'cwd': cwd});
  return ((m['outputs'] as List?) ?? [])
      .map((e) => OutputRec.fromMap(e as Map<String, dynamic>))
      .toList();
}

class ScriptRun {
  final String id;
  final String scriptId;
  final String title;
  String state; // running | done | failed | aborted | timeout
  int startedAt; // 服务端毫秒时间戳
  int endedAt;
  int ms;
  int? code;
  bool timedOut;
  bool aborted;
  String error;
  bool detached; // 运行中但流断了(可重连)
  final List<String> steps;
  final List<RunLine> lines;
  int dropped;
  List<RunOutput> outputs;
  String logFile;
  final bool long;
  final int port;
  final String cwd;

  ScriptRun({
    required this.id,
    required this.scriptId,
    required this.title,
    this.state = 'running',
    required this.startedAt,
    this.endedAt = 0,
    this.ms = 0,
    this.code,
    this.timedOut = false,
    this.aborted = false,
    this.error = '',
    this.detached = false,
    List<String>? steps,
    List<RunLine>? lines,
    this.dropped = 0,
    List<RunOutput>? outputs,
    this.logFile = '',
    this.long = false,
    this.port = 0,
    this.cwd = '',
  }) : steps = steps ?? [],
       lines = lines ?? [],
       outputs = outputs ?? [];

  bool get running => state == 'running';
  bool get ok => state == 'done';

  factory ScriptRun.fromMap(Map<String, dynamic> m, {PbScript? script}) =>
      ScriptRun(
        id: '${m['id'] ?? ''}',
        scriptId: '${m['scriptId'] ?? script?.id ?? ''}',
        title: '${m['title'] ?? script?.title ?? ''}',
        state: '${m['state'] ?? 'running'}',
        startedAt:
            (m['startedAt'] as num?)?.toInt() ??
            DateTime.now().millisecondsSinceEpoch,
        endedAt: (m['endedAt'] as num?)?.toInt() ?? 0,
        ms: (m['ms'] as num?)?.toInt() ?? 0,
        code: (m['code'] as num?)?.toInt(),
        timedOut: m['timedOut'] == true,
        aborted: m['aborted'] == true,
        error: '${m['error'] ?? ''}',
        steps: ((m['steps'] as List?) ?? []).map((e) => '$e').toList(),
        lines: ((m['lines'] as List?) ?? [])
            .map(
              (e) => RunLine(
                '${e['s'] ?? 'out'}',
                '${e['line'] ?? ''}',
                (e['k'] as num?)?.toInt() ?? -1,
              ),
            )
            .toList(),
        dropped: (m['dropped'] as num?)?.toInt() ?? 0,
        outputs: ((m['outputs'] as List?) ?? [])
            .map((e) => RunOutput.fromMap(e as Map<String, dynamic>))
            .toList(),
        logFile: '${m['logFile'] ?? ''}',
        long: m['long'] == true || (script?.long ?? false),
        port: (m['port'] as num?)?.toInt() ?? script?.port ?? 0,
        cwd: '${m['cwd'] ?? ''}',
      );

  /// 把快照/结束事件合并进当前对象(保持引用,UI 不用重新找 run)
  void apply(Map<String, dynamic> m) {
    final n = ScriptRun.fromMap(m, script: null);
    state = n.state;
    if (m['startedAt'] != null) startedAt = n.startedAt;
    endedAt = n.endedAt;
    ms = n.ms;
    code = n.code;
    timedOut = n.timedOut;
    aborted = n.aborted;
    error = n.error;
    if (n.steps.isNotEmpty) {
      steps
        ..clear()
        ..addAll(n.steps);
    }
    if (n.lines.isNotEmpty) {
      lines
        ..clear()
        ..addAll(n.lines);
    }
    if (m['dropped'] != null) {
      dropped = n.dropped; // done 事件不带 dropped,别把「省略 N 行」徽标清零
    }
    if (n.outputs.isNotEmpty) outputs = n.outputs;
    if (n.logFile.isNotEmpty) logFile = n.logFile;
  }
}

/// 启动被拒:服务端 4xx(error=confirm 需确认 / running 已在跑 / 缺参数)
class ScriptException implements Exception {
  final String message;
  final String code;
  final String? runId;
  const ScriptException(this.message, {this.code = '', this.runId});
  @override
  String toString() => message;
}

class ScriptController extends ChangeNotifier with WidgetsBindingObserver {
  ScriptController() {
    // 回到前台立刻对账:后台期间流多半已断,不等 45s 心跳超时
    try {
      WidgetsBinding.instance.addObserver(this);
    } catch (_) {} // 测试/早于 binding 初始化时没有观察者也不影响
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) resync();
  }

  List<PbScript> scripts = [];
  String dir = '';
  String root = '';
  bool loading = false;
  bool disabled = false; // PIBUDDY_DISABLE_SCRIPTS 总开关:▷ 整个藏起来
  String? error;

  final Map<String, ScriptRun> runs = {};
  final Map<String, String> lastRun = {}; // scriptId → 最近一次 runId
  final Map<String, List<String>> lastParams =
      {}; // scriptId → 上次填的参数(表单预填/无默认值时用)
  final Map<String, StreamSubscription<Map<String, dynamic>>> _subs = {};
  final Map<String, Future<void> Function()> _cancels = {};
  final Map<String, int> _resyncTries = {}; // 流连续断开的次数,决定退避与放弃
  Api? _api;
  String? _cwd;
  String? _loadedCwd;
  String? _loadingCwd;
  int _gen = 0;
  bool _disposed = false; // dispose 后 resync 定时器回调直接放弃,不许复活订阅/ticker
  final Set<String> _reported = {}; // 已发过结束回执的 runId(重连/停止补快照不重复报)
  Timer? _ticker; // 有运行中的按钮时每秒一跳,驱动顶部浮条与菜单里的耗时

  /// 运行结束(含重连/停止时才发现已结束)的一次性回调;UI 层接通知
  void Function(ScriptRun run)? onRunFinished;

  /// 顶部浮条「已完成」段:结束后保留、点回运行卡，✕ 收走;会话内,不持久化(新→旧)
  final List<ScriptRun> recentFinished = [];

  bool get hasScripts => scripts.isNotEmpty;

  /// ▷ 转圈依据:本列表在跑 + 跨工作区仍在跑的运行——切走工作区后运行
  /// 还在续(SSE/浮条都续),只看当前 scripts 会让 ▷ 停转、菜单丢停止项。
  bool get anyRunning =>
      scripts.any((s) => s.running != null) ||
      runs.values.any((r) => r.running);

  List<ScriptRun> get activeRuns => [
    for (final r in runs.values)
      if (r.running) r,
  ];

  /// 结束入列(已停止不打扰——刚点完停止,结果就在眼前);同脚本旧完成条让位,
  /// 新→旧,最多留 2 条(再早的走脚本菜单「最近一次运行」)
  void pushRecent(ScriptRun run) {
    if (run.state == 'aborted') return;
    recentFinished.removeWhere(
      (x) => x.id == run.id || x.scriptId == run.scriptId,
    );
    recentFinished.insert(0, run);
    while (recentFinished.length > 2) {
      recentFinished.removeLast();
    }
    _notify();
  }

  void dismissRecent(String runId) {
    final n = recentFinished.length;
    recentFinished.removeWhere((x) => x.id == runId);
    if (recentFinished.length != n) _notify();
  }

  ScriptRun? operator [](String runId) => runs[runId];
  ScriptRun? runningOf(PbScript s) =>
      s.running == null ? null : runs[s.running];
  ScriptRun? lastRunOf(PbScript s) {
    final id = lastRun[s.id];
    return id == null ? null : runs[id];
  }

  PbScript? byId(String id) {
    for (final s in scripts) {
      if (s.id == id) return s;
    }
    return null;
  }

  /// 拉列表;同一目录且已在途/刚拉过则跳过(force 覆盖)
  Future<void> refresh(Api? api, String cwd, {bool force = false}) async {
    if (api == null) return;
    _api = api;
    _cwd = cwd;
    if (!force && (_loadingCwd == cwd || _loadedCwd == cwd)) return;
    final gen = ++_gen;
    _loadingCwd = cwd;
    loading = true;
    error = null;
    _notify();
    try {
      final m = await api.get('/api/scripts', {'cwd': cwd});
      if (gen != _gen) return; // 期间换目录了
      scripts = ((m['scripts'] as List?) ?? [])
          .map((e) => PbScript.fromMap(e as Map<String, dynamic>))
          .toList();
      dir = '${m['dir'] ?? ''}';
      root = '${m['root'] ?? ''}';
      disabled = m['disabled'] == true;
      _loadedCwd = cwd;
      // 服务端告知仍在跑的(如重连/换页回来):记为最近运行并接着附着
      for (final s in scripts) {
        final rid = s.running;
        if (rid == null) continue;
        lastRun[s.id] = rid;
        final r = runs[rid];
        if (r == null || !r.running) {
          final nr = runs[rid] ??= _newRun(rid, s, cwd);
          attach(api, nr);
        }
      }
      // 本地还当它在跑、服务端却不在跑了(流断过没收到 done):补一次最终快照,别让运行卡永远转圈
      for (final r in runs.values.toList()) {
        if (!r.running) continue;
        final s = byId(r.scriptId);
        if (s != null && s.running == r.id) continue;
        if (_subs.containsKey(r.id) && !r.detached) continue;
        attach(api, r);
      }
    } catch (e) {
      if (gen != _gen) return;
      error = '$e';
    } finally {
      if (gen == _gen) {
        loading = false;
        _loadingCwd = null;
        _notify();
      }
    }
  }

  /// 新建本地运行对象(三处构造点共用的字段组合)
  ScriptRun _newRun(String id, PbScript s, String cwd) => ScriptRun(
    id: id,
    scriptId: s.id,
    title: s.title,
    startedAt: DateTime.now().millisecondsSinceEpoch,
    long: s.long,
    port: s.port,
    cwd: cwd,
  );

  /// 启动:服务端返回 runId 后立刻附着推流;被拒抛 ScriptException
  Future<ScriptRun> start(
    Api api,
    String cwd,
    PbScript s,
    List<String> args,
  ) async {
    _api = api;
    _cwd = cwd;
    lastParams[s.id] = args; // 记住本次参数,下次表单预填
    Map<String, dynamic> m;
    try {
      m = await api.post(
        '/api/scripts/run?cwd=${Uri.encodeQueryComponent(cwd)}&id=${Uri.encodeQueryComponent(s.id)}',
        {
          'params': args,
          'confirm': s.confirm.isNotEmpty,
        }, // 带 @confirm 的脚本调用方必先弹过确认框
      );
    } on ApiException catch (e) {
      String code = '', msg = e.body;
      String? runId;
      try {
        final b = jsonDecode(e.body);
        code = '${b['error'] ?? ''}';
        msg = '${b['message'] ?? b['error'] ?? e.body}';
        runId = b['runId'] as String?;
      } catch (_) {}
      if (code == 'running' && runId != null) {
        // 已在跑:直接附着到那次运行
        final r = runs[runId] ??= _newRun(runId, s, cwd);
        if (r.running) attach(api, r);
        throw ScriptException('已在运行', code: code, runId: runId);
      }
      throw ScriptException(msg, code: code);
    }
    final runId = '${m['runId'] ?? ''}';
    if (runId.isEmpty) throw const ScriptException('服务端没有返回 runId');
    final r = _newRun(runId, s, cwd);
    runs[runId] = r;
    _markRunning(s.id, runId);
    attach(api, r);
    return r;
  }

  /// 附着运行流:hello 快照 → log/step 直播 → done
  void attach(Api api, ScriptRun run) {
    _subs[run.id]?.cancel();
    _cancels[run.id]?.call();
    run.detached = false;
    final conn = api.runEvents(run.id);
    _cancels[run.id] = conn.cancel;
    _subs[run.id] = conn.events.listen(
      (ev) {
        final t = '${ev['t'] ?? ''}';
        if (t == 'hello') {
          _resyncTries.remove(run.id); // 收到快照 = 连上了,断线计数清零
          final snap = ev['run'];
          if (snap is Map<String, dynamic>) _applySnap(run, snap);
        } else if (t == 'log') {
          run.lines.add(
            RunLine(
              '${ev['s'] ?? 'out'}',
              '${ev['line'] ?? ''}',
              (ev['k'] as num?)?.toInt() ?? -1,
            ),
          );
          if (run.lines.length > 2000) {
            run.lines.removeAt(0);
            run.dropped++;
          }
        } else if (t == 'step') {
          run.steps.add('${ev['name'] ?? ''}');
        } else if (t == 'done') {
          _applySnap(run, ev);
          _detach(run.id);
        }
        _notify();
      },
      onError: (_) => _onClosed(run),
      onDone: () => _onClosed(run),
    );
    _notify();
  }

  void _onClosed(ScriptRun run) {
    final wasAttached =
        _subs.containsKey(run.id) || _cancels.containsKey(run.id);
    _detach(run.id);
    if (!run.running) return _notify();
    // 流断了(切后台/网络抖动/onError 后紧跟 onDone 只记一次):运行可能还在也可能早已结束,
    // 退避自动重附着拿快照;UI 同步给重连入口
    run.detached = true;
    if (wasAttached) {
      final n = (_resyncTries[run.id] ?? 0) + 1;
      _resyncTries[run.id] = n;
      if (n <= 8) _scheduleResync(run.id, n <= 3 ? 2 : 5);
    }
    _notify();
  }

  void _scheduleResync(String runId, int seconds) {
    final api = _api;
    if (api == null) return;
    Future.delayed(Duration(seconds: seconds), () {
      if (_disposed) return; // dispose 不清 runs,回调会看到 run 还在跑而错误 attach
      final r = runs[runId];
      if (r == null ||
          !r.running ||
          (_subs.containsKey(runId) && !r.detached)) {
        return;
      }
      attach(api, r); // 连上会清零计数;再断会再排(直到 n>8 放弃,只剩手动重连)
    });
  }

  /// 回到前台 / 手动刷新:本地仍在跑的运行全部重新附着(顺带拿到服务端的最新状态)
  void resync() {
    final api = _api;
    final cwd = _cwd;
    if (api == null) return;
    for (final r in runs.values.toList()) {
      if (r.running) attach(api, r);
    }
    if (cwd != null) refresh(api, cwd, force: true);
  }

  void _detach(String runId) {
    _subs.remove(runId)?.cancel();
    _cancels.remove(runId)?.call();
  }

  void _markRunning(String scriptId, String? runId) {
    if (runId != null) lastRun[scriptId] = runId;
    scripts = [
      for (final s in scripts)
        (s.id == scriptId && s.running != runId) ? s.copyWithRunning(runId) : s,
    ];
  }

  /// 停止:服务端会带上快照——运行其实已结束时直接收尾(流断过的场景不会卡在运行中),还在跑就接着看 done
  Future<void> stop(Api api, String runId) async {
    _api = api;
    final run = runs[runId];
    try {
      final m = await api.post('/api/scripts/runs/$runId/abort');
      final snap = m['run'];
      if (run != null && snap is Map<String, dynamic>) _applySnap(run, snap);
    } catch (_) {}
    if (run != null) {
      if (run.running) {
        attach(api, run);
      } else {
        _detach(run.id);
      }
    }
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    _gen++;
    _ticker?.cancel();
    try {
      WidgetsBinding.instance.removeObserver(this);
    } catch (_) {}
    for (final k in _subs.keys.toList()) {
      _detach(k);
    }
    super.dispose();
  }

  /// 合并快照/结束事件;首次发现「运行→已结束」时发一次结束回执(重连补快照、
  /// 停止发现早已结束,都是同一条路,靠 _reported 去重)
  void _applySnap(ScriptRun run, Map<String, dynamic> m) {
    final wasRunning = run.running;
    run.apply(m);
    if (wasRunning && !run.running) {
      _markRunning(run.scriptId, null);
      if (_reported.add(run.id)) {
        pushRecent(run);
        onRunFinished?.call(run);
      }
    }
  }

  void _notify() {
    if (hasListeners) notifyListeners();
    _armTicker();
  }

  void _armTicker() {
    final need = anyRunning;
    if (need && _ticker == null) {
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _notify());
    } else if (!need && _ticker != null) {
      _ticker!.cancel();
      _ticker = null;
    }
  }
}
