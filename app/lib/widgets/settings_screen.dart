import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../error_log.dart';
import '../prefs.dart';
import '../server_registry.dart';
import '../settings.dart';
import '../store.dart';
import '../tokens.dart';
import '../util.dart';
import '../widget_sync.dart';
import 'dialogs.dart';
import 'agent_manage_page.dart';
import 'log_screen.dart';
import 'skill_manage_page.dart';
import 'asset_list_page.dart';
import 'desktop_widget_page.dart';
import 'server_edit_page.dart';
import 'server_manage_page.dart';
import 'settings_atoms.dart';
import 'settings_summary.dart';

part 'settings_sections.dart';

// ---------------- 设置主页面 ----------------

class SettingsScreen extends StatefulWidget {
  final Settings settings;
  final void Function(String prompt)? onPrefill; // Skill 管理「交给 AI」的落点(聊天输入框)
  final void Function(String prompt)? onAskTemp; // 子代理「AI 创建」的落点:新开临时会话直接发送
  const SettingsScreen({
    super.key,
    required this.settings,
    this.onPrefill,
    this.onAskTemp,
  });

  /// 清空设置页「Pi 扩展」摘要内存缓存(测试隔离用)
  @visibleForTesting
  static void clearSummaryCache() => ExtSummaryCache.clear();

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _loaded = false;
  int _widgetCount = 0;
  _VersionInfo? _ver;
  bool _verLoading = !kIsWeb;
  ExtSummary? _summary;
  int _summarySeq = 0;

  bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    await ServerRegistry.instance.load(); // 幂等:聊天页已加载则直接复用
    if (!mounted) return;
    final key = ExtSummaryCache.keyOf(widget.settings);
    setState(() {
      _loaded = true;
      _summary = ExtSummaryCache.peek(key);
    });
    if (_isAndroid) unawaited(_reloadWidgetCount());
    if (!kIsWeb) unawaited(_loadVersion());
    unawaited(_loadExtSummary());
  }

  /// 异步拉取「Pi 扩展」四项摘要;切服/改目录时通过序列号丢弃过期回包
  Future<void> _loadExtSummary({bool force = false}) async {
    final key = ExtSummaryCache.keyOf(widget.settings);
    final cached = ExtSummaryCache.peek(key);
    if (mounted && cached != _summary) setState(() => _summary = cached);
    if (!force && ExtSummaryCache.isFresh(key)) return;
    final seq = ++_summarySeq;
    final next = await ExtSummaryCache.fetch(widget.settings);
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
        Api(
          widget.settings.serverUrl,
          widget.settings.token,
        ).get('/api/version').catchError((_) => <String, dynamic>{}),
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
      // 版本拉取失败:只显示当前版本,停止转圈
      if (mounted) setState(() => _verLoading = false);
    }
  }

  /// registry 变更后的收尾:落盘已在 registry 完成,这里把启用项同步进运行时
  /// Settings,退出返回聊天页由 applySettings 对齐
  Future<void> _persistServers({bool haptic = false}) async {
    final reg = ServerRegistry.instance;
    if (reg.profiles.isEmpty) return;
    if (haptic) Haptics.send();
    final act = reg.active;
    final prevUrl = widget.settings.serverUrl;
    final prevToken = widget.settings.token;
    final prevCwd = widget.settings.cwd;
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
    if (id == ServerRegistry.instance.activeId) return;
    await ServerRegistry.instance.setActive(id);
    await _persistServers(haptic: true);
  }

  Future<bool> _editServer(ServerProfile s, {bool isNew = false}) async {
    final saved = await Navigator.push<ServerProfile>(
      context,
      MaterialPageRoute(
        builder: (_) => ServerEditPage(profile: s, isNew: isNew),
      ),
    );
    if (saved == null || !mounted) return false;
    await ServerRegistry.instance.upsert(saved);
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
    if (!ok) return null;
    return ServerRegistry.instance[fresh.id];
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
    await ServerRegistry.instance.remove(s.id);
    await _persistServers(haptic: true);
    return ServerRegistry.instance.activeId;
  }

  Future<void> _openServerManage() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => ServerManagePage(
          onSelect: _selectServer,
          onEdit: _editServer,
          onDelete: _deleteServer,
          onAdd: _addServerProfile,
        ),
      ),
    );
  }

  Future<void> _setMode(ThemeMode m) async {
    Haptics.light();
    await Prefs.instance.setMode(m);
  }

  Future<void> _setColorTheme(AppColorTheme t) async {
    Haptics.light();
    await Prefs.instance.setColorTheme(t);
  }

  Future<void> _toggleCompact(bool v) async {
    Haptics.light();
    widget.settings.compact = v;
    await Store.instance.setBool(K.compact, v);
    if (mounted) setState(() {});
  }

  Future<void> _openDesktopWidget() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => DesktopWidgetPage(initialCount: _widgetCount),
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
        ),
      ),
    );
    if (mounted) unawaited(_loadExtSummary(force: true));
  }

  // 子代理管理页;返回后刷新角标(新建/删除/启停都会变 overview 的 agents 计数)。
  // AI 创建回传提示词 → 关本页露出临时会话(会话已在底层新开并发送)
  Future<void> _openAgents(BuildContext context) async {
    final prompt = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => AgentManagePage(
          settings: widget.settings,
          onAskTemp: widget.onAskTemp,
        ),
      ),
    );
    if (mounted) unawaited(_loadExtSummary(force: true));
    if (prompt != null && mounted) Navigator.pop(context);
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
      builder: (_) =>
          AssetListPage(settings: widget.settings, title: title, fetch: fetch),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final ver = _ver;
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: Container(
        decoration: BoxDecoration(color: context.palette.bg),
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
            children: [
              if (ver != null && ver.hasUpdate)
                _UpdateBanner(info: ver, onDownload: _downloadApk),
              settingsSection(context, '连接', first: true),
              ListenableBuilder(
                listenable: ServerRegistry.instance,
                builder: (_, _) {
                  final reg = ServerRegistry.instance;
                  return _ConnectionCard(
                    loaded: _loaded,
                    active: reg.profiles.isEmpty ? null : reg.active,
                    serverCount: reg.profiles.length,
                    onEditActive: () {
                      if (reg.profiles.isNotEmpty) _editServer(reg.active);
                    },
                    onManage: _openServerManage,
                    onAdd: _addFromHome,
                  );
                },
              ),
              settingsSection(context, 'Pi 扩展'),
              _ExtensionsCard(
                summary: _summary,
                onOpenSkills: () => _openSkills(context),
                onOpenAgents: () => _openAgents(context),
                onOpenMcp: () => _openMcp(context),
                onOpenExtensions: () => _openExtensions(context),
              ),
              settingsSection(context, '外观与交互'),
              ListenableBuilder(
                listenable: Prefs.instance,
                builder: (_, _) => _ExperienceCard(
                  mode: Prefs.instance.mode,
                  onModeChanged: _setMode,
                  colorTheme: Prefs.instance.color,
                  onColorThemeChanged: _setColorTheme,
                  compact: widget.settings.compact,
                  onCompactChanged: _toggleCompact,
                  showDesktopWidget: _isAndroid,
                  widgetCount: _widgetCount,
                  onOpenDesktopWidget: _openDesktopWidget,
                ),
              ),
              settingsSection(context, '诊断与关于'),
              _AboutCard(
                errorCount: ErrorLog.entries.length,
                onOpenLog: _openLog,
                showVersion: !kIsWeb,
                verLoading: _verLoading,
                ver: ver,
                onDownloadApk: _downloadApk,
              ),
              const SizedBox(height: 18),
              settingsFooter(context, '修改实时生效 · 配置仅存本机'),
            ],
          ),
        ),
      ),
    );
  }
}
