// part of package_manage_page.dart — 安装包底单:收来源 + 范围,校验通过才给「安装」
// 不在这里发请求:回传 (source, scope) 给管理页,统一走 _runInstall 的进度卡与结果横幅
part of 'package_manage_page.dart';

/// 来源分类,与服务端 packages.mjs 的 sourceKind 同口径(服务端是权威,这里只为提前拦住明显打错的输入)
String? packageSourceKind(String s) {
  s = s.trim();
  if (s.isEmpty) return null;
  if (RegExp(r'^npm:@?[A-Za-z0-9_./-]+(?:@[A-Za-z0-9_.^~*-]+)?$').hasMatch(s)) {
    return 'npm';
  }
  if (RegExp(r'^git:\S+$').hasMatch(s) || RegExp(r'^https?://\S+$').hasMatch(s)) {
    return 'git';
  }
  if (s.startsWith('/') || s.startsWith('~')) return 'local';
  return null;
}

/// 来源 → 短名(与服务端 packageName 同口径),只用于安装前查重提示
String packageShortName(String source) {
  var s = source.trim();
  if (s.startsWith('npm:')) {
    s = s.substring(4);
    final at = s.lastIndexOf('@');
    return at > 0 ? s.substring(0, at) : s;
  }
  final isGit = s.startsWith('git:') || s.contains('://');
  if (s.startsWith('git:')) s = s.substring(4);
  final scheme = s.indexOf('://');
  if (scheme >= 0) s = s.substring(scheme + 3);
  final hash = s.indexOf('#');
  if (hash >= 0) s = s.substring(0, hash);
  final at = s.lastIndexOf('@');
  if (at > s.lastIndexOf('/')) s = s.substring(0, at);
  if (s.endsWith('.git')) s = s.substring(0, s.length - 4);
  final segs = s
      .split('/')
      .where((x) => x.isNotEmpty && x != '.' && x != '..')
      .toList();
  if (segs.isEmpty) return s;
  return (isGit && segs.length > 2
          ? segs.sublist(segs.length - 2)
          : isGit
          ? segs
          : [segs.last])
      .join('/');
}

/// 安装请求:(source, scope)
typedef PackageInstallRequest = (String source, String scope);

class PackageInstallSheet extends StatefulWidget {
  /// 已配置的包,形如 'scope\x00name',用来在提交前提示重复
  final Set<String> existing;
  final String cwd;
  const PackageInstallSheet({
    super.key,
    required this.existing,
    required this.cwd,
  });

  @override
  State<PackageInstallSheet> createState() => _PackageInstallSheetState();
}

class _PackageInstallSheetState extends State<PackageInstallSheet> {
  final _ctl = TextEditingController();
  String _scope = 'user';

  @override
  void initState() {
    super.initState();
    _ctl.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  String? get _kind => packageSourceKind(_ctl.text);
  bool get _dup =>
      _kind != null &&
      widget.existing.contains('$_scope\x00${packageShortName(_ctl.text)}');
  bool get _canSubmit => _kind != null && !_dup;

  static const _kindLabel = {'npm': 'npm 包', 'git': 'git 仓库', 'local': '本地目录'};

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final kind = _kind;
    final hasText = _ctl.text.trim().isNotEmpty;
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      // 输入法弹起时底单跟着上移
      padding: EdgeInsets.fromLTRB(18, 4, 18, 20 + bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '安装 Pi 包',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: cs.onSurface,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '包是 skill / 插件 / 提示词的分发单位,装完在列表里统一管理。',
            style: TextStyle(
              fontSize: T.fsMicro,
              height: 1.4,
              color: cs.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('pkg-install-source'),
            controller: _ctl,
            autofocus: true,
            maxLines: 2,
            minLines: 1,
            style: TextStyle(
              fontSize: T.fsBody,
              fontFamily: 'monospace',
              color: cs.onSurface,
            ),
            decoration: InputDecoration(
              labelText: '来源',
              hintText: 'npm:pi-tidy  ·  git:github.com/x/y@v1  ·  /abs/path',
              helperText: hasText && kind != null
                  ? '${_kindLabel[kind]}${kind == 'local' ? '(目录需含 package.json)' : ''}'
                  : '与 pi install 的写法一致',
              helperStyle: TextStyle(color: cs.onSurfaceVariant),
              helperMaxLines: 2,
              errorText: hasText && kind == null
                  ? '格式不对:要 npm:<包名>[@版本]、git:<仓库地址>[@ref] 或本地目录绝对路径'
                  : _dup
                  ? '这个范围里已经配置过 ${packageShortName(_ctl.text)}'
                  : null,
            ),
            onSubmitted: (_) {
              if (_canSubmit) {
                Navigator.pop(context, (_ctl.text.trim(), _scope));
              }
            },
          ),
          const SizedBox(height: 12),
          SegmentedButton<String>(
            key: const ValueKey('pkg-install-scope'),
            segments: const [
              ButtonSegment(
                value: 'user',
                label: Text('全局'),
                tooltip: '~/.pi/agent/settings.json',
              ),
              ButtonSegment(
                value: 'project',
                label: Text('本项目'),
                tooltip: '.pi/settings.json,随项目走',
              ),
            ],
            selected: {_scope},
            onSelectionChanged: (s) => setState(() => _scope = s.first),
          ),
          const SizedBox(height: 6),
          Text(
            _scope == 'user'
                ? '写入 ~/.pi/agent/settings.json,所有项目可用'
                : '写入 ${widget.cwd}/.pi/settings.json,只对这个项目生效',
            style: TextStyle(
              fontSize: T.fsMicro,
              height: 1.4,
              color: cs.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 14),
          FilledButton.icon(
            key: const ValueKey('pkg-install-submit'),
            onPressed: _canSubmit
                ? () => Navigator.pop(context, (_ctl.text.trim(), _scope))
                : null,
            icon: const Icon(Icons.download_rounded, size: 18),
            label: const Text('安装'),
          ),
        ],
      ),
    );
  }
}

extension _PackageInstallOpener on _PackageManagePageState {
  Future<void> _openInstallSheet() async {
    final existing = {
      for (final p in _cat?.packages ?? const <PiPackage>[])
        '${p.scope}\x00${p.name}',
    };
    final req = await showModalBottomSheet<PackageInstallRequest>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (_) =>
          PackageInstallSheet(existing: existing, cwd: widget.settings.cwd),
    );
    if (req == null || !mounted) return;
    _runInstall(req.$1, req.$2);
  }
}
