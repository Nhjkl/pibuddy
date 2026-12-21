import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models.dart';
import '../tokens.dart';
import 'dialogs.dart';

/// 命令/输出显示截断阈值(字素簇),对齐 server DETAIL_MAX_CHARS;复制不受它影响
const int kToolDetailMaxChars = 20_000;

/// 工具行行头文本:title 空或等于工具名时只显工具名。bubbles_media 行头与底单标题共用
String toolHeadText(ToolItem t, String label) =>
    (t.title.isNotEmpty && t.title != label) ? '$label · ${t.title}' : label;

/// 工具的完整命令/参数:preview 优先,退到单行 title;都没有 = ''
String toolCommand(ToolItem t) => t.preview.isNotEmpty ? t.preview : t.title;

/// 打开工具详情底单。
/// [listenable] 传 ChatController:工具仍在跑时输出到了自动刷新(传 null = 快照)。
/// [imageBuilder] 按下标构建结果图缩略图(onTap 由调用方接到图集);null = 无图。
Future<void> showToolDetailSheet(
  BuildContext context, {
  required ToolItem tool,
  required String label,
  Listenable? listenable,
  Widget Function(int i)? imageBuilder,
}) => showSheet(
  context,
  maxH: 0.85,
  builder: (bc) {
    // builder 内每次新建实例:返回同一实例时 Flutter 会跳过子树重建,
    // 工具状态变化(listenable 通知)就不会反映到界面上
    if (listenable == null) {
      return _ToolDetailSheet(
        tool: tool,
        label: label,
        imageBuilder: imageBuilder,
      );
    }
    return ListenableBuilder(
      listenable: listenable,
      builder: (_, _) => _ToolDetailSheet(
        tool: tool,
        label: label,
        imageBuilder: imageBuilder,
      ),
    );
  },
);

/// 展开区末尾的入口行「查看详情 ›」,样式同 run_sheet 的 _DurEntry(最小热区 44×32)
class ToolDetailEntry extends StatelessWidget {
  const ToolDetailEntry({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Tooltip(
      message: '查看工具详情',
      child: Semantics(
        button: true,
        child: InkWell(
          borderRadius: BorderRadius.circular(T.rTiny),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 44, minHeight: 32),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 2, 0),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '查看详情',
                    style: TextStyle(
                      fontSize: T.fsLabel,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 1),
                  Icon(
                    Icons.chevron_right,
                    size: 16,
                    color: cs.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ToolDetailSheet extends StatelessWidget {
  const _ToolDetailSheet({
    required this.tool,
    required this.label,
    this.imageBuilder,
  });

  final ToolItem tool;
  final String label;
  final Widget Function(int i)? imageBuilder;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final cmd = toolCommand(tool);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                children: [
                  _header(context, cs),
                  if (cmd.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    _caption(context, '命令'),
                    const SizedBox(height: 6),
                    _CodeBox(text: cmd, copyLabel: '命令'),
                  ],
                  const SizedBox(height: 14),
                  _caption(context, '输出'),
                  const SizedBox(height: 6),
                  if (tool.imgs > 0 && imageBuilder != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (var i = 0; i < tool.imgs; i++) imageBuilder!(i),
                        ],
                      ),
                    ),
                  if (tool.result.trim().isEmpty)
                    Text(
                      tool.running ? '运行中,暂无输出' : '无输出',
                      style: TextStyle(
                        fontSize: T.fsMicro,
                        color: cs.onSurfaceVariant,
                      ),
                    )
                  else
                    _CodeBox(
                      text: tool.result,
                      color: tool.isError ? cs.error : null,
                      copyLabel: '输出',
                    ),
                ],
              ),
            ),
            const Divider(height: 1),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: _CopyBtn(
                        key: const Key('copy-cmd'),
                        text: cmd,
                        label: '复制命令',
                        enabled: cmd.isNotEmpty,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _CopyBtn(
                        key: const Key('copy-out'),
                        text: tool.result,
                        label: '复制输出',
                        enabled: tool.result.trim().isNotEmpty,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _header(BuildContext context, ColorScheme cs) {
    return Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 2),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  toolHeadText(tool, label),
                  style: TextStyle(
                    fontSize: T.fsBody,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  tool.running
                      ? '运行中…'
                      : tool.isError
                      ? '出错'
                      : '完成',
                  style: TextStyle(
                    fontSize: T.fsMicro,
                    color: (!tool.running && tool.isError)
                        ? cs.error
                        : cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '关闭',
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close_rounded),
            iconSize: 20,
          ),
        ],
      ),
    );
  }
}

/// 小节标题(命令 / 输出)
Widget _caption(BuildContext context, String text) => Text(
  text,
  style: TextStyle(
    fontSize: T.fsMicro,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.8,
    color: Theme.of(context).colorScheme.onSurfaceVariant,
  ),
);

/// 代码底盒:自动换行 + 可选中;超 [kToolDetailMaxChars] 字只显示前缀,盒下脚注说明(复制仍为全文)
class _CodeBox extends StatelessWidget {
  const _CodeBox({required this.text, required this.copyLabel, this.color});

  final String text;
  final String copyLabel;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final chars = text.characters;
    final truncated = chars.length > kToolDetailMaxChars;
    final shown = truncated ? chars.take(kToolDetailMaxChars).string : text;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: context.palette.codeBg,
            borderRadius: BorderRadius.circular(T.rInner),
          ),
          child: SelectableText(
            shown,
            style: TextStyle(
              fontSize: T.fsMicro,
              height: 1.5,
              color: color ?? cs.onSurface,
              fontFamily: 'monospace',
            ),
          ),
        ),
        if (truncated)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              '只显示前 $kToolDetailMaxChars 字 · 复制$copyLabel为全文',
              style: TextStyle(fontSize: T.fsMicro, color: cs.onSurfaceVariant),
            ),
          ),
      ],
    );
  }
}

/// 底部复制按钮:点后图标变勾 1.2s(与代码块复制同一套反馈,不弹 toast);复制的是全文
class _CopyBtn extends StatefulWidget {
  const _CopyBtn({
    super.key,
    required this.text,
    required this.label,
    this.enabled = true,
  });

  final String text;
  final String label;
  final bool enabled;

  @override
  State<_CopyBtn> createState() => _CopyBtnState();
}

class _CopyBtnState extends State<_CopyBtn> {
  bool _copied = false;
  Timer? _reset;

  @override
  void dispose() {
    _reset?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.text));
    if (!mounted) return;
    setState(() => _copied = true);
    _reset?.cancel();
    _reset = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return TextButton.icon(
      onPressed: widget.enabled ? _copy : null,
      icon: AnimatedSwitcher(
        duration: T.durFast,
        child: Icon(
          _copied ? Icons.check_rounded : Icons.content_copy_rounded,
          key: ValueKey(_copied),
          size: 16,
          color: _copied ? context.palette.success : cs.onSurfaceVariant,
        ),
      ),
      label: Text(widget.label),
    );
  }
}
