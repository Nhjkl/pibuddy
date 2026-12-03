import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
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
  late final url = TextEditingController(text: widget.settings.serverUrl);
  late final token = TextEditingController(text: widget.settings.token);
  late final cwd = TextEditingController(text: widget.settings.cwd);
  String probe = '';
  bool obscure = true; // 令牌默认打码,可切换明文

  @override
  void dispose() {
    url.dispose();
    token.dispose();
    cwd.dispose();
    super.dispose();
  }

  Future<void> _test() async {
    setState(() => probe = '测试中…');
    final s = Settings(serverUrl: url.text.trim(), token: token.text.trim());
    try {
      await Api(s).get('/api/health');
      setState(() => probe = '✅ 连接成功');
    } catch (e) {
      setState(() => probe = '❌ $e');
    }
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
              section('服务器'),
              card(Column(children: [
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
                    final picked = await Navigator.push<String>(context, MaterialPageRoute(builder: (_) => CwdPicker(settings: widget.settings, initial: cwd.text.trim())));
                    if (picked != null) cwd.text = picked;
                  },
                )),
              )),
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
                  onPressed: () {
                    widget.settings
                      ..serverUrl = url.text.trim()
                      ..token = token.text.trim()
                      ..cwd = cwd.text.trim();
                    Navigator.pop(context);
                  },
                  icon: const Icon(Icons.check_rounded, size: 19),
                  label: const Text('保存', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                ),
              ),
              const SizedBox(height: 18),
              // 版本与更新(Android):server /api/version 扫 dl 目录自动推导
              if (!kIsWeb)
                card(
                  FutureBuilder(
                    future: Future.wait([PackageInfo.fromPlatform(), Api(widget.settings).get('/api/version').catchError((_) => <String, dynamic>{})]),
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
