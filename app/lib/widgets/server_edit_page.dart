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

  /// 浏览服务端目录:以当前填写的地址/令牌起目录选择器,选中即回填
  Future<void> _browseCwd() async {
    final picked = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => CwdPicker(settings: _tmp(), initial: cwd.text.trim()),
      ),
    );
    if (picked != null) cwd.text = picked;
  }

  @override
  Widget build(BuildContext context) {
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
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
            children: [
              _section(context, '基本信息', first: true),
              _card(
                context,
                _ServerBasicFields(
                  name: name,
                  url: url,
                  token: token,
                  obscure: obscure,
                  urlErr: urlErr,
                  onUrlChanged: (_) {
                    if (urlErr != null) setState(() => urlErr = null);
                  },
                  onToggleObscure: () => setState(() => obscure = !obscure),
                  onTest: _test,
                  probe: _probeView(context),
                ),
              ),
              _section(context, '工作目录'),
              _card(context, _ServerCwdField(cwd: cwd, onBrowse: _browseCwd)),
              const SizedBox(height: 18),
              _footer(context, '每台服务器独立保存令牌与工作目录'),
            ],
          ),
        ),
      ),
    );
  }
}
