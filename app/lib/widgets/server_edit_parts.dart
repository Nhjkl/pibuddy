// 单台服务器编辑页的纯渲染段:连接信息(名称 / 地址 / 令牌 / 测试连接行)+ 默认工作目录栏。
// 四个 TextEditingController、令牌打码、内联错误、探测状态与 pop 结果留在 server_edit_page.dart 的 _ServerEditPageState;这里只收值与回调。
part of 'server_edit_page.dart';

/// 输入框装饰:相对外层 fillSubtle 卡片拉开一层独立表面对比(深色下沉、浅色纯白),
/// 左侧带紧凑图标槽,错误态走语义红描边。
InputDecoration _fieldDeco(
  BuildContext context,
  String label, {
  String? hint,
  IconData? icon,
  Widget? suffix,
  String? errorText,
}) {
  final cs = Theme.of(context).colorScheme;
  final p = context.palette;
  final fill = cs.brightness == Brightness.dark
      ? cs.surfaceContainerLow
      : cs.surfaceContainerLowest;
  final base = OutlineInputBorder(
    borderRadius: BorderRadius.circular(T.rInner),
    borderSide: BorderSide(color: p.stroke),
  );
  return InputDecoration(
    labelText: label,
    hintText: hint,
    errorText: errorText,
    errorMaxLines: 2,
    filled: true,
    fillColor: fill,
    isDense: true,
    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
    floatingLabelStyle: WidgetStateTextStyle.resolveWith((states) {
      final color = states.contains(WidgetState.error)
          ? p.dangerText
          : states.contains(WidgetState.focused)
          ? cs.primary
          : cs.onSurfaceVariant;
      return TextStyle(
        fontSize: T.fsLabel,
        fontWeight: FontWeight.w500,
        color: color,
      );
    }),
    prefixIcon: icon == null
        ? null
        : Icon(icon, size: 18, color: cs.onSurfaceVariant),
    prefixIconConstraints: const BoxConstraints(minWidth: 40, minHeight: 40),
    suffixIcon: suffix,
    border: base,
    enabledBorder: base,
    focusedBorder: base.copyWith(
      borderSide: BorderSide(color: cs.primary, width: 1.4),
    ),
    errorBorder: base.copyWith(borderSide: BorderSide(color: p.danger)),
    focusedErrorBorder: base.copyWith(
      borderSide: BorderSide(color: p.danger, width: 1.4),
    ),
  );
}

/// 输入框正文样式
TextStyle _fieldStyle(ColorScheme cs) =>
    TextStyle(fontSize: T.fsBody, height: 1.4, color: cs.onSurface);

/// 「连接信息」卡:名称 / 地址(内联报错)/ 令牌(可切明文)+ 底部测试连接状态行
class _ServerBasicFields extends StatelessWidget {
  final TextEditingController name;
  final TextEditingController url;
  final TextEditingController token;
  final bool obscure;
  final String? urlErr;
  final ValueChanged<String> onUrlChanged;
  final ValueChanged<String> onTokenChanged;
  final VoidCallback onToggleObscure;
  final _ProbeKind probeKind;
  final String probeMsg;
  final int probeMs;
  final VoidCallback onTest;

  const _ServerBasicFields({
    required this.name,
    required this.url,
    required this.token,
    required this.obscure,
    required this.urlErr,
    required this.onUrlChanged,
    required this.onTokenChanged,
    required this.onToggleObscure,
    required this.probeKind,
    required this.probeMsg,
    required this.probeMs,
    required this.onTest,
  });

  Widget _probeRow(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final testing = probeKind == _ProbeKind.testing;
    final ok = probeKind == _ProbeKind.ok;
    final fail = probeKind == _ProbeKind.fail;

    final icon = ok
        ? Icons.check_circle_outline_rounded
        : fail
        ? Icons.error_outline_rounded
        : Icons.wifi_tethering_rounded;
    final iconColor = ok
        ? p.success
        : fail
        ? p.danger
        : cs.primary;
    final title = testing
        ? '正在测试连接…'
        : ok
        ? '连接成功'
        : fail
        ? '连接失败'
        : '测试连接';
    final subtitle = testing
        ? '正在请求 /api/health'
        : ok
        ? '服务端响应正常'
        : fail
        ? probeMsg
        : '验证地址与令牌是否连通';
    final btnLabel = ok
        ? '重测'
        : fail
        ? '重试'
        : '测试';

    return InkWell(
      borderRadius: BorderRadius.circular(T.rInner),
      onTap: testing ? null : onTest,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
        child: Row(
          children: [
            settingsIconBox(context, icon, color: iconColor),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: T.fsBody,
                            height: 1.3,
                            fontWeight: FontWeight.w600,
                            color: fail ? p.dangerText : cs.onSurface,
                          ),
                        ),
                      ),
                      if (ok) ...[
                        const SizedBox(width: 8),
                        settingsStatusPill(
                          context,
                          '${probeMs}ms',
                          color: p.success,
                          bg: p.success.withValues(alpha: 0.14),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: fail ? 2 : 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: T.fsMicro,
                      height: 1.3,
                      color: fail ? p.dangerText : cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            if (testing)
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              FilledButton.tonal(
                onPressed: onTest,
                style: FilledButton.styleFrom(
                  backgroundColor: cs.primaryContainer,
                  foregroundColor: cs.onPrimaryContainer,
                  side: BorderSide(color: cs.primary.withValues(alpha: 0.22)),
                  minimumSize: const Size(0, 30),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  btnLabel,
                  style: const TextStyle(
                    fontSize: T.fsMicro,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final field = _fieldStyle(cs);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 10, 4, 12),
          child: Column(
            children: [
              TextField(
                controller: name,
                style: field,
                textInputAction: TextInputAction.next,
                decoration: _fieldDeco(
                  context,
                  '名称',
                  hint: '不填则自动使用主机名',
                  icon: Icons.label_outline_rounded,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: url,
                style: field,
                onChanged: onUrlChanged,
                keyboardType: TextInputType.url,
                autocorrect: false,
                textInputAction: TextInputAction.next,
                decoration: _fieldDeco(
                  context,
                  '服务器地址',
                  hint: 'http://192.168.1.5:8788',
                  icon: Icons.link_rounded,
                  errorText: urlErr,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: token,
                obscureText: obscure,
                autocorrect: false,
                enableSuggestions: false,
                style: field,
                onChanged: onTokenChanged,
                textInputAction: TextInputAction.next,
                decoration: _fieldDeco(
                  context,
                  '访问令牌 (Token)',
                  icon: Icons.key_outlined,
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
            ],
          ),
        ),
        settingsHairline(context, indent: 6),
        _probeRow(context),
      ],
    );
  }
}

/// 「默认工作目录」卡:手填路径(带清空按钮)+ 底部浏览服务器目录入口行
class _ServerCwdField extends StatelessWidget {
  final TextEditingController cwd;
  final VoidCallback onBrowse;
  const _ServerCwdField({required this.cwd, required this.onBrowse});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final field = _fieldStyle(cs);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 10, 4, 12),
          child: ValueListenableBuilder<TextEditingValue>(
            valueListenable: cwd,
            builder: (context, value, _) => TextField(
              controller: cwd,
              style: field,
              autocorrect: false,
              textInputAction: TextInputAction.done,
              decoration: _fieldDeco(
                context,
                '服务器上的工作目录',
                hint: '/home/user/project',
                icon: Icons.folder_outlined,
                suffix: value.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清空',
                        icon: Icon(
                          Icons.close_rounded,
                          size: 18,
                          color: cs.onSurfaceVariant,
                        ),
                        onPressed: cwd.clear,
                      ),
              ),
            ),
          ),
        ),
        settingsHairline(context, indent: 6),
        settingsEntryRow(
          context,
          icon: Icons.folder_open_rounded,
          color: cs.primary,
          title: '浏览服务器目录',
          subtitle: '按当前地址远程浏览并选择工作区',
          onTap: onBrowse,
        ),
      ],
    );
  }
}
