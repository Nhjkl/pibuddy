import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'skill_info.dart';
import 'store.dart';

/// 本机 skill 偏好:置顶列表 + 最近使用时间(驱动 `/` 联想面板排序与详情「上次用」)。
/// 不存服务端:换手机互不干扰,包内/全局/项目 skill 统一按 name 记。
class SkillPrefs extends ChangeNotifier {
  static SkillPrefs instance = SkillPrefs();

  /// 排序加权窗口:30 天内用过排在未用过的 skill 前面
  static const recentWindow = Duration(days: 30);

  /// 持久化保留上限:清掉超过 90 天或超出条数的陈旧记录,避免 JSON 无限增长
  static const _retainWindow = Duration(days: 90);
  static const _maxRecent = 100;

  final DateTime Function() _now;
  final List<String> _pins = [];
  final Map<String, int> _recent = {}; // skill name -> epoch ms
  Map<String, SkillUsage> _usage = {}; // 服务端扫会话得来的用量:key = SKILL.md 路径或 name:<名>
  bool _loaded = false;

  SkillPrefs({DateTime Function()? clock}) : _now = clock ?? DateTime.now;

  /// 测试重建单例,避免前序测试残留的置顶/最近记录污染后续用例
  static void reset({DateTime Function()? clock}) {
    instance = SkillPrefs(clock: clock);
  }

  List<String> get pins => List.unmodifiable(_pins);

  bool isPinned(String name) => _pins.contains(name);

  DateTime? lastUsed(String name) {
    final ms = _recent[name];
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  /// 是否落在最近加权窗口内(30 天)
  bool isRecent(String name) {
    final ms = _recent[name];
    if (ms == null) return false;
    return _now().millisecondsSinceEpoch - ms <= recentWindow.inMilliseconds;
  }

  /// 服务端用量按路径找,找不到再按名字(老路径 / 已删 skill 的历史记录也能对上)
  SkillUsage? usageOf(SkillInfo s) =>
      _usage[s.path] ?? (s.path.isEmpty ? null : _usage['name:${s.name}']);

  /// ChatController 拉到 GET /api/skills/usage 后回灌;空列表也要设(换机器/清会话后别留着旧的)
  void setUsage(Iterable<SkillUsage> list) {
    _usage = {for (final u in list) u.key: u};
    notifyListeners();
  }

  /// 本机点选时间与服务端最近一次(含桌面端 Pi 会话、模型自动匹配)取较晚者
  DateTime? lastUsedAnywhere(SkillInfo s) {
    final local = lastUsed(s.name);
    final remote = DateTime.tryParse(usageOf(s)?.last ?? '');
    if (local == null) return remote;
    if (remote == null) return local;
    return remote.isAfter(local) ? remote : local;
  }

  /// 本机或服务端任一处 30 天内用过(面板的「最近」标)
  bool isRecentAnywhere(SkillInfo s) {
    final d = lastUsedAnywhere(s);
    if (d == null) return false;
    return _now().millisecondsSinceEpoch - d.millisecondsSinceEpoch <= recentWindow.inMilliseconds;
  }

  /// 从 [Store.instance] 读回偏好(失败静默,保持当前内存态)
  Future<void> load() async {
    _loaded = true;
    try {
      final p = Store.instance;
      final savedPins = await p.getStringList(K.skillPins);
      _pins.clear();
      if (savedPins != null) {
        for (final name in savedPins) {
          if (name.isNotEmpty && !_pins.contains(name)) _pins.add(name);
        }
      }
      _recent.clear();
      final raw = await p.getString(K.skillRecent);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          for (final e in decoded.entries) {
            final k = e.key;
            final v = e.value;
            if (k is String && k.isNotEmpty && v is num) {
              _recent[k] = v.toInt();
            }
          }
        }
      }
      notifyListeners();
    } catch (_) {}
  }

  /// 已 load 或内存已有写入时跳过,供独立打开的页面/测试惰性触发
  Future<void> ensureLoaded() => _loaded ? Future.value() : load();

  Future<void> togglePin(String name) async {
    if (name.isEmpty) return;
    _loaded = true;
    if (!_pins.remove(name)) _pins.add(name);
    notifyListeners();
    try {
      await Store.instance.setStringList(K.skillPins, _pins);
    } catch (_) {}
  }

  Future<void> markUsed(String name) async {
    if (name.isEmpty) return;
    _loaded = true;
    final nowMs = _now().millisecondsSinceEpoch;
    _recent[name] = nowMs;
    _pruneRecent(nowMs);
    notifyListeners();
    try {
      await Store.instance.setString(K.skillRecent, jsonEncode(_recent));
    } catch (_) {}
  }

  void _pruneRecent(int nowMs) {
    final cutoff = nowMs - _retainWindow.inMilliseconds;
    _recent.removeWhere((_, ms) => ms < cutoff);
    if (_recent.length <= _maxRecent) return;
    final entries = _recent.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    _recent
      ..clear()
      ..addEntries(entries.take(_maxRecent));
  }

  /// `/` 联想面板排序:
  /// 1. 有查询词时名称前缀匹配永远优先(防止描述里碰巧含查询词的置顶项抢掉精确前缀)
  /// 2. 同匹配度内:置顶(按 pin 顺序) → 30 天内用过(本机点选与服务端会话统计取较晚,越近越靠前)
  ///    → 都没在窗口内用过时历史用量多的靠前 → 名称
  int compareForPanel(SkillInfo a, SkillInfo b, String query) {
    final q = query.toLowerCase();
    if (q.isNotEmpty) {
      final an = a.name.toLowerCase().startsWith(q) ? 0 : 1;
      final bn = b.name.toLowerCase().startsWith(q) ? 0 : 1;
      if (an != bn) return an - bn;
    }
    final pa = _pins.indexOf(a.name);
    final pb = _pins.indexOf(b.name);
    if (pa >= 0 || pb >= 0) {
      if (pa >= 0 && pb >= 0) return pa.compareTo(pb);
      return pa >= 0 ? -1 : 1;
    }
    final now = _now().millisecondsSinceEpoch;
    final win = recentWindow.inMilliseconds;
    // 窗口内用过的返回时间戳,否则 -1
    int recentMs(SkillInfo s) {
      final d = lastUsedAnywhere(s);
      if (d == null) return -1;
      return now - d.millisecondsSinceEpoch <= win ? d.millisecondsSinceEpoch : -1;
    }

    final ra = recentMs(a);
    final rb = recentMs(b);
    if (ra >= 0 || rb >= 0) {
      if (ra != rb) return rb.compareTo(ra); // 越近越靠前
    }
    final ta = usageOf(a)?.total ?? 0;
    final tb = usageOf(b)?.total ?? 0;
    if (ta != tb) return tb.compareTo(ta);
    return a.name.compareTo(b.name);
  }
}
