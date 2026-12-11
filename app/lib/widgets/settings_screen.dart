import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../error_log.dart';
import '../tokens.dart';
import '../util.dart';
import 'dialogs.dart';
import 'log_screen.dart';
import '../store.dart';
import '../settings.dart';
import '../widget_sync.dart';
import 'package_manage_page.dart';
import 'skill_manage_page.dart';

part 'asset_list_page.dart';
part 'cwd_picker.dart';
part 'cwd_picker_parts.dart';
part 'server_edit_page.dart';
part 'server_edit_parts.dart';
part 'settings_sections.dart';

// ---------------- 设置页(两个页面共用的小部件) ----------------

/// 分组标题:小号、略加字距、弱化色
Widget _section(BuildContext context, String t) => Padding(
  padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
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

/// 分组卡片:淡底无边框,组内靠留白与单条分隔线分层
Widget _card(BuildContext context, Widget child) => Container(
  margin: const EdgeInsets.only(bottom: 14),
  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
  decoration: BoxDecoration(
    color: context.palette.fillSubtle,
    borderRadius: BorderRadius.circular(T.rPanel),
  ),
  child: child,
);

Widget _hairline(BuildContext context) =>
    Divider(height: 1, color: context.palette.hairline);

/// 图标 + 标题 + 副标题 + 箭头的入口行
/// 设置行左段:标题/副标题两行(_entryRow 与外观行共用)
Expanded _settingsLead(String title, String subtitle, ColorScheme cs) =>
    Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 14,
              height: 1.3,
              fontWeight: FontWeight.w600,
              color: cs.onSurface,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            style: TextStyle(
              fontSize: T.fsMicro,
              height: 1.3,
              color: cs.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );

Widget _entryRow(
  BuildContext context,
  IconData icon,
  Color color,
  String title,
  String subtitle,
  VoidCallback onTap,
) {
  final cs = Theme.of(context).colorScheme;
  return InkWell(
    borderRadius: BorderRadius.circular(T.rInner),
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.13),
              borderRadius: BorderRadius.circular(T.rInner),
            ),
            child: Icon(icon, size: 18, color: color),
          ),
          const SizedBox(width: 12),
          _settingsLead(title, subtitle, cs),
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

Widget _footer(BuildContext context, String text) => Center(
  child: Text(
    text,
    style: TextStyle(
      color: Theme.of(context).colorScheme.onSurfaceVariant
          .withValues(alpha: 0.7),
      fontSize: T.fsMicro,
      height: 1.4,
    ),
  ),
);

// ---------------- 设置页 ----------------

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

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  List<ServerProfile> _servers = [];
  String _activeId = '';
  bool _loaded = false;
  late ThemeMode _mode = appThemeMode.value;
  // 版本查询 future 提到 initState:build 里每次重建都新建 future 会重复请求+闪烁
  late final Future<List<dynamic>> _verFuture = !kIsWeb
      ? Future.wait([
          PackageInfo.fromPlatform(),
          Api(widget.settings)
              .get('/api/version')
              .catchError((_) => <String, dynamic>{}),
        ])
      : Future.value(<dynamic>[null, <String, dynamic>{}]);

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final (list, active) = await ServerProfile.load();
    if (!mounted) return;
    setState(() {
      _servers = list;
      _activeId = active;
      _loaded = true;
    });
  }

  ServerProfile? get _active =>
      _servers.where((s) => s.id == _activeId).firstOrNull;

  /// 切换外观:即时生效(MaterialApp 监听 appThemeMode),并持久化
  Future<void> _setMode(ThemeMode m) async {
    setState(() => _mode = m);
    appThemeMode.value = m;
    await Store.instance.setString(K.themeMode, themeModeKey(m));
  }

  /// 外观行:三段式分段控件(跟随系统 / 浅色 / 深色),选中段滑块式高亮
  Widget _themeRow(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    const opts = <(ThemeMode, IconData, String, String)>[
      (ThemeMode.system, Icons.brightness_auto_outlined, '跟随系统', '随系统深浅自动切换'),
      (ThemeMode.light, Icons.light_mode_outlined, '浅色', '晨雾 · 冷白底'),
      (ThemeMode.dark, Icons.dark_mode_outlined, '深色', '深空 · 海军蓝底'),
    ];
    final cur = opts.firstWhere((o) => o.$1 == _mode);
    final thumb = cs.brightness == Brightness.dark
        ? cs.surfaceContainerHigh
        : cs.surfaceContainerLowest;
    const seg = BorderRadius.all(Radius.circular(T.rChip - 3));
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 12, 6, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: 0.13),
                  borderRadius: BorderRadius.circular(T.rInner),
                ),
                child: Icon(cur.$2, size: 18, color: cs.primary),
              ),
              const SizedBox(width: 12),
              _settingsLead('外观', cur.$4, cs),
            ],
          ),
          const SizedBox(height: 12),
          Material(
            color: p.stroke,
            borderRadius: const BorderRadius.all(Radius.circular(T.rChip)),
            child: Padding(
              padding: const EdgeInsets.all(3),
              child: Row(
                children: [
                  for (final (m, icon, label, _) in opts)
                    Expanded(
                      child: InkWell(
                        borderRadius: seg,
                        onTap: () => _setMode(m),
                        child: AnimatedContainer(
                          duration: T.durFast,
                          curve: T.curve,
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          decoration: BoxDecoration(
                            color: _mode == m ? thumb : Colors.transparent,
                            borderRadius: seg,
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                icon,
                                size: 16,
                                color: _mode == m
                                    ? cs.primary
                                    : cs.onSurfaceVariant,
                              ),
                              const SizedBox(width: 5),
                              Text(
                                label,
                                style: TextStyle(
                                  fontSize: T.fsMicro,
                                  height: 1.2,
                                  fontWeight: _mode == m
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                  color: _mode == m
                                      ? cs.primary
                                      : cs.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 保存:持久化服务器列表与启用项,并把运行时 Settings 指向启用服务器
  Future<void> _save() async {
    final act = _active;
    if (act == null) return; // 列表不许删空,activeId 必命中
    Haptics.send();
    await ServerProfile.save(_servers, _activeId);
    widget.settings
      ..serverUrl = act.serverUrl
      ..token = act.token
      ..cwd = act.cwd;
    if (mounted) Navigator.pop(context);
  }

  /// 触感反馈开关:即时生效 + 持久化(main() 启动时读回)
  Future<void> _toggleHaptics(bool v) async {
    Haptics.enabled = v;
    if (v) Haptics.light();
    await Store.instance.setString(K.haptics, v ? 'on' : 'off');
    if (mounted) setState(() {});
  }

  Future<void> _edit(ServerProfile s, {bool isNew = false}) async {
    final ok = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => ServerEditPage(profile: s, isNew: isNew),
      ),
    );
    // 编辑页保存时已写回同一 profile 对象;新增则入列
    if (ok == true && mounted) {
      setState(() {
        if (isNew) _servers.add(s);
      });
    }
  }

  Future<void> _delete(ServerProfile s) async {
    final sure = await confirmDialog(
      context,
      title: '删除服务器「${s.name.isEmpty ? s.serverUrl : s.name}」?',
      content: '仅删除本机保存的配置,不影响服务器本身。',
    );
    if (sure != true || !mounted) return;
    setState(() {
      _servers.remove(s);
      if (_activeId == s.id) _activeId = _servers.first.id;
    });
  }

  /// 单行服务器:点击整行/Radio 启用(全局仅一台),右侧编辑与删除
  Widget _serverTile(ServerProfile s) {
    final cs = Theme.of(context).colorScheme;
    final on = s.id == _activeId;
    return InkWell(
      borderRadius: BorderRadius.circular(T.rInner),
      onTap: () => setState(() => _activeId = s.id),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
        child: Row(
          children: [
            Radio<String>(value: s.id, visualDensity: VisualDensity.compact),
            const SizedBox(width: 2),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          s.name.isEmpty ? s.serverUrl : s.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            height: 1.3,
                            fontWeight: FontWeight.w600,
                            color: on ? cs.primary : cs.onSurface,
                          ),
                        ),
                      ),
                      if (on) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: cs.primary.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(T.rInner),
                          ),
                          child: Text(
                            '使用中',
                            style: TextStyle(
                              fontSize: T.fsMicro,
                              height: 1.3,
                              fontWeight: FontWeight.w600,
                              color: cs.primary,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    [
                      if (s.name.isNotEmpty) s.serverUrl,
                      s.cwd,
                    ].where((t) => t.isNotEmpty).join(' · '),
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
            ),
            IconButton(
              tooltip: '编辑',
              visualDensity: VisualDensity.compact,
              icon: Icon(
                Icons.edit_outlined,
                size: 18,
                color: cs.onSurfaceVariant,
              ),
              onPressed: () => _edit(s),
            ),
            if (_servers.length > 1)
              IconButton(
                tooltip: '删除',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  Icons.delete_outline,
                  size: 18,
                  color: cs.onSurfaceVariant,
                ),
                onPressed: () => _delete(s),
              ),
          ],
        ),
      ),
    );
  }

  /// 「添加服务器」:以默认 token/cwd 起一张新档案直接进编辑页
  void _addServer() => _edit(
    ServerProfile(
      id: 'srv_${DateTime.now().millisecondsSinceEpoch}',
      token: Settings.defToken,
      cwd: Settings.defCwd,
    ),
    isNew: true,
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      // 保存按钮固定在底部:拇指热区稳定
      bottomNavigationBar: _SaveBar(onSave: _save),
      body: Container(
        decoration: BoxDecoration(gradient: context.palette.bgGradient),
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              _section(
                context,
                _loaded ? '服务器 · ${_servers.length} 台,启用 1 台' : '服务器',
              ),
              _ServersCard(
                loaded: _loaded,
                servers: _servers,
                activeId: _activeId,
                tileBuilder: _serverTile,
                onPick: (id) => setState(() => _activeId = id),
                onAdd: _addServer,
              ),
              _section(context, '能力与诊断'),
              _ToolsCard(
                onOpenLog: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const LogScreen()),
                ),
                onOpenMcp: () => _openMcp(context),
                onOpenSkills: () => _openSkills(context),
                onOpenPackages: () => _openPackages(context),
                onOpenExtensions: () => _openExtensions(context),
              ),
              const SizedBox(height: 6),
              // 触感反馈:跟在外观行下面,同为体验类开关
              _HapticsCard(value: Haptics.enabled, onChanged: _toggleHaptics),
              const SizedBox(height: 18),
              _section(context, '外观'),
              _card(context, _themeRow(context)),
              if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
                const _DesktopWidgetCard(),
              const SizedBox(height: 4),
              // 版本与更新(Android):server /api/version 扫 dl 目录自动推导
              if (!kIsWeb)
                _VersionCard(
                  future: _verFuture,
                  serverUrl: widget.settings.serverUrl,
                ),
              const SizedBox(height: 4),
              _footer(context, '配置仅存本机 · 服务端于 pibuddy/server 运行 npm start'),
            ],
          ),
        ),
      ),
    );
  }

  void _openMcp(BuildContext context) =>
      _openList(context, 'MCP 服务器', (api) async {
        final r = await api.get('/api/mcp');
        return [
          for (final s in (r['servers'] ?? []) as List)
            (s['name'] as String, '${s['type']} · ${s['detail'] ?? ''}'),
        ];
      });

  // Skill 管理页自带启停/详情/新建,不走通用只读列表;cwd 取设置页当前工作区(项目视图针对它)
  void _openSkills(BuildContext context) => Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) => SkillManagePage(
        settings: widget.settings,
        onPrefill: widget.onPrefill,
        onOpenPackages: () => _openPackages(context),
      ),
    ),
  );

  // Pi 包管理页(P2a):列表、检查更新、单包/全部更新与进度回显
  void _openPackages(BuildContext context) => Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) => PackageManagePage(
        settings: widget.settings,
        progressStream: widget.packageProgress,
      ),
    ),
  );

  void _openExtensions(BuildContext context) =>
      _openList(context, '插件', (api) async {
        final r = await api.get('/api/extensions');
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
  void _openList(
    BuildContext context,
    String title,
    Future<List<(String, String)>> Function(Api api) fetch,
  ) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => _AssetListPage(
          settings: widget.settings,
          title: title,
          fetch: fetch,
        ),
      ),
    );
  }
}
