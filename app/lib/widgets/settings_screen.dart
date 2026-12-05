import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../error_log.dart';
import '../models.dart';
import '../tokens.dart';
import '../util.dart';
import 'log_screen.dart';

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
          ),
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
  const SettingsScreen({super.key, required this.settings});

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
    final p = await SharedPreferences.getInstance();
    final (list, active) = await ServerProfile.load(p);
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
    final p = await SharedPreferences.getInstance();
    await p.setString('themeMode', themeModeKey(m));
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
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '外观',
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.3,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      cur.$4,
                      style: TextStyle(
                        fontSize: T.fsMicro,
                        height: 1.3,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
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
    final p = await SharedPreferences.getInstance();
    await ServerProfile.save(p, _servers, _activeId);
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
    final p = await SharedPreferences.getInstance();
    await p.setString('haptics', v ? 'on' : 'off');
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
    final cs = Theme.of(context).colorScheme;
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除服务器「${s.name.isEmpty ? s.serverUrl : s.name}」?'),
        content: const Text('仅删除本机保存的配置,不影响服务器本身。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: cs.error,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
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

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      // 保存按钮固定在底部(C5):不再埋在页面中间,拇指热区稳定
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: SizedBox(
            height: 48,
            child: FilledButton.icon(
              onPressed: _save,
              icon: const Icon(Icons.check_rounded, size: 19),
              label: const Text('保存配置'),
            ),
          ),
        ),
      ),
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
              _card(
                context,
                _loaded
                    ? RadioGroup<String>(
                        groupValue: _activeId,
                        onChanged: (v) {
                          if (v != null) setState(() => _activeId = v);
                        },
                        child: Column(
                          children: [
                            for (final s in _servers) ...[
                              _serverTile(s),
                              _hairline(context),
                            ],
                            _entryRow(
                              context,
                              Icons.add_circle_outline,
                              cs.primary,
                              '添加服务器',
                              '配置一台新的 Pi 服务器',
                              () {
                                _edit(
                                  ServerProfile(
                                    id: 'srv_${DateTime.now().millisecondsSinceEpoch}',
                                    token: Settings.defToken,
                                    cwd: Settings.defCwd,
                                  ),
                                  isNew: true,
                                );
                              },
                            ),
                          ],
                        ),
                      )
                    : const Padding(
                        padding: EdgeInsets.symmetric(vertical: 18),
                        child: Center(
                          child: SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        ),
                      ),
              ),
              _section(context, '能力与诊断'),
              _card(
                context,
                Column(
                  children: [
                    _entryRow(
                      context,
                      Icons.report_outlined,
                      cs.error,
                      '错误日志',
                      '最近的连接与运行报错',
                      () => Navigator.push(
                        context,
                        MaterialPageRoute(builder: (_) => const LogScreen()),
                      ),
                    ),
                    _hairline(context),
                    _entryRow(
                      context,
                      Icons.extension_outlined,
                      cs.primary,
                      'MCP 列表',
                      '模型可调用的外部工具服务器',
                      () => _openMcp(context),
                    ),
                    _hairline(context),
                    _entryRow(
                      context,
                      Icons.auto_awesome_outlined,
                      cs.secondary,
                      'Skill 列表',
                      '已安装的技能与说明',
                      () => _openSkills(context),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              // 触感反馈:跟在外观行下面,同为体验类开关
              _card(
                context,
                SwitchListTile(
                  value: Haptics.enabled,
                  onChanged: _toggleHaptics,
                  secondary: Icon(
                    Icons.vibration_outlined,
                    size: 20,
                    color: cs.primary,
                  ),
                  title: Text(
                    '触感反馈',
                    style: TextStyle(
                      fontSize: T.fsBody,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurface,
                    ),
                  ),
                  subtitle: Text(
                    '发送/删除等关键操作时轻微震动',
                    style: TextStyle(
                      fontSize: T.fsLabel,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              _section(context, '外观'),
              _card(context, _themeRow(context)),
              const SizedBox(height: 4),
              // 版本与更新(Android):server /api/version 扫 dl 目录自动推导
              if (!kIsWeb)
                _card(
                  context,
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: FutureBuilder(
                      future: _verFuture,
                      builder: (_, snap) {
                        if (!snap.hasData) {
                          return const SizedBox(
                            height: 20,
                            child: Center(
                              child: SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                            ),
                          );
                        }
                        final cur = (snap.data![0] as PackageInfo).version;
                        final r = snap.data![1] as Map<String, dynamic>;
                        final lat = r['latest'] as String?;
                        final apk = r['apk'] as String?;
                        final newer = lat != null && isNewer(lat, cur);
                        return Row(
                          children: [
                            Icon(
                              Icons.system_update_alt_outlined,
                              size: 18,
                              color: cs.onSurfaceVariant,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                lat == null
                                    ? '当前 v$cur · 无法获取最新版本'
                                    : newer
                                    ? '当前 v$cur · 最新 v$lat'
                                    : 'v$cur · 已是最新',
                                style: TextStyle(
                                  fontSize: T.fsBody,
                                  height: 1.3,
                                  color: cs.onSurface,
                                ),
                              ),
                            ),
                            if (newer && apk != null)
                              FilledButton.tonal(
                                onPressed: () => launchUrl(
                                  Uri.parse(
                                    '${widget.settings.serverUrl}/dl/$apk',
                                  ),
                                  mode: LaunchMode.externalApplication,
                                ),
                                child: const Text('下载'),
                                style: FilledButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ),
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

  void _openSkills(BuildContext context) =>
      _openList(context, 'Skills', (api) async {
        final r = await api.get('/api/skills');
        return [
          // 与 /skill 联想面板共用同一端点(shape: name/description/source/path/...)
          for (final s in (r['skills'] ?? []) as List)
            (s['name'] as String, s['description'] as String? ?? ''),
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

// ---------------- 单台服务器编辑页 ----------------

/// 编辑/新增一台服务器:名称、地址、令牌、工作目录 + 测试连接。
/// 保存时写回传入的 profile 对象(同一引用,父页持有),返回 true。
class ServerEditPage extends StatefulWidget {
  final ServerProfile profile;
  final bool isNew;
  const ServerEditPage({super.key, required this.profile, required this.isNew});

  @override
  State<ServerEditPage> createState() => _ServerEditPageState();
}

class _ServerEditPageState extends State<ServerEditPage> {
  late final name = TextEditingController(text: widget.profile.name);
  late final url = TextEditingController(text: widget.profile.serverUrl);
  late final token = TextEditingController(text: widget.profile.token);
  late final cwd = TextEditingController(text: widget.profile.cwd);
  static const _testing = '测试中…';
  static const _okPrefix = '✅ ';
  static const _failPrefix = '❌ ';
  String probe = '';
  bool obscure = true; // 令牌默认打码,可切换明文
  String? urlErr; // 内联字段错误(C5):不用 SnackBar 派错

  @override
  void dispose() {
    name.dispose();
    url.dispose();
    token.dispose();
    cwd.dispose();
    super.dispose();
  }

  /// 探测失败转人话:常见网络错误给出修复方向,原始报错进错误日志
  String _friendlyProbeError(Object e) {
    final s = '$e';
    ErrorLog.add('测试连接失败: $s');
    if (s.contains('Connection refused')) return '连接被拒绝:服务未启动或端口不对';
    if (s.contains('timed out') || s.contains('TimeoutException')) {
      return '连接超时:检查地址与网络(跨网段需服务端开放端口)';
    }
    if (s.contains('401') || s.contains('403')) return '令牌校验失败:检查 Token 是否一致';
    if (s.contains('404')) return '路径不对:确认这是 PiBuddy 服务端地址';
    return '无法连接:$s';
  }

  /// 用当前填写的地址/令牌即时拼一个临时配置:测试与目录浏览都指向它
  Settings _tmp() =>
      Settings(serverUrl: url.text.trim(), token: token.text.trim());

  Future<void> _test() async {
    setState(() => probe = _testing);
    try {
      await Api(_tmp()).get('/api/health');
      setState(() => probe = '$_okPrefix连接成功');
    } catch (e) {
      setState(() => probe = '$_failPrefix${_friendlyProbeError(e)}');
    }
  }

  void _save() {
    final u = url.text.trim();
    final err = _validateUrl(u);
    if (err != null) {
      setState(() => urlErr = err);
      return;
    }
    if (urlErr != null) setState(() => urlErr = null);
    var n = name.text.trim();
    if (n.isEmpty) {
      final host = Uri.tryParse(u)?.host;
      n = (host == null || host.isEmpty) ? u : host;
    }
    widget.profile
      ..name = n
      ..serverUrl = u
      ..token = token.text.trim()
      ..cwd = cwd.text.trim();
    Navigator.pop(context, true);
  }

  /// 地址格式校验:非空 + http(s) 头 + host 可解析
  String? _validateUrl(String u) {
    if (u.isEmpty) return '请填写服务器地址';
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      return '地址需以 http:// 或 https:// 开头';
    }
    final host = Uri.tryParse(u)?.host ?? '';
    if (host.isEmpty) return '地址格式不完整:缺少主机名或端口';
    return null;
  }

  Widget _probeView(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (probe.isEmpty) return const SizedBox.shrink();
    final ok = probe.startsWith(_okPrefix);
    final testing = probe == _testing;
    final text = testing ? probe : probe.substring(2);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (testing)
          const SizedBox(
            width: 13,
            height: 13,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        else
          Icon(
            ok ? Icons.check_circle_rounded : Icons.error_outline,
            size: 14,
            color: ok ? context.palette.success : context.palette.danger,
          ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            text,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: T.fsLabel,
              height: 1.3,
              color: ok
                  ? context.palette.success
                  : testing
                  ? cs.onSurfaceVariant
                  : context.palette.danger,
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    InputDecoration deco(String label, {String? hint, Widget? suffix}) =>
        InputDecoration(
          labelText: label,
          hintText: hint,
          suffixIcon: suffix,
          isDense: true,
        );
    final field = TextStyle(
      fontSize: T.fsBody,
      height: 1.4,
      color: cs.onSurface,
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.isNew ? '添加服务器' : '编辑服务器'),
        actions: [
          TextButton.icon(
            onPressed: _save,
            icon: const Icon(Icons.check_rounded, size: 18),
            label: const Text('保存'),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Container(
        decoration: BoxDecoration(gradient: context.palette.bgGradient),
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              _section(context, '基本信息'),
              _card(
                context,
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Column(
                    children: [
                      TextField(
                        controller: name,
                        style: field,
                        decoration: deco('名称', hint: '如:公司电脑 / 家里的 Pi'),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: url,
                        style: field,
                        onChanged: (_) {
                          if (urlErr != null) setState(() => urlErr = null);
                        },
                        keyboardType: TextInputType.url,
                        autocorrect: false,
                        decoration: deco(
                          '服务器地址',
                          hint: 'http://192.168.1.5:8788',
                        ).copyWith(errorText: urlErr, errorMaxLines: 2),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: token,
                        obscureText: obscure,
                        style: field,
                        decoration: deco(
                          '访问令牌 (Token)',
                          suffix: IconButton(
                            tooltip: obscure ? '显示' : '隐藏',
                            icon: Icon(
                              obscure
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined,
                              size: 19,
                              color: cs.onSurfaceVariant,
                            ),
                            onPressed: () => setState(() => obscure = !obscure),
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                            onPressed: _test,
                            icon: const Icon(
                              Icons.wifi_tethering_rounded,
                              size: 17,
                            ),
                            label: const Text('测试连接'),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: _probeView(context),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              _section(context, '工作目录'),
              _card(
                context,
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: TextField(
                    controller: cwd,
                    style: field,
                    decoration: deco(
                      '服务器上的工作目录',
                      hint: '/home/user/project',
                      suffix: IconButton(
                        tooltip: '浏览目录',
                        icon: Icon(
                          Icons.folder_open_rounded,
                          size: 19,
                          color: cs.primary,
                        ),
                        onPressed: () async {
                          final picked = await Navigator.push<String>(
                            context,
                            MaterialPageRoute(
                              builder: (_) => CwdPicker(
                                settings: _tmp(),
                                initial: cwd.text.trim(),
                              ),
                            ),
                          );
                          if (picked != null) cwd.text = picked;
                        },
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 4),
              _footer(context, '每台服务器独立保存令牌与工作目录'),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------- 通用资源列表页(MCP/Skill) ----------------

/// MCP/Skill 只读列表:Stateful 持有 future(避免重建重复请求),
/// 失败给出内联错误 + 重试按钮(C5)
class _AssetListPage extends StatefulWidget {
  final Settings settings;
  final String title;
  final Future<List<(String, String)>> Function(Api api) fetch;
  const _AssetListPage({
    required this.settings,
    required this.title,
    required this.fetch,
  });

  @override
  State<_AssetListPage> createState() => _AssetListPageState();
}

class _AssetListPageState extends State<_AssetListPage> {
  late Future<List<(String, String)>> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.fetch(Api(widget.settings));
  }

  void _retry() {
    setState(() => _future = widget.fetch(Api(widget.settings)));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: FutureBuilder<List<(String, String)>>(
        future: _future,
        builder: (_, snap) {
          if (snap.connectionState != ConnectionState.done)
            return const Center(child: CircularProgressIndicator());
          if (snap.hasError) {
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
                      '${snap.error}',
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
                      onPressed: _retry,
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('重试'),
                    ),
                  ],
                ),
              ),
            );
          }
          final items = snap.data ?? const [];
          if (items.isEmpty)
            return Center(
              child: Text(
                '暂无${widget.title}配置',
                style: TextStyle(
                  color: cs.onSurfaceVariant,
                  fontSize: T.fsBody,
                ),
              ),
            );
          final isSkill = widget.title.contains('Skill');
          return ListView.builder(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 16),
            itemCount: items.length,
            itemBuilder: (_, i) {
              final (name, desc) = items[i];
              final color = isSkill ? cs.secondary : cs.primary;
              // 卡片行样式对齐 workspace/sessions 弹层(fillSubtle 圆角 + 剩色头像图标)
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Material(
                  color: context.palette.fillSubtle,
                  borderRadius: BorderRadius.circular(T.rBubble),
                  child: ListTile(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 4,
                    ),
                    leading: CircleAvatar(
                      radius: 17,
                      backgroundColor: color.withValues(alpha: 0.13),
                      child: Icon(
                        isSkill
                            ? Icons.auto_awesome_outlined
                            : Icons.extension_outlined,
                        size: 17,
                        color: color,
                      ),
                    ),
                    title: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.3,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurface,
                      ),
                    ),
                    subtitle: desc.isEmpty
                        ? null
                        : Text(
                            desc,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: T.fsLabel,
                              height: 1.35,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

// ---------------- 服务器目录选择器 ----------------

/// 浏览服务端目录选 cwd:逐级进入,底部确认使用
/// shortcut: 只列目录不列文件;目录可能很大,一次性 readdir 够快(本地盘)
class CwdPicker extends StatefulWidget {
  final Settings settings;
  final String initial;
  const CwdPicker({super.key, required this.settings, required this.initial});

  @override
  State<CwdPicker> createState() => _CwdPickerState();
}

class _CwdPickerState extends State<CwdPicker> {
  late String cur = widget.initial;
  List<String>? dirs;
  String? parent;
  String? err;
  String selected = '';
  bool showHidden = false; // 隐藏目录默认折叠(C6)
  List<String> recents = []; // 最近使用过的工作目录

  @override
  void initState() {
    super.initState();
    _load(cur);
    _loadRecents();
  }

  Future<void> _loadRecents() async {
    final p = await SharedPreferences.getInstance();
    if (mounted)
      setState(() => recents = p.getStringList('recentCwds') ?? const []);
  }

  /// 使用目录时回写最近记录(去重,最多 5 条)
  Future<void> _rememberRecent(String p) async {
    if (p.isEmpty || p == '/') return;
    final next = [p, ...recents.where((r) => r != p)];
    if (next.length > 5) next.removeRange(5, next.length);
    final sp = await SharedPreferences.getInstance();
    await sp.setStringList('recentCwds', next);
  }

  /// 面包屑只展示尾部两段(完整路径放 Tooltip),避免长路径被截头留尾
  String get _crumbLabel {
    final segs = cur.split('/').where((s) => s.isNotEmpty).toList();
    if (segs.length <= 2) return cur;
    return '…/${segs.sublist(segs.length - 2).join('/')}';
  }

  Future<void> _load(String p) async {
    setState(() {
      dirs = null;
      err = null;
      cur = p;
    });
    final api = Api(widget.settings);
    try {
      final r = await api.get('/api/fs', {'path': p});
      if (!mounted) return;
      setState(() {
        dirs = ((r['dirs'] ?? []) as List).cast<String>();
        parent = r['parent'] as String?;
        if (selected.isEmpty) selected = cur;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => err = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('选择工作目录'),
        actions: [
          IconButton(
            tooltip: showHidden ? '隐藏隐藏目录' : '显示隐藏目录',
            icon: Icon(
              showHidden
                  ? Icons.visibility_rounded
                  : Icons.visibility_off_outlined,
            ),
            onPressed: () => setState(() => showHidden = !showHidden),
          ),
          IconButton(
            tooltip: '根目录',
            icon: const Icon(Icons.home_outlined),
            onPressed: () => _load('/'),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: [
          // 面包屑:当前路径 + 返回上级(整条可点返回上一级) — 卡片样式对齐弹层
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
            child: Material(
              color: context.palette.fillSubtle,
              borderRadius: BorderRadius.circular(T.rBubble),
              child: InkWell(
                borderRadius: BorderRadius.circular(T.rBubble),
                onTap: parent != null ? () => _load(parent!) : null,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                  child: Row(
                    children: [
                      Icon(
                        parent != null
                            ? Icons.arrow_upward_rounded
                            : Icons.folder_rounded,
                        size: 16,
                        color: parent != null
                            ? cs.primary
                            : cs.onSurfaceVariant,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Tooltip(
                          message: cur,
                          child: Text(
                            _crumbLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: T.fsLabel,
                              height: 1.3,
                              color: cs.onSurface,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (parent != null)
                        Text(
                          '上一级',
                          style: TextStyle(
                            fontSize: T.fsMicro,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: err != null
                ? _placeholder(context, Icons.error_outline, '无法读取:$err')
                : dirs == null
                ? const Center(child: CircularProgressIndicator())
                : dirs!.isEmpty
                ? _placeholder(
                    context,
                    Icons.folder_off_outlined,
                    '此目录下没有子目录\n可直接使用当前目录',
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                    itemCount: dirs!
                        .where((d) => showHidden || !d.startsWith('.'))
                        .length,
                    itemBuilder: (_, i) {
                      final visible = dirs!.where(
                        (d) => showHidden || !d.startsWith('.'),
                      );
                      final d = visible.elementAt(i);
                      final hidden = d.startsWith('.');
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Material(
                          color: context.palette.fillSubtle,
                          borderRadius: BorderRadius.circular(T.rBubble),
                          child: ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 2,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(T.rBubble),
                            ),
                            leading: Icon(
                              hidden
                                  ? Icons.folder_special_outlined
                                  : Icons.folder_outlined,
                              size: 20,
                              color: hidden ? cs.onSurfaceVariant : cs.tertiary,
                            ),
                            title: Text(
                              d,
                              style: TextStyle(
                                fontSize: T.fsBody,
                                height: 1.3,
                                color: cs.onSurface,
                              ),
                            ),
                            trailing: Icon(
                              Icons.chevron_right_rounded,
                              size: 18,
                              color: cs.onSurfaceVariant,
                            ),
                            onTap: () =>
                                _load('$cur/${d}'.replaceAll('/+', '/')),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 最近使用:点击直接选用,省去重新导航(C6)
              if (recents.isNotEmpty && cur == widget.initial)
                Container(
                  height: 44,
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: recents.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (_, i) {
                      final r = recents[i];
                      final segs = r.split('/').where((s) => s.isNotEmpty);
                      final label = segs.isEmpty ? r : segs.last;
                      return ActionChip(
                        label: Text(
                          label,
                          style: TextStyle(
                            fontSize: T.fsMicro,
                            color: cs.onSurface,
                          ),
                        ),
                        tooltip: r,
                        onPressed: () {
                          _rememberRecent(r);
                          Navigator.pop(context, r);
                        },
                      );
                    },
                  ),
                ),
              FilledButton.icon(
                icon: const Icon(Icons.check_rounded, size: 19),
                label: const Text('使用此目录'),
                onPressed: () {
                  _rememberRecent(cur);
                  Navigator.pop(context, cur);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _placeholder(BuildContext context, IconData icon, String text) =>
      Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: context.palette.fillSubtle,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  icon,
                  size: 28,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                text,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: T.fsBody,
                  height: 1.45,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 14),
              if (cur != '/')
                OutlinedButton(
                  onPressed: () => _load('/'),
                  child: const Text('回根目录'),
                ),
            ],
          ),
        ),
      );
}
