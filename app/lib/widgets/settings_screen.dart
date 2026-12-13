import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../error_log.dart';
import '../settings.dart';
import '../store.dart';
import '../tokens.dart';
import '../util.dart';
import '../widget_sync.dart';
import 'dialogs.dart';
import 'log_screen.dart';
import 'package_manage_page.dart';
import 'skill_manage_page.dart';

part 'asset_list_page.dart';
part 'cwd_picker.dart';
part 'cwd_picker_parts.dart';
part 'desktop_widget_page.dart';
part 'server_edit_page.dart';
part 'server_edit_parts.dart';
part 'server_manage_page.dart';
part 'settings_sections.dart';
part 'settings_summary.dart';

// ---------------- 设置页(各子页共用的原子部件) ----------------

/// 分组标题:小号、略加字距、弱化色;统一承载组间垂直节奏
Widget _section(BuildContext context, String t, {bool first = false}) =>
    Padding(
      padding: EdgeInsets.fromLTRB(4, first ? 2 : 20, 4, 8),
      child: Text(
        t,
        style: TextStyle(
          fontSize: T.fsMicro,
          height: 1.3,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.8,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );

/// 分组卡片:用 Material 承载淡底,确保子行 InkWell 水波纹与圆角裁切正常显示
Widget _card(
  BuildContext context,
  Widget child, {
  EdgeInsetsGeometry padding = const EdgeInsets.symmetric(
    horizontal: 12,
    vertical: 4,
  ),
}) => Material(
  color: context.palette.fillSubtle,
  borderRadius: BorderRadius.circular(T.rPanel),
  clipBehavior: Clip.antiAlias,
  child: Padding(padding: padding, child: child),
);

Widget _hairline(BuildContext context, {double indent = 0}) => Divider(
  height: 1,
  thickness: 1,
  indent: indent,
  color: context.palette.hairline,
);

/// 统一图标盒:传 [color] 时走淡彩底,省略时走中性低饱和灰底(只读/次级入口降级用)
Widget _iconBox(
  BuildContext context,
  IconData icon, {
  Color? color,
  double size = 34,
  double iconSize = 18,
}) {
  final cs = Theme.of(context).colorScheme;
  final fg = color ?? cs.onSurfaceVariant;
  final bg = color != null
      ? color.withValues(alpha: 0.13)
      : cs.onSurfaceVariant.withValues(alpha: 0.11);
  return Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: bg,
      borderRadius: BorderRadius.circular(size > 34 ? T.rCard : T.rInner),
    ),
    child: Icon(icon, size: iconSize, color: fg),
  );
}

/// 轻状态胶囊(如「使用中」「2 条」「已添加 1 个」)
Widget _statusPill(
  BuildContext context,
  String label, {
  required Color color,
  required Color bg,
}) => Container(
  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
  decoration: BoxDecoration(
    color: bg,
    borderRadius: BorderRadius.circular(T.rChip),
  ),
  child: Text(
    label,
    style: TextStyle(
      fontSize: T.fsMicro,
      height: 1.25,
      fontWeight: FontWeight.w600,
      color: color,
      fontFeatures: const [FontFeature.tabularFigures()],
    ),
  ),
);

/// 设置行左段:标题/副标题两行(_entryRow / _switchRow / 外观行共用)
Expanded _settingsLead(String title, String subtitle, ColorScheme cs) =>
    Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: T.fsBody,
              height: 1.3,
              fontWeight: FontWeight.w600,
              color: cs.onSurface,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: T.fsMicro,
              height: 1.3,
              color: cs.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );

/// 入口行:统一 34px 图标盒 + 标题/副标题 + 可选右侧摘要 + 箭头
Widget _entryRow(
  BuildContext context, {
  required IconData icon,
  Color? color,
  required String title,
  required String subtitle,
  Widget? trailing,
  required VoidCallback onTap,
}) {
  final cs = Theme.of(context).colorScheme;
  return InkWell(
    borderRadius: BorderRadius.circular(T.rInner),
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
      child: Row(
        children: [
          _iconBox(context, icon, color: color),
          const SizedBox(width: 12),
          _settingsLead(title, subtitle, cs),
          if (trailing != null) ...[
            const SizedBox(width: 8),
            trailing,
          ],
          const SizedBox(width: 4),
          Icon(
            Icons.chevron_right_rounded,
            size: 18,
            color: cs.onSurfaceVariant,
          ),
        ],
      ),
    ),
  );
}

/// 开关行:复用与 [_entryRow] 一致的图标盒与文字基线,整行可点切换
Widget _switchRow(
  BuildContext context, {
  required IconData icon,
  Color? color,
  required String title,
  required String subtitle,
  required bool value,
  required ValueChanged<bool> onChanged,
}) {
  final cs = Theme.of(context).colorScheme;
  return InkWell(
    borderRadius: BorderRadius.circular(T.rInner),
    onTap: () => onChanged(!value),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
      child: Row(
        children: [
          _iconBox(context, icon, color: color),
          const SizedBox(width: 12),
          _settingsLead(title, subtitle, cs),
          const SizedBox(width: 8),
          SizedBox(
            height: 28,
            child: FittedBox(
              fit: BoxFit.contain,
              child: Switch(value: value, onChanged: onChanged),
            ),
          ),
        ],
      ),
    ),
  );
}

Widget _footer(BuildContext context, String text) => Center(
  child: Text(
    text,
    textAlign: TextAlign.center,
    style: TextStyle(
      color: Theme.of(context).colorScheme.onSurfaceVariant
          .withValues(alpha: 0.72),
      fontSize: T.fsMicro,
      height: 1.4,
    ),
  ),
);

// ---------------- 设置主页面 ----------------

class SettingsScreen extends StatefulWidget {
  final Settings settings;
  final void Function(String prompt)? onPrefill; // Skill 管理「交给 AI」的落点(聊天输入框)
  final Stream<Map<String, dynamic>>? packageProgress; // 全局 SSE 转发的包更新进度流
  const SettingsScreen({
    super.key,
    required this.settings,
    this.onPrefill,
    this.packageProgress,
  });

  /// 清空设置页「Pi 扩展」摘要内存缓存(测试隔离用)
  @visibleForTesting
  static void clearSummaryCache() => _ExtSummaryCache.clear();

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  List<ServerProfile> _servers = [];
  String _activeId = '';
  bool _loaded = false;
  late ThemeMode _mode = appThemeMode.value;
  late AppColorTheme _colorTheme = appColorTheme.value;
  int _widgetCount = 0;
  _VersionInfo? _ver;
  bool _verLoading = !kIsWeb;
  _ExtSummary? _summary;
  int _summarySeq = 0;

  bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  ServerProfile? get _active =>
      _servers.where((s) => s.id == _activeId).firstOrNull;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final (list, active) = await ServerProfile.load();
    if (!mounted) return;
    final key = _ExtSummaryCache.keyOf(widget.settings);
    setState(() {
      _servers = list;
      _activeId = active;
      _loaded = true;
      _summary = _ExtSummaryCache.peek(key);
    });
    if (_isAndroid) unawaited(_reloadWidgetCount());
    if (!kIsWeb) unawaited(_loadVersion());
    unawaited(_loadExtSummary());
  }

  /// 异步拉取「Pi 扩展」四项摘要;切服/改目录时通过序列号丢弃过期回包
  Future<void> _loadExtSummary({bool force = false}) async {
    final key = _ExtSummaryCache.keyOf(widget.settings);
    final cached = _ExtSummaryCache.peek(key);
    if (mounted && cached != _summary) setState(() => _summary = cached);
    if (!force && _ExtSummaryCache.isFresh(key)) return;
    final seq = ++_summarySeq;
    final next = await _ExtSummaryCache.fetch(widget.settings);
    if (!mounted || seq != _summarySeq) return;
    if (next != _summary) setState(() => _summary = next);
  }

  Future<void> _reloadWidgetCount() async {
    final c = await WidgetSync.widgetCount();
    if (mounted && c != _widgetCount) setState(() => _widgetCount = c);
  }

  Future<void> _loadVersion() async {
    if (mounted) setState(() => _verLoading = true);
    try {
      final results = await Future.wait<dynamic>([
        PackageInfo.fromPlatform(),
        Api(widget.settings)
            .get('/api/version')
            .catchError((_) => <String, dynamic>{}),
      ]);
      if (!mounted) return;
      final cur = (results[0] as PackageInfo).version;
      final r = results[1] as Map<String, dynamic>;
      setState(() {
        _ver = _VersionInfo(
          current: cur,
          latest: r['latest'] as String?,
          apk: r['apk'] as String?,
        );
        _verLoading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _verLoading = false);
    }
  }

  /// 服务器任何改动都即时落盘并同步运行时 Settings,退出返回聊天页由 applySettings 对齐
  Future<void> _persistServers({bool haptic = false}) async {
    final act = _active;
    if (act == null) return;
    if (haptic) Haptics.send();
    final prevUrl = widget.settings.serverUrl;
    final prevToken = widget.settings.token;
    final prevCwd = widget.settings.cwd;
    await ServerProfile.save(_servers, _activeId);
    widget.settings
      ..serverUrl = act.serverUrl
      ..token = act.token
      ..cwd = act.cwd;
    if (!kIsWeb && prevUrl != act.serverUrl) {
      unawaited(_loadVersion());
    }
    if (prevUrl != act.serverUrl ||
        prevToken != act.token ||
        prevCwd != act.cwd) {
      unawaited(_loadExtSummary(force: true));
    }
  }

  Future<void> _selectServer(String id) async {
    if (id == _activeId) return;
    setState(() => _activeId = id);
    await _persistServers(haptic: true);
  }

  Future<bool> _editServer(ServerProfile s, {bool isNew = false}) async {
    final ok = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => ServerEditPage(profile: s, isNew: isNew),
      ),
    );
    if (ok != true || !mounted) return false;
    setState(() {
      if (isNew) _servers.add(s);
    });
    await _persistServers(haptic: true);
    return true;
  }

  Future<ServerProfile?> _addServerProfile() async {
    final fresh = ServerProfile(
      id: 'srv_${DateTime.now().millisecondsSinceEpoch}',
      token: Settings.defToken,
      cwd: Settings.defCwd,
    );
    final ok = await _editServer(fresh, isNew: true);
    return ok ? fresh : null;
  }

  Future<void> _addFromHome() async {
    final added = await _addServerProfile();
    if (added == null || !mounted) return;
    final label = added.name.isEmpty ? added.serverUrl : added.name;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('已添加「$label」'),
          behavior: SnackBarBehavior.floating,
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          action: SnackBarAction(
            label: '立即切换',
            onPressed: () => _selectServer(added.id),
          ),
        ),
      );
  }

  Future<String?> _deleteServer(ServerProfile s) async {
    final sure = await confirmDialog(
      context,
      title: '删除服务器「${s.name.isEmpty ? s.serverUrl : s.name}」?',
      content: '仅删除本机保存的配置,不影响服务器本身。',
    );
    if (sure != true || !mounted) return null;
    setState(() {
      _servers.remove(s);
      if (_activeId == s.id) _activeId = _servers.first.id;
    });
    await _persistServers(haptic: true);
    return _activeId;
  }

  Future<void> _openServerManage() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => _ServerManagePage(
          servers: _servers,
          initialActiveId: _activeId,
          onSelect: _selectServer,
          onEdit: _editServer,
          onDelete: _deleteServer,
          onAdd: _addServerProfile,
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _setMode(ThemeMode m) async {
    if (m == _mode) return;
    Haptics.light();
    setState(() => _mode = m);
    appThemeMode.value = m;
    await Store.instance.setString(K.themeMode, themeModeKey(m));
    WidgetSync.syncTheme(colorTheme: _colorTheme, themeMode: m);
  }

  Future<void> _setColorTheme(AppColorTheme t) async {
    if (t == _colorTheme) return;
    Haptics.light();
    setState(() => _colorTheme = t);
    appColorTheme.value = t;
    await Store.instance.setString(K.colorTheme, colorThemeKey(t));
    WidgetSync.syncTheme(colorTheme: t, themeMode: _mode);
  }

  Future<void> _toggleHaptics(bool v) async {
    Haptics.enabled = v;
    if (v) Haptics.light();
    await Store.instance.setString(K.haptics, v ? 'on' : 'off');
    if (mounted) setState(() {});
  }

  Future<void> _openDesktopWidget() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => _DesktopWidgetPage(initialCount: _widgetCount),
      ),
    );
    if (mounted) unawaited(_reloadWidgetCount());
  }

  Future<void> _openLog() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => const LogScreen()),
    );
    if (mounted) setState(() {});
  }

  void _downloadApk() {
    final apk = _ver?.apk;
    if (apk == null) return;
    launchUrl(
      Uri.parse('${widget.settings.serverUrl}/dl/$apk'),
      mode: LaunchMode.externalApplication,
    );
  }

  Future<void> _openMcp(BuildContext context) async {
    await _openList(context, 'MCP 服务器', (api) async {
      final r = await api.get('/api/mcp');
      return [
        for (final s in (r['servers'] ?? []) as List)
          (s['name'] as String, '${s['type']} · ${s['detail'] ?? ''}'),
      ];
    });
    if (mounted) unawaited(_loadExtSummary(force: true));
  }

  // Skill 管理页自带启停/详情/新建,不走通用只读列表;cwd 取设置页当前工作区(项目视图针对它)
  Future<void> _openSkills(BuildContext context) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => SkillManagePage(
          settings: widget.settings,
          onPrefill: widget.onPrefill,
          onOpenPackages: () => _openPackages(context),
        ),
      ),
    );
    if (mounted) unawaited(_loadExtSummary(force: true));
  }

  // Pi 包管理页:列表、检查更新、单包/全部更新与进度回显
  Future<void> _openPackages(BuildContext context) async {
    final key = _ExtSummaryCache.keyOf(widget.settings);
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => PackageManagePage(
          settings: widget.settings,
          progressStream: widget.packageProgress,
          onUpdatesChecked: (n) {
            final updated = _ExtSummaryCache.setPackagesUpdatable(key, n);
            if (mounted && _ExtSummaryCache.keyOf(widget.settings) == key) {
              setState(
                () => _summary = updated ?? _summary?.withPackagesUpdatable(n),
              );
            }
          },
        ),
      ),
    );
    if (mounted) unawaited(_loadExtSummary(force: true));
  }

  Future<void> _openExtensions(BuildContext context) async {
    final q = widget.settings.cwd.isEmpty
        ? null
        : <String, String>{'cwd': widget.settings.cwd};
    await _openList(context, '插件', (api) async {
      final r = await api.get('/api/extensions', q);
      return [
        // 行副标题:来源徽标 + 工具/命令计数;加载报错的插件单列一行(path + 错误)
        for (final e in (r['extensions'] ?? []) as List)
          (
            e['name'] as String? ?? '(未名)',
            [
              e['scope'] == 'project' ? '项目' : '全局',
              if ((e['tools'] as List? ?? const []).isNotEmpty)
                '${(e['tools'] as List).length} 工具',
              if ((e['commands'] as List? ?? const []).isNotEmpty)
                '${(e['commands'] as List).length} 命令',
            ].join(' · '),
          ),
        for (final e in (r['errors'] ?? []) as List)
          (
            e['path'] as String? ?? '(未知)',
            '加载失败: ${e['error'] as String? ?? ''}',
          ),
      ];
    });
    if (mounted) unawaited(_loadExtSummary(force: true));
  }

  Future<void> _openList(
    BuildContext context,
    String title,
    Future<List<(String, String)>> Function(Api api) fetch,
  ) => Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => _AssetListPage(
        settings: widget.settings,
        title: title,
        fetch: fetch,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final ver = _ver;
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: Container(
        decoration: BoxDecoration(gradient: context.palette.bgGradient),
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
            children: [
              if (ver != null && ver.hasUpdate)
                _UpdateBanner(info: ver, onDownload: _downloadApk),
              _section(context, '连接', first: true),
              _ConnectionCard(
                loaded: _loaded,
                active: _active,
                serverCount: _servers.length,
                onEditActive: () {
                  final act = _active;
                  if (act != null) _editServer(act);
                },
                onManage: _openServerManage,
                onAdd: _addFromHome,
              ),
              _section(context, 'Pi 扩展'),
              _ExtensionsCard(
                summary: _summary,
                onOpenSkills: () => _openSkills(context),
                onOpenPackages: () => _openPackages(context),
                onOpenMcp: () => _openMcp(context),
                onOpenExtensions: () => _openExtensions(context),
              ),
              _section(context, '外观与交互'),
              _ExperienceCard(
                mode: _mode,
                onModeChanged: _setMode,
                colorTheme: _colorTheme,
                onColorThemeChanged: _setColorTheme,
                haptics: Haptics.enabled,
                onHapticsChanged: _toggleHaptics,
                showDesktopWidget: _isAndroid,
                widgetCount: _widgetCount,
                onOpenDesktopWidget: _openDesktopWidget,
              ),
              _section(context, '诊断与关于'),
              _AboutCard(
                errorCount: ErrorLog.entries.length,
                onOpenLog: _openLog,
                showVersion: !kIsWeb,
                verLoading: _verLoading,
                ver: ver,
                onDownloadApk: _downloadApk,
              ),
              const SizedBox(height: 18),
              _footer(context, '修改实时生效 · 配置仅存本机'),
            ],
          ),
        ),
      ),
    );
  }
}
