import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../models.dart' show packageShortName, packageSourceKind;
import '../settings.dart';
import '../tokens.dart';

part 'package_detail_sheet.dart';
part 'package_install_sheet.dart';

/// 单个已配置的 Pi 包(GET /api/packages → packages[])
class PiPackage {
  final String source;
  final String name;
  final String scope; // user | project
  final bool filtered; // settings 里是否为对象过滤形态
  final bool installed;
  final String? installedPath;
  final String? version;
  final int skills;
  final int extensions;
  final String? updateDisplayName; // 非空 = 检查更新发现有新版

  const PiPackage({
    required this.source,
    required this.name,
    required this.scope,
    required this.filtered,
    required this.installed,
    this.installedPath,
    this.version,
    required this.skills,
    required this.extensions,
    this.updateDisplayName,
  });

  factory PiPackage.fromJson(Map<String, dynamic> j) {
    final upd = j['update'];
    return PiPackage(
      source: j['source'] as String? ?? '',
      name: j['name'] as String? ?? '',
      scope: j['scope'] as String? ?? 'user',
      filtered: j['filtered'] == true,
      installed: j['installed'] == true,
      installedPath: j['installedPath'] as String?,
      version: j['version'] as String?,
      skills: (j['skills'] as num?)?.toInt() ?? 0,
      extensions: (j['extensions'] as num?)?.toInt() ?? 0,
      updateDisplayName: upd is Map ? upd['displayName'] as String? : null,
    );
  }

  // 与服务端 sourceKind 同口径;解析集中在 models.dart(安装底单也用同一份)
  String get kind => packageSourceKind(source) ?? 'local';

  /// 只有远程包(npm / git)能走 checkForAvailableUpdates 与 update
  bool get updatable => kind != 'local';

  PiPackage withUpdate(String? displayName) => PiPackage(
    source: source,
    name: name,
    scope: scope,
    filtered: filtered,
    installed: installed,
    installedPath: installedPath,
    version: version,
    skills: skills,
    extensions: extensions,
    updateDisplayName: displayName,
  );
}

class PiPackageFailure {
  final String source;
  final String scope;
  final String message;
  const PiPackageFailure({
    required this.source,
    required this.scope,
    required this.message,
  });

  factory PiPackageFailure.fromJson(Map<String, dynamic> j) => PiPackageFailure(
    source: j['source'] as String? ?? '',
    scope: j['scope'] as String? ?? 'user',
    message: j['message'] as String? ?? '',
  );
}

/// GET /api/packages 响应包
class PiPackageCatalog {
  final List<PiPackage> packages;
  final List<PiPackageFailure> failures;
  final bool offline;
  final String? updatesError;
  final String cwd;

  const PiPackageCatalog({
    required this.packages,
    required this.failures,
    required this.offline,
    this.updatesError,
    required this.cwd,
  });

  factory PiPackageCatalog.fromJson(Map<String, dynamic> r) => PiPackageCatalog(
    packages: [
      for (final p in (r['packages'] as List? ?? const []))
        if (p is Map) PiPackage.fromJson(Map<String, dynamic>.from(p)),
    ],
    failures: [
      for (final f in (r['failures'] as List? ?? const []))
        if (f is Map) PiPackageFailure.fromJson(Map<String, dynamic>.from(f)),
    ],
    offline: r['offline'] == true,
    updatesError: r['updatesError'] as String?,
    cwd: r['cwd'] as String? ?? '',
  );

  int get updatableCount => packages.where((p) => p.updatable).length;
  int get availableUpdates =>
      packages.where((p) => p.updateDisplayName != null).length;
}

/// 设置页「Pi 包管理」:列出全局/项目配置的 npm/git/本地包、检查更新、单包或全部更新。
/// 更新中的进度通过全局 SSE `package_progress` 实时回显;结束后服务端重载活会话并刷新 skill/扩展列表。
class PackageManagePage extends StatefulWidget {
  final Settings settings;
  final Api? api; // 测试注入;缺省按 settings 新建
  final Stream<Map<String, dynamic>>?
  progressStream; // 全局 SSE 转发的 package_progress 流
  final ValueChanged<int?>? onUpdatesChecked; // 回写设置页摘要里的可更新包数;null=清旧值
  const PackageManagePage({
    super.key,
    required this.settings,
    this.api,
    this.progressStream,
    this.onUpdatesChecked,
  });

  @override
  State<PackageManagePage> createState() => _PackageManagePageState();
}

class _PackageManagePageState extends State<PackageManagePage> {
  late final Api _api = widget.api ?? Api(widget.settings);
  StreamSubscription<Map<String, dynamic>>? _sub;

  PiPackageCatalog? _cat;
  Object? _error;
  bool _loading = false;
  bool _checkingUpdates = false;
  bool _checkedUpdates = false;

  /// null = 空闲; '*' = 更新全部; 否则为具体 package source
  String? _updating;
  String _verb = '更新'; // 进行中的操作名:更新 / 安装 / 卸载(进度卡标题与结果横幅前缀)
  final List<String> _logs = [];
  String? _bannerText; // 更新结束后的摘要文案
  bool _bannerError = false;
  bool _failuresExpanded = false;

  @override
  void initState() {
    super.initState();
    _sub = widget.progressStream?.listen(_onProgress);
    _reload();
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  void _onProgress(Map<String, dynamic> ev) {
    if (!mounted || _updating == null) return;
    final line = _formatProgress(ev);
    if (line == null) return;
    setState(() {
      _logs.add(line);
      if (_logs.length > 30) _logs.removeAt(0);
    });
  }

  String? _formatProgress(Map<String, dynamic> ev) {
    final msg = (ev['message'] as String? ?? '').trim();
    if (msg.isNotEmpty) return msg;
    final type = ev['type'] as String? ?? '';
    final src = ev['source'] as String? ?? '';
    if (type == 'complete' && src.isNotEmpty) return '完成: $src';
    if (type == 'start' && src.isNotEmpty) return '开始: $src';
    return null;
  }

  Future<void> _reload({bool updates = false}) async {
    if (_updating != null) return;
    setState(() {
      if (updates) {
        _checkingUpdates = true;
      } else {
        _loading = true;
        _error = null;
      }
    });
    try {
      final q = <String, String>{
        'cwd': widget.settings.cwd,
        if (updates) 'updates': '1',
      };
      final r = updates
          ? await _api.get('/api/packages', q, const Duration(seconds: 45))
          : await _api.get('/api/packages', q);
      if (!mounted) return;
      final next = PiPackageCatalog.fromJson(r);
      setState(() {
        _cat = next;
        _loading = false;
        _checkingUpdates = false;
        if (updates) _checkedUpdates = next.updatesError == null && !next.offline;
      });
      if (updates && next.updatesError == null && !next.offline) {
        widget.onUpdatesChecked?.call(next.availableUpdates);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _checkingUpdates = false;
        if (updates) {
          _bannerText = '检查更新失败: ${_errMsg(e)}';
          _bannerError = true;
        } else {
          _error = e;
        }
      });
    }
  }

  /// 更新单个包([source] 非空)或全部包([source] 为 null)
  Future<void> _runUpdate({String? source}) async {
    if (_updating != null || _checkingUpdates) return;
    final prev = _cat;
    final prevVersions = {
      for (final p in prev?.packages ?? const <PiPackage>[])
        '${p.scope}\x00${p.source}': p.version,
    };
    final prevUpdates = {
      for (final p in prev?.packages ?? const <PiPackage>[])
        if (p.updateDisplayName != null)
          '${p.scope}\x00${p.source}': p.updateDisplayName!,
    };
    setState(() {
      _updating = source ?? '*';
      _verb = '更新';
      _logs.clear();
      _bannerText = null;
      _bannerError = false;
    });
    try {
      final q = Uri.encodeQueryComponent(widget.settings.cwd);
      final r = await _api.post(
        '/api/packages/update?cwd=$q',
        source == null ? const {} : {'source': source},
        const Duration(seconds: 180), // npm/git 更新是外部命令
      );
      if (!mounted) return;
      final fresh = PiPackageCatalog.fromJson(r);
      // 单包更新成功后服务端回的新列表不联网查更新:保留其它包此前查出的待更新徽标
      final merged = source == null
          ? fresh
          : PiPackageCatalog(
              packages: [
                for (final p in fresh.packages)
                  if (p.source != source &&
                      prevUpdates.containsKey('${p.scope}\x00${p.source}'))
                    p.withUpdate(prevUpdates['${p.scope}\x00${p.source}'])
                  else
                    p,
              ],
              failures: fresh.failures,
              offline: fresh.offline,
              updatesError: fresh.updatesError,
              cwd: fresh.cwd,
            );
      final summary = _summarizeUpdate(
        prevVersions,
        merged.packages,
        r,
        source,
      );
      setState(() {
        _cat = merged;
        _updating = null;
        if (source == null) _checkedUpdates = false;
        _bannerText = summary;
        _bannerError = false;
      });
      widget.onUpdatesChecked?.call(
        source == null
            ? 0
            : (_checkedUpdates ? merged.availableUpdates : null),
      );
    } catch (e) {
      if (!mounted) return;
      final msg = _errMsg(e);
      setState(() {
        _updating = null;
        _bannerText = '$_verb失败: $msg';
        _bannerError = true;
      });
    }
  }

  /// 安装:source 为 npm:/git:/本地路径;scope=project 写项目 .pi/settings.json
  Future<void> _runInstall(String source, String scope) async {
    if (_updating != null || _checkingUpdates) return;
    setState(() {
      _updating = source;
      _verb = '安装';
      _logs.clear();
      _bannerText = null;
      _bannerError = false;
    });
    try {
      final q = Uri.encodeQueryComponent(widget.settings.cwd);
      final r = await _api.post(
        '/api/packages/install?cwd=$q',
        {'source': source, 'scope': scope},
        const Duration(seconds: 180), // npm/git 安装是外部命令
      );
      if (!mounted) return;
      final fresh = PiPackageCatalog.fromJson(r);
      final name =
          fresh.packages.where((p) => p.source == source).firstOrNull?.name ??
          source;
      setState(() {
        _cat = fresh;
        _updating = null;
        _checkedUpdates = false;
        _bannerText = '已安装: $name';
        _bannerError = false;
      });
      widget.onUpdatesChecked?.call(null);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _updating = null;
        _bannerText = '安装失败: ${_errMsg(e)}';
        _bannerError = true;
      });
    }
  }

  /// 卸载:从 settings 摘掉该包(npm 还会 uninstall,git 删缓存目录,本地包不动目录)
  Future<void> _runRemove(PiPackage pkg) async {
    if (_updating != null || _checkingUpdates) return;
    setState(() {
      _updating = pkg.source;
      _verb = '卸载';
      _logs.clear();
      _bannerText = null;
      _bannerError = false;
    });
    try {
      final q = Uri.encodeQueryComponent(widget.settings.cwd);
      final s = Uri.encodeQueryComponent(pkg.source);
      final r = await _api.delete(
        '/api/packages?cwd=$q&source=$s&scope=${pkg.scope}',
        const Duration(seconds: 180), // 卸载会跑 npm uninstall / 删缓存目录
      );
      if (!mounted) return;
      setState(() {
        _cat = PiPackageCatalog.fromJson(r);
        _updating = null;
        _bannerText = '已卸载: ${pkg.name}';
        _bannerError = false;
      });
      widget.onUpdatesChecked?.call(null);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _updating = null;
        _bannerText = '卸载失败: ${_errMsg(e)}';
        _bannerError = true;
      });
    }
  }

  String _summarizeUpdate(
    Map<String, String?> prevVersions,
    List<PiPackage> next,
    Map<String, dynamic> resp,
    String? source,
  ) {
    final bumped = <String>[];
    for (final p in next) {
      final old = prevVersions['${p.scope}\x00${p.source}'];
      if (old != null && p.version != null && old != p.version) {
        bumped.add('${p.name} $old → ${p.version}');
      }
    }
    if (bumped.isNotEmpty) return '已更新: ${bumped.join('、')}';
    // 无版本号变动时,若后端事件里有提示(如 registry 缓存提示),优先透出
    for (final raw in (resp['events'] as List? ?? const []).reversed) {
      if (raw is Map && raw['type'] == 'progress') {
        final m = (raw['message'] as String? ?? '').trim();
        if (m.isNotEmpty) return m;
      }
    }
    return source == null ? '更新完成,均已是最新版本' : '更新完成,已是最新版本';
  }

  String _errMsg(Object e) {
    if (e is ApiException) {
      try {
        final j = jsonDecode(e.body);
        if (j is Map &&
            j['error'] is String &&
            (j['error'] as String).isNotEmpty) {
          return j['error'] as String;
        }
      } catch (_) {}
      return e.body.isEmpty ? 'HTTP ${e.status}' : e.body;
    }
    return '$e';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final cat = _cat;
    final canCheck =
        cat != null &&
        !cat.offline &&
        _updating == null &&
        !_checkingUpdates &&
        cat.updatableCount > 0;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Pi 包管理'),
        actions: [
          IconButton(
            key: const ValueKey('pkg-install'),
            tooltip: '安装包',
            onPressed: _loading || _updating != null || (cat?.offline ?? false)
                ? null
                : _openInstallSheet,
            icon: const Icon(Icons.add_rounded),
          ),
          IconButton(
            key: const ValueKey('pkg-check-updates'),
            tooltip: '检查更新',
            onPressed: canCheck ? () => _reload(updates: true) : null,
            icon: _checkingUpdates
                ? SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: cs.primary,
                    ),
                  )
                : const Icon(Icons.system_update_alt_rounded),
          ),
          IconButton(
            key: const ValueKey('pkg-refresh'),
            tooltip: '刷新',
            onPressed: _loading || _updating != null ? null : () => _reload(),
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: Container(
        decoration: BoxDecoration(gradient: context.palette.bgGradient),
        child: _body(context),
      ),
    );
  }

  Widget _body(BuildContext context) {
    if (_loading && _cat == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _cat == null) {
      return _errorView(context);
    }
    final cat = _cat!;
    final userPkgs = cat.packages.where((p) => p.scope != 'project').toList();
    final projPkgs = cat.packages.where((p) => p.scope == 'project').toList();
    final bothScopes = userPkgs.isNotEmpty && projPkgs.isNotEmpty;
    return RefreshIndicator(
      onRefresh: () => _reload(),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 24),
        children: [
          if (cat.offline) _offlineBanner(context),
          if (cat.updatesError != null)
            _updatesErrorBanner(context, cat.updatesError!),
          if (cat.failures.isNotEmpty) _failuresBanner(context, cat.failures),
          if (_updating != null) _progressCard(context),
          if (_updating == null && _bannerText != null) _resultBanner(context),
          if (cat.packages.isEmpty)
            _emptyView(context)
          else ...[
            _summaryBar(context, cat),
            if (bothScopes) _groupHeader(context, '全局包 (${userPkgs.length})'),
            for (final p in userPkgs) _pkgTile(context, p, cat.offline),
            if (bothScopes) _groupHeader(context, '本项目包 (${projPkgs.length})'),
            for (final p in projPkgs) _pkgTile(context, p, cat.offline),
          ],
        ],
      ),
    );
  }

  Widget _errorView(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.cloud_off_outlined,
              size: 36,
              color: cs.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            Text(
              '加载失败',
              style: TextStyle(fontSize: T.fsBody, color: cs.onSurface),
            ),
            const SizedBox(height: 4),
            Text(
              _errMsg(_error!),
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: cs.onSurfaceVariant,
                fontSize: T.fsLabel,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: () => _reload(),
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _emptyView(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 64),
      child: Column(
        children: [
          Icon(
            Icons.inventory_2_outlined,
            size: 40,
            color: cs.onSurfaceVariant,
          ),
          const SizedBox(height: 12),
          Text(
            '暂无已配置的 Pi 包',
            style: TextStyle(fontSize: T.fsBody, color: cs.onSurface),
          ),
          const SizedBox(height: 6),
          Text(
            '点右上角 + 安装:npm 包、git 仓库或本地目录。安装后在这里查看、更新、卸载。',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: T.fsLabel,
              height: 1.4,
              color: cs.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 14),
          FilledButton.tonalIcon(
            key: const ValueKey('pkg-install-empty'),
            onPressed: _loading || _updating != null || (_cat?.offline ?? false)
                ? null
                : _openInstallSheet,
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('安装包'),
          ),
        ],
      ),
    );
  }

  Widget _offlineBanner(BuildContext context) {
    final p = context.palette;
    return _bannerBox(
      context,
      key: const ValueKey('pkg-offline-banner'),
      color: p.warn,
      icon: Icons.wifi_off_rounded,
      text: '已开启离线模式(PI_OFFLINE),仅查看已安装包,不联网检查或更新。',
    );
  }

  Widget _updatesErrorBanner(BuildContext context, String msg) {
    return _bannerBox(
      context,
      color: context.palette.danger,
      icon: Icons.error_outline_rounded,
      text: '检查更新失败: $msg',
    );
  }

  Widget _failuresBanner(
    BuildContext context,
    List<PiPackageFailure> failures,
  ) {
    final p = context.palette;
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: p.danger.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(T.rCard),
        child: InkWell(
          borderRadius: BorderRadius.circular(T.rCard),
          onTap: () => setState(() => _failuresExpanded = !_failuresExpanded),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 18,
                      color: p.dangerText,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${failures.length} 个包解析/安装失败',
                        style: TextStyle(
                          fontSize: T.fsLabel,
                          fontWeight: FontWeight.w600,
                          color: p.dangerText,
                        ),
                      ),
                    ),
                    Icon(
                      _failuresExpanded
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      size: 18,
                      color: p.dangerText,
                    ),
                  ],
                ),
                if (_failuresExpanded) ...[
                  const SizedBox(height: 6),
                  for (final f in failures)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: SelectableText(
                        '${f.source}: ${f.message}',
                        style: TextStyle(
                          fontSize: T.fsMicro,
                          height: 1.4,
                          color: cs.onSurface,
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _progressCard(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final target = _updating == '*'
        ? '全部包'
        : (_cat?.packages
                  .where((x) => x.source == _updating)
                  .firstOrNull
                  ?.name ??
              _updating!);
    final visible = _logs.length > 6 ? _logs.sublist(_logs.length - 6) : _logs;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
        key: const ValueKey('pkg-progress-card'),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: cs.primary.withValues(alpha: 0.09),
          borderRadius: BorderRadius.circular(T.rCard),
          border: Border.all(color: cs.primary.withValues(alpha: 0.25)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: cs.primary,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '正在$_verb $target…',
                    style: TextStyle(
                      fontSize: T.fsLabel,
                      fontWeight: FontWeight.w600,
                      color: cs.primary,
                    ),
                  ),
                ),
              ],
            ),
            if (visible.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: p.codeBg,
                  borderRadius: BorderRadius.circular(T.rInner),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final line in visible)
                      Text(
                        line,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: T.fsMicro,
                          height: 1.4,
                          fontFamily: 'monospace',
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _resultBanner(BuildContext context) {
    final p = context.palette;
    final cs = Theme.of(context).colorScheme;
    final color = _bannerError ? p.danger : p.success;
    final fg = _bannerError ? p.dangerText : p.success;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
        key: const ValueKey('pkg-result-banner'),
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.11),
          borderRadius: BorderRadius.circular(T.rCard),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(
                _bannerError
                    ? Icons.error_outline_rounded
                    : Icons.check_circle_outline_rounded,
                size: 18,
                color: fg,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: SelectableText(
                _bannerText!,
                style: TextStyle(
                  fontSize: T.fsLabel,
                  height: 1.4,
                  color: cs.onSurface,
                ),
              ),
            ),
            IconButton(
              tooltip: '关闭',
              visualDensity: VisualDensity.compact,
              icon: Icon(
                Icons.close_rounded,
                size: 16,
                color: cs.onSurfaceVariant,
              ),
              onPressed: () => setState(() => _bannerText = null),
            ),
          ],
        ),
      ),
    );
  }

  Widget _bannerBox(
    BuildContext context, {
    Key? key,
    required Color color,
    required IconData icon,
    required String text,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
        key: key,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.11),
          borderRadius: BorderRadius.circular(T.rCard),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                text,
                style: TextStyle(
                  fontSize: T.fsLabel,
                  height: 1.4,
                  color: cs.onSurface,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _summaryBar(BuildContext context, PiPackageCatalog cat) {
    final cs = Theme.of(context).colorScheme;
    final avail = cat.availableUpdates;
    final status = cat.offline
        ? '共 ${cat.packages.length} 个包 · 离线'
        : avail > 0
        ? '共 ${cat.packages.length} 个包 · $avail 个可更新'
        : _checkedUpdates
        ? '共 ${cat.packages.length} 个包 · 均已是最新'
        : '共 ${cat.packages.length} 个包';
    final canUpdateAll =
        !cat.offline &&
        _updating == null &&
        !_checkingUpdates &&
        cat.updatableCount > 0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 2, 4, 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              status,
              style: TextStyle(fontSize: T.fsLabel, color: cs.onSurfaceVariant),
            ),
          ),
          if (avail > 0)
            FilledButton.icon(
              key: const ValueKey('pkg-update-all'),
              onPressed: canUpdateAll ? () => _runUpdate() : null,
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
              ),
              icon: const Icon(Icons.upgrade_rounded, size: 16),
              label: const Text('全部更新'),
            )
          else
            FilledButton.tonalIcon(
              key: const ValueKey('pkg-update-all'),
              onPressed: canUpdateAll ? () => _runUpdate() : null,
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
              ),
              icon: const Icon(Icons.upgrade_rounded, size: 16),
              label: const Text('全部更新'),
            ),
        ],
      ),
    );
  }

  Widget _groupHeader(BuildContext context, String label) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
      child: Text(
        label,
        style: TextStyle(
          fontSize: T.fsMicro,
          fontWeight: FontWeight.w600,
          color: context.palette.microInk,
        ),
      ),
    );
  }

  Widget _pkgTile(BuildContext context, PiPackage pkg, bool offline) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final (icon, accent) = switch (pkg.kind) {
      'npm' => (Icons.inventory_2_outlined, cs.primary),
      'git' => (Icons.code_rounded, p.violet),
      _ => (Icons.folder_outlined, cs.onSurfaceVariant),
    };
    final busy = _updating == pkg.source || (_updating == '*' && pkg.updatable);
    final hasUpdate = pkg.updateDisplayName != null;
    final chips = <String>[
      pkg.kind,
      if (pkg.scope == 'project') '项目' else '全局',
      if (pkg.skills > 0) '${pkg.skills} Skill',
      if (pkg.extensions > 0) '${pkg.extensions} 插件',
      if (pkg.skills == 0 && pkg.extensions == 0) '无 Skill/插件',
      if (pkg.filtered) '已过滤',
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: p.fillSubtle,
        borderRadius: BorderRadius.circular(T.rBubble),
        child: InkWell(
          borderRadius: BorderRadius.circular(T.rBubble),
          onTap: () => _showDetail(context, pkg, offline),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: CircleAvatar(
                    radius: 17,
                    backgroundColor: accent.withValues(alpha: 0.13),
                    child: Icon(icon, size: 17, color: accent),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            pkg.name,
                            style: TextStyle(
                              fontSize: T.fsBody,
                              fontWeight: FontWeight.w600,
                              color: cs.onSurface,
                            ),
                          ),
                          if (!pkg.installed)
                            _pill(context, '未安装', p.warn)
                          else if (pkg.version != null)
                            _pill(
                              context,
                              'v${pkg.version}',
                              cs.onSurfaceVariant,
                            ),
                          if (hasUpdate)
                            _pill(context, '有更新', cs.primary, solid: true),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        pkg.source,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: T.fsMicro,
                          fontFamily: 'monospace',
                          color: p.microInk,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        chips.join(' · '),
                        style: TextStyle(
                          fontSize: T.fsMicro,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (busy)
                  const Padding(
                    padding: EdgeInsets.all(10),
                    child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                else if (pkg.updatable && !offline)
                  TextButton(
                    key: ValueKey('pkg-update-${pkg.source}'),
                    onPressed: _updating == null && !_checkingUpdates
                        ? () => _runUpdate(source: pkg.source)
                        : null,
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      foregroundColor: hasUpdate
                          ? cs.primary
                          : cs.onSurfaceVariant,
                    ),
                    child: const Text('更新'),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _pill(
    BuildContext context,
    String text,
    Color color, {
    bool solid = false,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: solid
            ? color.withValues(alpha: 0.16)
            : color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(T.rInner),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: T.fsMicro,
          fontWeight: solid ? FontWeight.w600 : FontWeight.w500,
          color: color,
        ),
      ),
    );
  }
}
