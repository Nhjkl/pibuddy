part of 'settings_screen.dart';

// ---------------- Pi 扩展轻量摘要(异步拉取 + 内存短缓存) ----------------

/// 设置页「Pi 扩展」四项的只读摘要。
/// 某字段为 null 表示该接口未返回预期列表(离线 / 旧服务端 / 加载中),界面静默隐藏。
class _ExtSummary {
  final int? skillsEnabled;
  final int? skillsTotal;
  final int? packagesTotal;
  final int? packagesFailures;
  final int? packagesUpdatable; // 仅在 Pi 包管理页手动跑过检查更新后保留
  final int? mcpCount;
  final int? extensionsCount;
  final int? extensionsErrors;
  final DateTime fetchedAt;

  const _ExtSummary({
    this.skillsEnabled,
    this.skillsTotal,
    this.packagesTotal,
    this.packagesFailures,
    this.packagesUpdatable,
    this.mcpCount,
    this.extensionsCount,
    this.extensionsErrors,
    required this.fetchedAt,
  });

  _ExtSummary withPackagesUpdatable(int? count) => _ExtSummary(
    skillsEnabled: skillsEnabled,
    skillsTotal: skillsTotal,
    packagesTotal: packagesTotal,
    packagesFailures: packagesFailures,
    packagesUpdatable: count,
    mcpCount: mcpCount,
    extensionsCount: extensionsCount,
    extensionsErrors: extensionsErrors,
    fetchedAt: fetchedAt,
  );
}

/// 按 (serverUrl, cwd) 隔离的内存缓存:二次进入设置页即刻显示,超 TTL 静默刷新。
/// 不主动触发 GET /api/packages?updates=1(联网慢且会频繁打 npm/git),
/// 可更新包数量由 Pi 包管理页检查完后回写到这里。
class _ExtSummaryCache {
  static const _ttl = Duration(seconds: 30);
  static final Map<String, _ExtSummary> _entries = {};
  static final Map<String, int> _updatable = {};

  static String keyOf(Settings s) => '${s.serverUrl.trim()}\x00${s.cwd.trim()}';

  static _ExtSummary? peek(String key) {
    final hit = _entries[key];
    if (hit == null) return null;
    final upd = _updatable[key];
    if (hit.packagesUpdatable == upd) return hit;
    final merged = hit.withPackagesUpdatable(upd);
    _entries[key] = merged;
    return merged;
  }

  static bool isFresh(String key) {
    final hit = _entries[key];
    return hit != null && DateTime.now().difference(hit.fetchedAt) < _ttl;
  }

  /// 回写可更新包数;null 表示包列表变动(安装/卸载),清掉旧记录避免误报
  static _ExtSummary? setPackagesUpdatable(String key, int? count) {
    if (count == null) {
      _updatable.remove(key);
    } else {
      _updatable[key] = count;
    }
    final hit = _entries[key];
    if (hit == null) return null;
    final next = hit.withPackagesUpdatable(count);
    _entries[key] = next;
    return next;
  }

  static void clear() {
    _entries.clear();
    _updatable.clear();
  }

  /// 并行拉取 4 个纯本地盘接口,单项失败不影响其余三项
  static Future<_ExtSummary?> fetch(Settings settings) async {
    if (settings.serverUrl.trim().isEmpty) return null;
    final key = keyOf(settings);
    final api = Api(settings);
    final q = settings.cwd.isEmpty ? null : <String, String>{'cwd': settings.cwd};

    Future<Map<String, dynamic>?> safeGet(
      String path, [
      Map<String, String>? query,
    ]) async {
      try {
        return await api.get(path, query);
      } catch (_) {
        return null;
      }
    }

    final results = await Future.wait<Map<String, dynamic>?>([
      safeGet('/api/skills', q),
      safeGet('/api/packages', q),
      safeGet('/api/mcp'),
      safeGet('/api/extensions', q),
    ]);

    int? skillsEnabled;
    int? skillsTotal;
    final skRaw = results[0]?['skills'];
    if (skRaw is List) {
      skillsTotal = skRaw.length;
      skillsEnabled = skRaw
          .where((e) => e is Map && e['enabled'] != false && e['valid'] != false)
          .length;
    }

    int? packagesTotal;
    int? packagesFailures;
    final pkgRes = results[1];
    if (pkgRes != null && pkgRes['packages'] is List) {
      packagesTotal = (pkgRes['packages'] as List).length;
      final fails = pkgRes['failures'];
      packagesFailures = fails is List ? fails.length : 0;
    }

    int? mcpCount;
    final mcpRaw = results[2]?['servers'];
    if (mcpRaw is List) mcpCount = mcpRaw.length;

    int? extCount;
    int? extErrors;
    final extRes = results[3];
    if (extRes != null && extRes['extensions'] is List) {
      extCount = (extRes['extensions'] as List).length;
      final errs = extRes['errors'];
      extErrors = errs is List ? errs.length : 0;
    }

    // 若四个接口全失败/无预期结构,不写空缓存(保留上次可用结果或静默空白)
    if (skillsTotal == null &&
        packagesTotal == null &&
        mcpCount == null &&
        extCount == null) {
      return _entries[key];
    }

    var upd = _updatable[key];
    if (packagesTotal == 0 && upd != null && upd > 0) {
      _updatable.remove(key);
      upd = null;
    }

    final summary = _ExtSummary(
      skillsEnabled: skillsEnabled,
      skillsTotal: skillsTotal,
      packagesTotal: packagesTotal,
      packagesFailures: packagesFailures,
      packagesUpdatable: upd,
      mcpCount: mcpCount,
      extensionsCount: extCount,
      extensionsErrors: extErrors,
      fetchedAt: DateTime.now(),
    );
    _entries[key] = summary;
    return summary;
  }
}
