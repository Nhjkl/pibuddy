// SessionInfo/UiRequest/WorkspaceInfo + orderWorkspaces/packageShortName(会话·工作区·包来源)
part of 'models.dart';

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

  /// git toplevel 绝对路径;非 git 工作区为 null(worktree 入口只对非 null 开放)
  final String? repo;
  const WorkspaceInfo({
    required this.cwd,
    required this.name,
    required this.parent,
    this.sessionCount = 0,
    this.running = 0,
    this.modified = 0,
    this.pinned = false,
    this.fromRecent = false,
    this.repo,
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
    repo: j['repo'] is String ? j['repo'] as String : null,
  );
}

/// git worktree 一行(GET /api/worktrees?repo= 的 worktrees[] 项)
class WorktreeInfo {
  final String name, path, branch;
  final bool dirty; // 有未提交改动:移除需确认 + force

  /// 树名下会话数/在跑数(服务端从工作区派生缓存取,旧服务端缺 key 兜 0;
  /// 客户端已拉过 sessions[wt.path] 时以缓存长度为准)
  final int sessionCount, running;
  const WorktreeInfo({
    required this.name,
    required this.path,
    required this.branch,
    this.dirty = false,
    this.sessionCount = 0,
    this.running = 0,
  });

  factory WorktreeInfo.fromJson(Map<String, dynamic> j) => WorktreeInfo(
    name: (j['name'] ?? '') as String,
    path: (j['path'] ?? '') as String,
    branch: (j['branch'] ?? '') as String,
    dirty: j['dirty'] == true,
    sessionCount: ((j['sessionCount'] ?? 0) as num).toInt(),
    running: ((j['running'] ?? 0) as num).toInt(),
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

// ---------------- Pi 包来源 ----------------
// 与服务端 packages.mjs 的 packageName 同口径(服务端是权威),各页共用短名显示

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
