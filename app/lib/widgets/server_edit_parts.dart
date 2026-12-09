// 单台服务器编辑页的纯渲染段:基本信息(名称 / 地址 / 令牌 / 测试连接)+ 工作目录栏。
// 四个 TextEditingController、令牌打码、内联错误、探测状态与 pop 结果留在 server_edit_page.dart 的 _ServerEditPageState;这里只收值与回调。
part of 'settings_screen.dart';

/// 输入框装饰(编辑页各栏共用):紧凑排布,可带提示与右侧按钮
InputDecoration _fieldDeco(String label, {String? hint, Widget? suffix}) =>
    InputDecoration(
      labelText: label,
      hintText: hint,
      suffixIcon: suffix,
      isDense: true,
    );

/// 输入框正文样式
TextStyle _fieldStyle(ColorScheme cs) =>
    TextStyle(fontSize: T.fsBody, height: 1.4, color: cs.onSurface);

/// 「基本信息」卡:名称 / 地址(内联报错)/ 令牌(可切明文)+ 测试连接与探测结果
class _ServerBasicFields extends StatelessWidget {
  final TextEditingController name;
  final TextEditingController url;
  final TextEditingController token;
  final bool obscure; // 令牌是否打码
  final String? urlErr; // 地址内联错误;null = 无错
  final ValueChanged<String> onUrlChanged;
  final VoidCallback onToggleObscure;
  final VoidCallback onTest;
  final Widget probe; // 探测结果行(测试中 / 成功 / 失败原因)
  const _ServerBasicFields({
    required this.name,
    required this.url,
    required this.token,
    required this.obscure,
    required this.urlErr,
    required this.onUrlChanged,
    required this.onToggleObscure,
    required this.onTest,
    required this.probe,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final field = _fieldStyle(cs);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        children: [
          TextField(
            controller: name,
            style: field,
            decoration: _fieldDeco('名称', hint: '如:公司电脑 / 家里的 Pi'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: url,
            style: field,
            onChanged: onUrlChanged,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: _fieldDeco(
              '服务器地址',
              hint: 'http://192.168.1.5:8788',
            ).copyWith(errorText: urlErr, errorMaxLines: 2),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: token,
            obscureText: obscure,
            style: field,
            decoration: _fieldDeco(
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
                onPressed: onToggleObscure,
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
                onPressed: onTest,
                icon: const Icon(Icons.wifi_tethering_rounded, size: 17),
                label: const Text('测试连接'),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Align(alignment: Alignment.centerLeft, child: probe),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 「工作目录」栏:手填,或点右侧按钮浏览服务端目录后回填
class _ServerCwdField extends StatelessWidget {
  final TextEditingController cwd;
  final VoidCallback onBrowse;
  const _ServerCwdField({required this.cwd, required this.onBrowse});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final field = _fieldStyle(cs);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: TextField(
        controller: cwd,
        style: field,
        decoration: _fieldDeco(
          '服务器上的工作目录',
          hint: '/home/user/project',
          suffix: IconButton(
            tooltip: '浏览目录',
            icon: Icon(Icons.folder_open_rounded, size: 19, color: cs.primary),
            onPressed: onBrowse,
          ),
        ),
      ),
    );
  }
}
