import '../api.dart';
import '../settings.dart';

// ---------------- Pi 扩展轻量摘要(异步拉取 + 内存短缓存) ----------------

/// 设置页「Pi 扩展」三项的只读摘要。
/// 某字段为 null 表示该接口未返回预期列表(离线 / 旧服务端 / 加载中),界面静默隐藏。
class ExtSummary {
  final int? skillsEnabled;
  final int? skillsTotal;
  final int? agentsEnabled;
  final int? agentsTotal;
  final int? mcpCount;
  final int? extensionsCount;
  final int? extensionsErrors;
  final DateTime fetchedAt;

  const ExtSummary({
    this.skillsEnabled,
    this.skillsTotal,
    this.agentsEnabled,
    this.agentsTotal,
    this.mcpCount,
    this.extensionsCount,
    this.extensionsErrors,
    required this.fetchedAt,
  });
}

/// 按 (serverUrl, cwd) 隔离的内存缓存:二次进入设置页即刻显示,超 TTL 静默刷新。
class ExtSummaryCache {
  static const _ttl = Duration(seconds: 30);
  static final Map<String, ExtSummary> _entries = {};

  static String keyOf(Settings s) => '${s.serverUrl.trim()}\x00${s.cwd.trim()}';

  static ExtSummary? peek(String key) => _entries[key];

  static bool isFresh(String key) {
    final hit = _entries[key];
    return hit != null && DateTime.now().difference(hit.fetchedAt) < _ttl;
  }

  static void clear() => _entries.clear();

  /// 拉取 GET /api/overview(服务端一次聚合三域计数,各域自身带 TTL 缓存;单项失败为 null)
  static Future<ExtSummary?> fetch(Settings settings) async {
    if (settings.serverUrl.trim().isEmpty) return null;
    final key = keyOf(settings);
    final api = Api(settings.serverUrl, settings.token);
    final q = settings.cwd.isEmpty
        ? null
        : <String, String>{'cwd': settings.cwd};

    Map<String, dynamic>? res;
    try {
      res = await api.get('/api/overview', q);
    } catch (_) {
      return _entries[key]; // 全部失败:保留上次可用结果或静默空白
    }

    int? skillsEnabled;
    int? skillsTotal;
    final sk = res['skills'];
    if (sk is Map) {
      skillsTotal = sk['total'] is int ? sk['total'] as int : null;
      skillsEnabled = sk['enabled'] is int ? sk['enabled'] as int : null;
    }

    int? agentsEnabled;
    int? agentsTotal;
    final ag = res['agents'];
    if (ag is Map) {
      agentsTotal = ag['count'] is int ? ag['count'] as int : null;
      agentsEnabled = ag['enabled'] is int ? ag['enabled'] as int : null;
    }

    int? mcpCount;
    final mc = res['mcp'];
    if (mc is Map && mc['count'] is int) mcpCount = mc['count'] as int;

    int? extCount;
    int? extErrors;
    final ex = res['extensions'];
    if (ex is Map) {
      extCount = ex['count'] is int ? ex['count'] as int : null;
      extErrors = ex['errors'] is int ? ex['errors'] as int : null;
    }

    // 四域全 null(旧服务端/全部失败):不写空缓存
    if (skillsTotal == null &&
        agentsTotal == null &&
        mcpCount == null &&
        extCount == null) {
      return _entries[key];
    }

    final summary = ExtSummary(
      skillsEnabled: skillsEnabled,
      skillsTotal: skillsTotal,
      agentsEnabled: agentsEnabled,
      agentsTotal: agentsTotal,
      mcpCount: mcpCount,
      extensionsCount: extCount,
      extensionsErrors: extErrors,
      fetchedAt: DateTime.now(),
    );
    _entries[key] = summary;
    return summary;
  }
}
