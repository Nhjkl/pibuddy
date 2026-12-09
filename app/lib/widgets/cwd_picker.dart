part of 'settings_screen.dart';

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
  bool showHidden = false; // 隐藏目录默认折叠
  List<String> recents = []; // 最近使用过的工作目录

  @override
  void initState() {
    super.initState();
    _load(cur);
    _loadRecents();
  }

  Future<void> _loadRecents() async {
    final recents =
        await Store.instance.getStringList(K.recentCwds) ?? const [];
    if (mounted) setState(() => this.recents = recents);
  }

  /// 使用目录时回写最近记录(去重,最多 5 条)
  Future<void> _rememberRecent(String p) async {
    if (p.isEmpty || p == '/') return;
    final next = [p, ...recents.where((r) => r != p)];
    if (next.length > 5) next.removeRange(5, next.length);
    await Store.instance.setStringList(K.recentCwds, next);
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
                            onTap: () => _load('$cur/$d'.replaceAll('/+', '/')),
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
              // 最近使用:点击直接选用,省去重新导航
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
