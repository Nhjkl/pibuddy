import 'dart:async';

import 'package:flutter/material.dart';

import '../chat_controller.dart';
import '../skill_prefs.dart';
import '../tokens.dart';
import '../util.dart';

/// 输入框 / skill 联想面板:输入以 / 开头且未选 skill 时出现。
/// 列内嵌在输入卡正上方(与卡同宽同缘),键盘顶起由外层 Column 天然处理;
/// 点选后装载输入卡里的 tag,焦点不离开输入框(软键盘不收起)。
class SkillSuggestPanel extends StatefulWidget {
  final ChatController c;
  const SkillSuggestPanel(this.c, {super.key});

  @override
  State<SkillSuggestPanel> createState() => _SkillSuggestPanelState();
}

class _SkillSuggestPanelState extends State<SkillSuggestPanel> {
  late final SkillPrefs _prefs = SkillPrefs.instance;

  @override
  void initState() {
    super.initState();
    widget.c.input.addListener(_onChange);
    widget.c.addListener(_onChange);
    _prefs.addListener(_onChange);
    unawaited(_prefs.ensureLoaded());
    // 首次出现拉列表(60s TTL,重复出现走缓存;cwd 变化靠 TTL 过期刷新)
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => widget.c.ensureSkills(),
    );
  }

  @override
  void dispose() {
    widget.c.input.removeListener(_onChange);
    widget.c.removeListener(_onChange);
    _prefs.removeListener(_onChange);
    super.dispose();
  }

  void _onChange() {
    if (!mounted) return;
    setState(() {});
    // 面板可显时做 TTL 检查(ensureSkills 自守卫:60s 内/拉取中直接返回):
    // 面板常驻树上,initState 只触发一次,TTL 刷新靠这里捡起
    if (widget.c.selectedSkill == null && widget.c.input.text.startsWith('/')) {
      widget.c.ensureSkills();
    }
  }

  bool get _visible {
    final c = widget.c;
    // 已选 skill 后 / 只是普通文本,面板不出现(避免和参数输入打架)
    return c.selectedSkill == null &&
        c.input.text.startsWith('/') &&
        (c.skills.isNotEmpty || c.skillsLoading);
  }

  /// '/' 后的首个 token 作为查询词(输入 '/tok publish' 也按 'tok' 匹配命令)
  String get _query {
    final t = widget.c.input.text;
    if (!t.startsWith('/')) return '';
    return t.substring(1).split(RegExp(r'\s')).first;
  }

  List<SkillInfo> get _filtered {
    final q = _query.toLowerCase();
    final hits = widget.c.skills
        .where(
          (s) =>
              s.name.toLowerCase().contains(q) ||
              s.description.toLowerCase().contains(q),
        )
        .toList();
    // 前缀匹配优先,同匹配度内:置顶 → 最近用过(30 天内) → 名称字典序
    hits.sort((a, b) => _prefs.compareForPanel(a, b, q));
    return hits;
  }

  void _togglePin(SkillInfo s) {
    Haptics.light();
    unawaited(_prefs.togglePin(s.name));
  }

  void _pick(SkillInfo s) {
    final c = widget.c;
    // 只剥掉 '/查询词' 这个 token,保留已输入的其余文本(参数草稿不丢)
    final rest = c.input.text.replaceFirst(RegExp(r'^/\S*\s?'), '');
    c.input.text = rest;
    c.input.selection = TextSelection.collapsed(offset: rest.length);
    c.selectSkill(s);
    // 不 requestFocus 别处:焦点仍在输入框,软键盘不收起——本功能最重要的手感指标
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final pal = context.palette;
    final show = _visible;
    final filtered = show ? _filtered : const <SkillInfo>[];
    final loading = widget.c.skillsLoading && widget.c.skills.isEmpty;
    // 无匹配整面板隐藏(静默退回纯文本发送),不做「无结果」行
    final hasRows = filtered.isNotEmpty || loading;
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 150),
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: SlideTransition(
          position: Tween(
            begin: const Offset(0, .08),
            end: Offset.zero,
          ).animate(anim),
          child: child,
        ),
      ),
      child: !show || !hasRows
          ? const SizedBox(key: ValueKey('empty'), width: double.infinity)
          : Container(
              key: ValueKey(loading ? 'skeleton' : 'rows'),
              margin: const EdgeInsets.only(bottom: 4),
              padding: const EdgeInsets.symmetric(vertical: 4),
              constraints: const BoxConstraints(maxHeight: 264), // ≈6 项,超出可滚
              decoration: BoxDecoration(
                color: cs.brightness == Brightness.dark
                    ? cs.surfaceContainerLow.withValues(alpha: 0.96)
                    : cs.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(T.rCard),
                border: Border.all(color: pal.hairline),
                boxShadow: pal.shadowLift,
              ),
              child: loading
                  ? _skeleton(cs)
                  : ListView.builder(
                      padding: EdgeInsets.zero,
                      shrinkWrap: true,
                      itemCount: filtered.length,
                      itemBuilder: (_, i) => _row(filtered[i], cs),
                    ),
            ),
    );
  }

  Widget _row(SkillInfo s, ColorScheme cs) {
    final desc = s.description;
    final pinned = _prefs.isPinned(s.name);
    final recent = !pinned && _prefs.isRecent(s.name);
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: () => _pick(s),
        onLongPress: () => _togglePin(s),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Row(
            children: [
              Icon(Icons.bolt_outlined, size: 18, color: cs.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            s.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: T.fsBody,
                              height: 1.25,
                              fontWeight: FontWeight.w600,
                              color: cs.onSurface,
                            ),
                          ),
                        ),
                        if (pinned) ...[
                          const SizedBox(width: 5),
                          Icon(
                            Icons.push_pin_rounded,
                            size: 12,
                            color: cs.primary,
                          ),
                        ],
                        if (s.disableModelInvocation) ...[
                          const SizedBox(width: 5),
                          Icon(
                            Icons.lock_outline,
                            size: 12,
                            color: cs.onSurfaceVariant,
                          ), // 仅命令触发,面板是唯一入口
                        ],
                        const SizedBox(width: 6),
                        _sourceBadge(s, cs),
                        if (recent) ...[
                          const SizedBox(width: 5),
                          Text(
                            '最近',
                            style: TextStyle(
                              fontSize: T.fsMicro,
                              height: 1.2,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (desc.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Text(
                          desc,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: T.fsLabel,
                            height: 1.3,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 来源徽章:项目级用 folder_open(与工作区 chip 同图标),全局纯文字弱化
  Widget _sourceBadge(SkillInfo s, ColorScheme cs) {
    final isProject = s.isProject; // 口径统一:scope 与 source 任一为 project 即项目
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(T.rChip),
        border: Border.all(color: context.palette.hairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isProject) ...[
            Icon(Icons.folder_open, size: 10, color: cs.onSurfaceVariant),
            const SizedBox(width: 3),
          ],
          Text(
            isProject ? '项目' : '全局',
            style: TextStyle(
              fontSize: T.fsMicro,
              height: 1.2,
              color: cs.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _skeleton(ColorScheme cs) {
    Widget bar({double? w, bool expand = false}) {
      final b = Container(
        width: w,
        height: 11,
        decoration: BoxDecoration(
          color: cs.onSurfaceVariant.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(6),
        ),
      );
      return expand ? Expanded(child: b) : b;
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < 3; i++)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Icon(
                  Icons.bolt_outlined,
                  size: 18,
                  color: cs.onSurfaceVariant.withValues(alpha: 0.25),
                ),
                const SizedBox(width: 10),
                bar(w: 96 + i * 24),
                const SizedBox(width: 8),
                bar(expand: true),
              ],
            ),
          ),
      ],
    );
  }
}
