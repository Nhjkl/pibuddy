part of 'settings_screen.dart';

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
  String? urlErr; // 内联字段错误:不用 SnackBar 派错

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
