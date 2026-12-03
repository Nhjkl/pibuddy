import 'package:flutter/material.dart';

import '../api.dart';
import '../models.dart';
import '../tokens.dart';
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
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        TextField(controller: url, decoration: const InputDecoration(labelText: '服务器地址', hintText: 'http://192.168.1.5:8788', border: OutlineInputBorder())),
        const SizedBox(height: 12),
        TextField(controller: token, decoration: const InputDecoration(labelText: '访问令牌 (Token)', border: OutlineInputBorder())),
        const SizedBox(height: 12),
        TextField(
          controller: cwd,
          decoration: InputDecoration(
            labelText: '服务器上的工作目录',
            hintText: '/home/user/project',
            border: const OutlineInputBorder(),
            suffixIcon: IconButton(
              tooltip: '浏览目录',
              icon: const Icon(Icons.folder_open),
              onPressed: () async {
                final picked = await Navigator.push<String>(context, MaterialPageRoute(builder: (_) => CwdPicker(settings: widget.settings, initial: cwd.text.trim())));
                if (picked != null) cwd.text = picked;
              },
            ),
          ),
        ),
        const SizedBox(height: 20),
        FilledButton(
          onPressed: () {
            widget.settings
              ..serverUrl = url.text.trim()
              ..token = token.text.trim()
              ..cwd = cwd.text.trim();
            Navigator.pop(context);
          },
          child: const Text('保存'),
        ),
        const SizedBox(height: 12),
        OutlinedButton(onPressed: _test, child: const Text('测试连接')),
        const SizedBox(height: 12),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            OutlinedButton(
              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const LogScreen())),
              child: const Text('错误日志'),
            ),
            OutlinedButton(
              onPressed: () => _openList(
                context,
                'MCP 服务器',
                (api) async {
                  final r = await api.get('/api/mcp');
                  return [for (final s in (r['servers'] ?? []) as List) (s['name'] as String, '${s['type']} · ${s['detail'] ?? ''}')];
                },
              ),
              child: const Text('MCP 列表'),
            ),
            OutlinedButton(
              onPressed: () => _openList(
                context,
                'Skills',
                (api) async {
                  final r = await api.get('/api/skills');
                  return [for (final s in (r['skills'] ?? []) as List) (s['name'] as String, s['desc'] as String? ?? '')];
                },
              ),
              child: const Text('Skill 列表'),
            ),
          ],
        ),
        if (probe.isNotEmpty)
          Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(probe, style: TextStyle(fontSize: 13, color: probe.startsWith('✅') ? T.success : probe.startsWith('❌') ? Theme.of(context).colorScheme.error : null))),
        Padding(
            padding: const EdgeInsets.only(top: 24),
            child: Text('服务端启动: pibuddy/server 目录运行 npm start', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 12))),
      ]),
    );
  }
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
