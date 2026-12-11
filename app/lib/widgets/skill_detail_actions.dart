part of 'skill_detail_sheet.dart';

/// 详情底单的动作区:仅命令触发开关(原子改 frontmatter)/ 让 AI 修改 / 删除。
/// 包内 skill 只能给提示:改内容靠升级包,禁用用列表里的开关,卸载用 pi remove。
extension on _SkillDetailSheetState {
  Widget _actions(BuildContext context) {
    final s = widget.skill;
    final cs = Theme.of(context).colorScheme;
    if (s.origin == 'package') return _packageHint(context, s);
    final label = TextStyle(fontSize: T.fsLabel, color: cs.onSurface);
    final sub = TextStyle(fontSize: T.fsMicro, height: 1.4, color: cs.onSurfaceVariant);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          key: const ValueKey('skill-invocation-switch'),
          contentPadding: EdgeInsets.zero,
          title: Text('仅命令触发', style: label),
          subtitle: Text('关掉自动匹配,只能 /skill:${s.name} 调用', style: sub),
          value: _lock,
          onChanged: _busy ? null : (v) => _setLock(v),
        ),
        ListTile(
          key: const ValueKey('skill-edit-tile'),
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.edit_outlined, size: 20, color: cs.onSurfaceVariant),
          title: Text('让 AI 修改', style: label),
          subtitle: Text('说清要改什么,预填到输入框交给当前会话', style: sub),
          trailing: Icon(_editing ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 20, color: cs.onSurfaceVariant),
          onTap: () => _refresh(() => _editing = !_editing),
        ),
        if (_editing)
          Padding(
            padding: const EdgeInsets.only(left: 44, bottom: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  key: const ValueKey('skill-edit-request'),
                  controller: _req,
                  minLines: 2,
                  maxLines: 4,
                  onChanged: (_) => _refresh(() {}), // 提交按钮按内容有无启用
                  decoration: const InputDecoration(
                    hintText: '比如:加一条「处理前先备份」的约束',
                    alignLabelWithHint: true,
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => _refresh(() => _editing = false),
                      child: const Text('取消'),
                    ),
                    const SizedBox(width: 4),
                    FilledButton(
                      key: const ValueKey('skill-edit-submit'),
                      onPressed: _req.text.trim().isEmpty
                          ? null
                          : () {
                              final prompt = skillEditPrompt(name: s.name, path: s.path, request: _req.text.trim());
                              handoffPrompt(context, widget.onPrefill, prompt);
                            },
                      child: const Text('交给 AI'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ListTile(
          key: const ValueKey('skill-delete-tile'),
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.delete_outline_rounded, size: 20, color: context.palette.dangerText),
          title: Text('删除', style: label.copyWith(color: context.palette.dangerText)),
          subtitle: Text('整个目录移到 ~/.pi/agent/skills-trash,可手动恢复', style: sub),
          onTap: _busy ? null : () => _confirmDelete(context, s),
        ),
      ],
    );
  }

  Widget _packageHint(BuildContext context, SkillInfo s) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: context.palette.fillSubtle, borderRadius: BorderRadius.circular(T.rInner)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(Icons.inventory_2_outlined, size: 16, color: cs.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '来自包 ${s.package}:改内容请升级包;不想用就用列表里的开关;pi remove 可卸载整个包。',
              style: TextStyle(fontSize: T.fsMicro, height: 1.4, color: cs.onSurfaceVariant),
            ),
          ),
          if (widget.onOpenPackages != null) ...[
            const SizedBox(width: 6),
            TextButton(
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              onPressed: () {
                Navigator.pop(context);
                widget.onOpenPackages!();
              },
              child: const Text('管理包'),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _setLock(bool v) async {
    final s = widget.skill;
    _refresh(() => _busy = true);
    try {
      await widget.api.post('/api/skill/invocation?cwd=${Uri.encodeQueryComponent(widget.cwd)}', {
        'path': s.path,
        'disable': v,
      });
      if (!mounted) return;
      _refresh(() {
        _lock = v;
        _busy = false;
      });
      widget.onChanged?.call();
    } catch (e) {
      if (!mounted) return;
      _refresh(() => _busy = false);
      _toast(context, '设置失败:$e');
    }
  }
  Future<void> _confirmDelete(BuildContext context, SkillInfo s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除 skill「${s.name}」?'),
        content: Text(
          s.path.endsWith('/SKILL.md')
              ? '目录 ${s.path.substring(0, s.path.length - '/SKILL.md'.length)} 会移到 ~/.pi/agent/skills-trash/<名字>-<时间>,其它 skill 不受影响;想找回手动移回即可。'
              : '文件 ${s.path} 会移到 ~/.pi/agent/skills-trash。',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          TextButton(
            key: const ValueKey('skill-delete-confirm'),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('删除', style: TextStyle(color: context.palette.dangerText)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _delete(s);
  }

  Future<void> _delete(SkillInfo s) async {
    _refresh(() => _busy = true);
    try {
      final r = await widget.api.delete(
        '/api/skill?cwd=${Uri.encodeQueryComponent(widget.cwd)}&path=${Uri.encodeQueryComponent(s.path)}',
      );
      if (!mounted) return;
      widget.onChanged?.call();
      final trash = r['trash'];
      Navigator.pop(context); // 关底单(回到列表,列表已重拉)
      if (trash is String) widget.onDeleted?.call(trash);
    } catch (e) {
      if (!mounted) return;
      _refresh(() => _busy = false);
      _toast(context, '删除失败:$e');
    }
  }

  void _toast(BuildContext context, String msg) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(msg)));
  }
}
