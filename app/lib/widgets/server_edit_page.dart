import 'package:flutter/material.dart';

import '../api.dart';
import 'cwd_picker.dart';
import '../error_log.dart';
import '../settings.dart';
import '../tokens.dart';
import '../util.dart';
import 'settings_atoms.dart';

part 'server_edit_parts.dart';

// ---------------- 单台服务器编辑页 ----------------

enum _ProbeKind { idle, testing, ok, fail }

/// 编辑/新增一台服务器:名称、地址、令牌、测试连接 + 默认工作目录。
/// profile 不可变:保存时 copyWith 出新对象经 pop 回传,由调用方 upsert。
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

  _ProbeKind _probeKind = _ProbeKind.idle;
  String _probeMsg = '';
  int _probeMs = 0;
  int _probeSeq = 0; // 丢弃编辑/退出后才返回的过期探测结果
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
    if (s.contains('Connection refused')) return '连接被拒绝：服务未启动或端口不对';
    if (s.contains('timed out') || s.contains('TimeoutException')) {
      return '连接超时：检查地址与网络（跨网段需服务端开放端口）';
    }
    if (s.contains('401') || s.contains('403')) return '令牌校验失败：检查 Token 是否一致';
    if (s.contains('404')) return '路径不对：确认这是 PiBuddy 服务端地址';
    return '无法连接：$s';
  }

  /// 用当前填写的地址/令牌即时拼一个临时配置:测试与目录浏览都指向它
  Settings _tmp() =>
      Settings(serverUrl: url.text.trim(), token: token.text.trim());

  /// 地址格式校验:非空 + http(s) 头 + host 可解析
  String? _validateUrl(String u) {
    if (u.isEmpty) return '请填写服务器地址';
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      return '地址需以 http:// 或 https:// 开头';
    }
    final host = Uri.tryParse(u)?.host ?? '';
    if (host.isEmpty) return '地址格式不完整：缺少主机名或端口';
    return null;
  }

  void _onUrlChanged(String _) {
    final resetProbe = _probeKind != _ProbeKind.idle;
    if (resetProbe) _probeSeq++;
    if (urlErr != null || resetProbe) {
      setState(() {
        urlErr = null;
        if (resetProbe) {
          _probeKind = _ProbeKind.idle;
          _probeMsg = '';
        }
      });
    }
  }

  void _onTokenChanged(String _) {
    if (_probeKind == _ProbeKind.idle) return;
    _probeSeq++;
    setState(() {
      _probeKind = _ProbeKind.idle;
      _probeMsg = '';
    });
  }

  Future<void> _test() async {
    if (_probeKind == _ProbeKind.testing) return;
    final err = _validateUrl(url.text.trim());
    if (err != null) {
      _probeSeq++;
      setState(() {
        urlErr = err;
        _probeKind = _ProbeKind.idle;
        _probeMsg = '';
      });
      return;
    }
    final seq = ++_probeSeq;
    final sw = Stopwatch()..start();
    setState(() {
      urlErr = null;
      _probeKind = _ProbeKind.testing;
      _probeMsg = '';
    });
    try {
      await Api(url.text.trim(), token.text.trim()).get('/api/health');
      if (!mounted || seq != _probeSeq) return;
      Haptics.light();
      setState(() {
        _probeKind = _ProbeKind.ok;
        _probeMs = sw.elapsedMilliseconds;
        _probeMsg = '';
      });
    } catch (e) {
      // 探测失败:展示友好原因,不影响保存
      if (!mounted || seq != _probeSeq) return;
      setState(() {
        _probeKind = _ProbeKind.fail;
        _probeMsg = _friendlyProbeError(e);
      });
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
    Haptics.light();
    Navigator.pop(
      context,
      widget.profile.copyWith(
        name: n,
        serverUrl: u,
        token: token.text.trim(),
        cwd: cwd.text.trim(),
      ),
    );
  }

  /// 浏览服务端目录:先校验地址再起目录选择器,选中即回填
  Future<void> _browseCwd() async {
    final err = _validateUrl(url.text.trim());
    if (err != null) {
      setState(() => urlErr = err);
      return;
    }
    if (urlErr != null) setState(() => urlErr = null);
    final picked = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => CwdPicker(settings: _tmp(), initial: cwd.text.trim()),
      ),
    );
    if (picked != null && mounted) cwd.text = picked;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.isNew ? '添加服务器' : '编辑服务器'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton(
              onPressed: _save,
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 34),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 6,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(T.rChip),
                ),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text(
                '保存',
                style: TextStyle(
                  fontSize: T.fsLabel,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
      body: Container(
        decoration: BoxDecoration(color: context.palette.bg),
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
            children: [
              settingsSection(context, '连接信息', first: true),
              settingsCard(
                context,
                _ServerBasicFields(
                  name: name,
                  url: url,
                  token: token,
                  obscure: obscure,
                  urlErr: urlErr,
                  onUrlChanged: _onUrlChanged,
                  onTokenChanged: _onTokenChanged,
                  onToggleObscure: () => setState(() => obscure = !obscure),
                  probeKind: _probeKind,
                  probeMsg: _probeMsg,
                  probeMs: _probeMs,
                  onTest: _test,
                ),
              ),
              settingsSection(context, '默认工作目录'),
              settingsCard(
                context,
                _ServerCwdField(cwd: cwd, onBrowse: _browseCwd),
              ),
              const SizedBox(height: 18),
              settingsFooter(context, '每台服务器独立保存令牌与工作目录 · 保存后立即生效'),
            ],
          ),
        ),
      ),
    );
  }
}
