import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../models.dart';
import '../tokens.dart';
import '../util.dart';
import 'log_screen.dart';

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
  // 版本查询 future 提到 initState:build 里每次重建都新建 future 会重复请求+闪烁
  late final Future<List<dynamic>> _verFuture = !kIsWeb
      ? Future.wait([
          PackageInfo.fromPlatform(),
          Api(widget.settings).get('/api/version').catchError((_) => <String, dynamic>{}),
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

  ServerProfile? get _active => _servers.where((s) => s.id == _activeId).firstOrNull;

  /// 保存:持久化服务器列表与启用项,并把运行时 Settings 指向启用服务器
  Future<void> _save() async {
    final act = _active;
    if (act == null) return; // 列表不许删空,activeId 必命中
    final p = await SharedPreferences.getInstance();
    await ServerProfile.save(p, _servers, _activeId);
    widget.settings
      ..serverUrl = act.serverUrl
      ..token = act.token
      ..cwd = act.cwd;
    if (mounted) Navigator.pop(context);
  }

  Future<void> _edit(ServerProfile s, {bool isNew = false}) async {
    final ok = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => ServerEditPage(profile: s, isNew: isNew)));
    // 编辑页保存时已写回同一 profile 对象;新增则入列
    if (ok == true && mounted) {
      setState(() {
        if (isNew) _servers.add(s);
      });
    }
  }

  Future<void> _delete(ServerProfile s) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除服务器「${s.name.isEmpty ? s.serverUrl : s.name}」?'),
        content: const Text('仅删除本机保存的配置,不影响服务器本身。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error, foregroundColor: Theme.of(ctx).colorScheme.onError),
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
        child: Row(children: [
          Radio<String>(value: s.id, visualDensity: VisualDensity.compact),
          const SizedBox(width: 2),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Flexible(
                  child: Text(
                    s.name.isEmpty ? s.serverUrl : s.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: on ? cs.primary : cs.onSurface),
                  ),
                ),
                if (on) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                    decoration: BoxDecoration(color: cs.primary.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(T.rInner)),
                    child: Text('使用中', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: cs.primary)),
                  ),
                ],
              ]),
              const SizedBox(height: 1),
              Text(
                [if (s.name.isNotEmpty) s.serverUrl, s.cwd].where((t) => t.isNotEmpty).join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
              ),
            ]),
          ),
          IconButton(
            tooltip: '编辑',
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.edit_outlined, size: 18, color: cs.onSurfaceVariant),
            onPressed: () => _edit(s),
          ),
          if (_servers.length > 1)
            IconButton(
              tooltip: '删除',
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.delete_outline, size: 18, color: cs.onSurfaceVariant),
              onPressed: () => _delete(s),
            ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    // 分组卡片容器:与模型面板/时间轴同一套语言
    Widget card(Widget child) => Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: cs.surfaceContainerLow, borderRadius: BorderRadius.circular(T.rPanel), border: Border.all(color: cs.outlineVariant, width: 0.5)),
      child: child,
    );
    Widget section(String t) => Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
      child: Text(t, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, letterSpacing: 0.6, color: cs.onSurfaceVariant)),
    );
    Widget entryRow(IconData icon, Color color, String title, String subtitle, VoidCallback onTap) => InkWell(
      borderRadius: BorderRadius.circular(T.rInner),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
        child: Row(children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(color: color.withValues(alpha: 0.13), borderRadius: BorderRadius.circular(10)),
            child: Icon(icon, size: 18, color: color),
          ),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
            const SizedBox(height: 1),
            Text(subtitle, style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
          ])),
          Icon(Icons.chevron_right, size: 18, color: cs.onSurfaceVariant),
        ]),
      ),
    );
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: Container(
        decoration: const BoxDecoration(gradient: T.bgGradient),
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              section(_loaded ? '服务器 · ${_servers.length} 台,启用 1 台' : '服务器'),
              card(
                _loaded
                    ? RadioGroup<String>(
                        groupValue: _activeId,
                        onChanged: (v) {
                          if (v != null) setState(() => _activeId = v);
                        },
                        child: Column(children: [
                          for (final s in _servers) _serverTile(s),
                          Divider(height: 1, color: cs.outlineVariant.withValues(alpha: 0.5)),
                          entryRow(Icons.add_circle_outline, cs.primary, '添加服务器', '配置一台新的 Pi 服务器', () {
                            _edit(ServerProfile(
                              id: 'srv_${DateTime.now().millisecondsSinceEpoch}',
                              token: Settings.defToken,
                              cwd: Settings.defCwd,
                            ), isNew: true);
                          }),
                        ]),
                      )
                    : const Padding(padding: EdgeInsets.symmetric(vertical: 18), child: Center(child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)))),
              ),
              section('能力与诊断'),
              card(Column(children: [
                entryRow(Icons.report_outlined, cs.error, '错误日志', '最近的连接与运行报错', () => Navigator.push(context, MaterialPageRoute(builder: (_) => const LogScreen()))),
                Divider(height: 1, color: cs.outlineVariant.withValues(alpha: 0.5)),
                entryRow(Icons.extension_outlined, cs.primary, 'MCP 列表', '模型可调用的外部工具服务器', () => _openMcp(context)),
                Divider(height: 1, color: cs.outlineVariant.withValues(alpha: 0.5)),
                entryRow(Icons.auto_awesome_outlined, cs.secondary, 'Skill 列表', '已安装的技能与说明', () => _openSkills(context)),
              ])),
              const SizedBox(height: 4),
              SizedBox(
                height: 48,
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(T.rSheet))),
                  onPressed: _save,
                  icon: const Icon(Icons.check_rounded, size: 19),
                  label: const Text('保存', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                ),
              ),
              const SizedBox(height: 18),
              // 版本与更新(Android):server /api/version 扫 dl 目录自动推导
              if (!kIsWeb)
                card(
                  FutureBuilder(
                    future: _verFuture,
                    builder: (_, snap) {
                      if (!snap.hasData) return const SizedBox(height: 20, child: Center(child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))));
                      final cur = (snap.data![0] as PackageInfo).version;
                      final r = snap.data![1] as Map<String, dynamic>;
                      final lat = r['latest'] as String?;
                      final apk = r['apk'] as String?;
                      final newer = lat != null && isNewer(lat, cur);
                      return Row(children: [
                        Icon(Icons.system_update, size: 18, color: cs.onSurfaceVariant),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            lat == null ? '当前 v$cur · 无法获取最新版本' : newer ? '当前 v$cur · 最新 v$lat' : 'v$cur · 已是最新',
                            style: const TextStyle(fontSize: 13.5),
                          ),
                        ),
                        if (newer && apk != null)
                          FilledButton.tonalIcon(
                            onPressed: () => launchUrl(Uri.parse('${widget.settings.serverUrl}/dl/$apk'), mode: LaunchMode.externalApplication),
                            icon: const Icon(Icons.download, size: 16),
                            label: const Text('下载新版', style: TextStyle(fontSize: 12.5)),
                            style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
                          ),
                      ]);
                    },
                  ),
                ),
              const SizedBox(height: 4),
              Center(child: Text('配置仅存本机 · 服务端于 pibuddy/server 运行 npm start', style: TextStyle(color: cs.onSurfaceVariant.withValues(alpha: 0.7), fontSize: 11))),
            ],
          ),
        ),
      ),
    );
  }

  void _openMcp(BuildContext context) => _openList(context, 'MCP 服务器', (api) async {
        final r = await api.get('/api/mcp');
        return [for (final s in (r['servers'] ?? []) as List) (s['name'] as String, '${s['type']} · ${s['detail'] ?? ''}')];
      });

  void _openSkills(BuildContext context) => _openList(context, 'Skills', (api) async {
        final r = await api.get('/api/skills');
        return [for (final s in (r['skills'] ?? []) as List) (s['name'] as String, s['desc'] as String? ?? '')];
      });
  void _openList(BuildContext context, String title, Future<List<(String, String)>> Function(Api api) fetch) {
    Navigator.push(context, MaterialPageRoute(builder: (_) => _AssetListPage(settings: widget.settings, title: title, fetch: fetch)));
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
  String probe = '';
  bool obscure = true; // 令牌默认打码,可切换明文

  @override
  void dispose() {
    name.dispose();
    url.dispose();
    token.dispose();
    cwd.dispose();
    super.dispose();
  }

  /// 用当前填写的地址/令牌即时拼一个临时配置:测试与目录浏览都指向它
  Settings _tmp() => Settings(serverUrl: url.text.trim(), token: token.text.trim());

  Future<void> _test() async {
    setState(() => probe = '测试中…');
    try {
      await Api(_tmp()).get('/api/health');
      setState(() => probe = '✅ 连接成功');
    } catch (e) {
      setState(() => probe = '❌ $e');
    }
  }

  void _save() {
    final u = url.text.trim();
    if (u.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('请填写服务器地址'), duration: Duration(seconds: 2)));
      return;
    }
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

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    Widget card(Widget child) => Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: cs.surfaceContainerLow, borderRadius: BorderRadius.circular(T.rPanel), border: Border.all(color: cs.outlineVariant, width: 0.5)),
      child: child,
    );
    Widget section(String t) => Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
      child: Text(t, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, letterSpacing: 0.6, color: cs.onSurfaceVariant)),
    );
    InputDecoration deco(String label, {String? hint, Widget? suffix}) => InputDecoration(
      labelText: label,
      hintText: hint,
      filled: true,
      fillColor: cs.surfaceContainer,
      suffixIcon: suffix,
      isDense: true,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(T.rSheet), borderSide: BorderSide(color: cs.outlineVariant)),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(T.rSheet), borderSide: BorderSide(color: cs.outlineVariant)),
      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(T.rSheet), borderSide: BorderSide(color: cs.primary, width: 1.2)),
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.isNew ? '添加服务器' : '编辑服务器'),
        actions: [
          TextButton.icon(
            onPressed: _save,
            icon: const Icon(Icons.check_rounded, size: 18),
            label: const Text('保存', style: TextStyle(fontWeight: FontWeight.w600)),
          ),
          const SizedBox(width: 6),
        ],
      ),
      body: Container(
        decoration: const BoxDecoration(gradient: T.bgGradient),
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              section('基本信息'),
              card(Column(children: [
                TextField(controller: name, style: const TextStyle(fontSize: 14), decoration: deco('名称', hint: '如:公司电脑 / 家里的 Pi')),
                const SizedBox(height: 12),
                TextField(controller: url, style: const TextStyle(fontSize: 14), decoration: deco('服务器地址', hint: 'http://192.168.1.5:8788')),
                const SizedBox(height: 12),
                TextField(
                  controller: token,
                  obscureText: obscure,
                  style: const TextStyle(fontSize: 14),
                  decoration: deco('访问令牌 (Token)', suffix: IconButton(
                    tooltip: obscure ? '显示' : '隐藏',
                    icon: Icon(obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined, size: 19, color: cs.onSurfaceVariant),
                    onPressed: () => setState(() => obscure = !obscure),
                  )),
                ),
                const SizedBox(height: 12),
                Row(children: [
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 14), visualDensity: VisualDensity.compact),
                    onPressed: _test,
                    icon: const Icon(Icons.wifi_tethering, size: 17),
                    label: const Text('测试连接'),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: probe.isEmpty
                        ? const SizedBox.shrink()
                        : Text(
                            probe,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12, color: probe.startsWith('✅') ? T.success : probe.startsWith('❌') ? cs.error : cs.onSurfaceVariant),
                          ),
                  ),
                ]),
              ])),
              section('工作目录'),
              card(TextField(
                controller: cwd,
                style: const TextStyle(fontSize: 14),
                decoration: deco('服务器上的工作目录', hint: '/home/user/project', suffix: IconButton(
                  tooltip: '浏览目录',
                  icon: Icon(Icons.folder_open, size: 19, color: cs.tertiary),
                  onPressed: () async {
                    final picked = await Navigator.push<String>(context, MaterialPageRoute(builder: (_) => CwdPicker(settings: _tmp(), initial: cwd.text.trim())));
                    if (picked != null) cwd.text = picked;
                  },
                )),
              )),
              const SizedBox(height: 4),
              Center(child: Text('每台服务器独立保存令牌与工作目录', style: TextStyle(color: cs.onSurfaceVariant.withValues(alpha: 0.7), fontSize: 11))),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------- 通用资源列表页(MCP/Skill) ----------------

class _AssetListPage extends StatelessWidget {
  final Settings settings;
  final String title;
  final Future<List<(String, String)>> Function(Api api) fetch;
  const _AssetListPage({required this.settings, required this.title, required this.fetch});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: FutureBuilder<List<(String, String)>> (
        future: fetch(Api(settings)),
        builder: (_, snap) {
          if (snap.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
          if (snap.hasError) return Center(child: Padding(padding: const EdgeInsets.all(24), child: Text('加载失败:${snap.error}', style: TextStyle(color: cs.error, fontSize: 13), textAlign: TextAlign.center)));
          final items = snap.data ?? const [];
          if (items.isEmpty) return Center(child: Text('暂无$title配置', style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13)));
          return ListView.separated(
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemCount: items.length,
            separatorBuilder: (_, __) => Divider(height: 1, indent: 56, endIndent: 16, color: cs.outlineVariant.withValues(alpha: 0.5)),
            itemBuilder: (_, i) {
              final (name, desc) = items[i];
              final isSkill = title.contains('Skill');
              return ListTile(
                dense: true,
                leading: Icon(isSkill ? Icons.auto_awesome_outlined : Icons.extension_outlined, size: 22, color: isSkill ? cs.secondary : cs.primary),
                title: Text(name, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                subtitle: desc.isEmpty ? null : Text(desc, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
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

  @override
  void initState() {
    super.initState();
    _load(cur);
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
            tooltip: '根目录',
            icon: const Icon(Icons.home_outlined),
            onPressed: () => _load('/'),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(children: [
        // 面包屑:当前路径 + 返回上级
        Material(
          color: cs.surfaceContainerLow,
          child: InkWell(
            onTap: parent != null ? () => _load(parent!) : null,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
              child: Row(children: [
                Icon(parent != null ? Icons.arrow_upward : Icons.folder, size: 16, color: parent != null ? cs.primary : cs.onSurfaceVariant),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    cur,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: cs.onSurface, fontFeatures: [FontFeature.tabularFigures()]),
                  ),
                ),
                if (parent != null) Text('上一级', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
              ]),
            ),
          ),
        ),
        Expanded(
          child: err != null
              ? _placeholder(Icons.error_outline, '无法读取:$err')
              : dirs == null
                  ? const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
                  : dirs!.isEmpty
                      ? _placeholder(Icons.folder_off_outlined, '此目录下没有子目录\n可直接使用当前目录')
                      : ListView.builder(
                          itemCount: dirs!.length,
                          itemBuilder: (_, i) {
                            final d = dirs![i];
                            return ListTile(
                              dense: true,
                              leading: Icon(d.startsWith('.') ? Icons.folder_special_outlined : Icons.folder_outlined, size: 20, color: d.startsWith('.') ? cs.tertiary : cs.secondary),
                              title: Text(d, style: const TextStyle(fontSize: 14)),
                              trailing: const Icon(Icons.chevron_right, size: 18),
                              onTap: () => _load('$cur/${d}'.replaceAll('/+', '/')),
                            );
                          },
                        ),
        ),
      ]),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: FilledButton.icon(
            icon: const Icon(Icons.check),
            label: Text('使用此目录'),
            onPressed: () => Navigator.pop(context, cur),
          ),
        ),
      ),
    );
  }

  Widget _placeholder(IconData icon, String text) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 44, color: Theme.of(context).colorScheme.onSurfaceVariant),
            const SizedBox(height: 10),
            Text(text, textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurfaceVariant)),
            const SizedBox(height: 14),
            if (cur != '/')
              OutlinedButton(onPressed: () => _load('/'), child: const Text('回根目录')),
          ]),
        ),
      );
}
