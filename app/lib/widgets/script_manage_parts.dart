// 「管理」面板的纯渲染段:标题行 / 搜索框 / 空态 / 分组双列列表。
// 搜索词、分组计算与卡片(含二级菜单跳转)留在 script_manage_sheet.dart 的 _ManageSheetState;这里只收值与回调。
part of 'script_button.dart';

/// 标题行:「管理按钮」+ 数量提示;有按钮时右侧给「重新扫描」
class _ManageHeader extends StatelessWidget {
  final List<PbScript> all;
  final VoidCallback onRefresh;
  const _ManageHeader({required this.all, required this.onRefresh});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '管理按钮',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                Text(
                  all.isEmpty ? '还没有任何按钮' : '${all.length} 个 · 改 / 删交给 AI',
                  style: TextStyle(fontSize: T.fsMicro, color: p.thinking),
                ),
              ],
            ),
          ),
          if (all.isNotEmpty)
            IconButton(
              tooltip: '重新扫描',
              icon: const Icon(Icons.refresh_rounded, size: 20),
              onPressed: onRefresh,
            ),
        ],
      ),
    );
  }
}

/// 搜索框(按钮 ≥8 个才出,由父级决定)
class _ManageSearch extends StatelessWidget {
  final ValueChanged<String> onChanged;
  const _ManageSearch({required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
      child: TextField(
        onChanged: onChanged,
        style: const TextStyle(fontSize: T.fsBody),
        decoration: InputDecoration(
          isDense: true,
          prefixIcon: const Icon(Icons.search_rounded, size: 18),
          hintText: '搜索按钮…',
          hintStyle: TextStyle(fontSize: T.fsMicro, color: p.thinking),
          filled: true,
          fillColor: p.codeBg,
          contentPadding: const EdgeInsets.symmetric(vertical: 10),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(T.rInner),
            borderSide: BorderSide.none,
          ),
        ),
      ),
    );
  }
}

/// 空项目引导:「让 AI 按规范生成」;[onGenerate] 为 null(没有生成提示词)时禁用
class _ManageEmpty extends StatelessWidget {
  final VoidCallback? onGenerate;
  const _ManageEmpty({required this.onGenerate});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
      child: Column(
        children: [
          Icon(Icons.widgets_outlined, size: 32, color: p.thinking),
          const SizedBox(height: 8),
          Text('本项目还没有快捷按钮', style: const TextStyle(fontSize: T.fsBody)),
          const SizedBox(height: 12),
          FilledButton.tonalIcon(
            onPressed: onGenerate,
            icon: const Icon(Icons.auto_awesome_rounded, size: 16),
            label: const Text('让 AI 按规范生成'),
          ),
        ],
      ),
    );
  }
}

/// 分组双列列表:组头(整体只有一组时省,由 [showHeaders] 决定)/ 卡片 / 搜索无匹配提示。
/// 卡片由父级构建(点卡出操作菜单要页面 context)
class _ManageList extends StatelessWidget {
  final List<String> order;
  final Map<String, List<PbScript>> byGroup;
  final bool showHeaders;
  final String? emptyHint; // 搜索无匹配时的提示;null = 不显示
  final Widget Function(PbScript s) cardBuilder;
  const _ManageList({
    required this.order,
    required this.byGroup,
    required this.showHeaders,
    required this.emptyHint,
    required this.cardBuilder,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.only(bottom: 8),
      children: [
        for (final g in order) ...[
          if (showHeaders)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
              child: Text(
                g,
                style: TextStyle(
                  fontSize: T.fsMicro,
                  fontWeight: FontWeight.w700,
                  color: p.thinking,
                ),
              ),
            ),
          // 双列卡片:一屏看得下更多按钮(原型拍板 b);组头下方空 4 再排
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [for (final s in byGroup[g]!) cardBuilder(s)],
            ),
          ),
        ],
        if (emptyHint != null)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              emptyHint!,
              style: TextStyle(fontSize: T.fsMicro, color: p.thinking),
            ),
          ),
      ],
    );
  }
}
