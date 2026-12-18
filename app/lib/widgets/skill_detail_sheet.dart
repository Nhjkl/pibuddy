import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../skill_info.dart';
import '../skill_prefs.dart';
import '../tokens.dart';
import '../util.dart';

/// skill 详情底单(只读):说明全文 / 路径 / 触发方式 / 文件清单 / SKILL.md 正文 + 置顶快捷开关。
Future<void> showSkillDetailSheet(
  BuildContext context,
  Api api,
  String cwd,
  SkillInfo s,
) => showModalBottomSheet(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  builder: (_) => SkillDetailSheet(api: api, cwd: cwd, skill: s),
);

class SkillDetailSheet extends StatefulWidget {
  final Api api;
  final String cwd;
  final SkillInfo skill;
  const SkillDetailSheet({
    super.key,
    required this.api,
    required this.cwd,
    required this.skill,
  });

  @override
  State<SkillDetailSheet> createState() => _SkillDetailSheetState();
}

class _SkillDetailSheetState extends State<SkillDetailSheet> {
  late final SkillPrefs _prefs = SkillPrefs.instance;
  Map<String, dynamic>?
  _detail; // GET /api/skill:body / files / mtime / truncated
  Object? _error;

  @override
  void initState() {
    super.initState();
    _prefs.addListener(_onPrefs);
    unawaited(_prefs.ensureLoaded());
    _load();
  }

  @override
  void dispose() {
    _prefs.removeListener(_onPrefs);
    super.dispose();
  }

  void _onPrefs() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final r = await widget.api.get('/api/skill', {
        'cwd': widget.cwd,
        'path': widget.skill.path,
      });
      if (mounted) setState(() => _detail = r);
    } catch (e) {
      // 详情拉不到:错误态可重试,列表数据不受影响
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.skill;
    final d = _detail;
    final body = d?['body'] as String? ?? '';
    final files = [
      for (final f in (d?['files'] as List? ?? const []))
        if (f is Map) (f['rel'] as String? ?? '', f['size'] as int? ?? 0),
    ];
    final mtime = DateTime.tryParse('${d?['mtime'] ?? ''}');
    final lastUsed = _prefs.lastUsed(s.name);
    final pinned = _prefs.isPinned(s.name);
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.85,
      ),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        children: [
          _buildHeader(context, s, pinned),
          if (s.description.isNotEmpty) ...[
            const SizedBox(height: 12),
            _descriptionText(context, s),
          ],
          const SizedBox(height: 14),
          _meta(context, '路径', SelectableText(s.path, style: _mono(context))),
          if (mtime != null)
            _meta(
              context,
              '修改',
              Text(
                '${relTime(d!['mtime'] as String)} · ${_ymd(mtime)}',
                style: _plain(context),
              ),
            ),
          if (lastUsed != null)
            _meta(
              context,
              '上次用',
              Text(
                '${relTime(lastUsed.toIso8601String())} · ${_ymd(lastUsed)}',
                style: _plain(context),
              ),
            ),
          if (d != null && d['truncated'] == true)
            _meta(
              context,
              '提示',
              Text('正文过长,只显示前 ${body.length} 个字符', style: _plain(context)),
            ),
          if (_error != null) _meta(context, '正文', _loadErrorRow(context)),
          if (files.isNotEmpty) _buildFiles(context, files),
          if (body.isNotEmpty) _buildBody(context, body),
        ],
      ),
    );
  }

  /// 头行:头像 + 名称/归属小字 + 置顶按钮 + 关闭
  Widget _buildHeader(BuildContext context, SkillInfo s, bool pinned) {
    return Row(
      children: [
        _avatar(context, s),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                s.name,
                style: TextStyle(
                  fontSize: T.fsBody,
                  fontWeight: FontWeight.w700,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                [
                  s.isProject ? '项目' : '全局',
                  if (s.origin == 'package') '来自包 ${s.package}',
                  if (pinned) '已置顶',
                  s.disableModelInvocation ? '仅命令触发' : '模型可自动匹配',
                  if (!s.valid) '加载失败',
                ].join(' · '),
                style: TextStyle(
                  fontSize: T.fsMicro,
                  height: 1.4,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        IconButton(
          key: const ValueKey('skill-pin-button'),
          tooltip: pinned ? '取消置顶' : '置顶到 / 面板',
          onPressed: () {
            Haptics.light();
            unawaited(_prefs.togglePin(s.name));
          },
          icon: Icon(
            pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
            size: 19,
            color: pinned
                ? Theme.of(context).colorScheme.primary
                : Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        IconButton(
          tooltip: '关闭',
          onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.close_rounded, size: 20),
        ),
      ],
    );
  }

  Widget _descriptionText(BuildContext context, SkillInfo s) {
    return Text(
      s.description,
      style: TextStyle(
        fontSize: T.fsBody,
        height: 1.5,
        color: Theme.of(context).colorScheme.onSurface,
      ),
    );
  }

  Widget _loadErrorRow(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            '加载失败',
            style: TextStyle(
              fontSize: T.fsLabel,
              color: Theme.of(context).colorScheme.error,
            ),
          ),
        ),
        TextButton(onPressed: _load, child: const Text('重试')),
      ],
    );
  }

  /// 文件列表:相对路径 + 字节数,每行一条
  Widget _buildFiles(BuildContext context, List<(String, int)> files) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 14),
        _caption(context, '文件 · ${files.length}'),
        const SizedBox(height: 4),
        for (final (rel, size) in files)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              children: [
                Icon(
                  Icons.insert_drive_file_outlined,
                  size: 14,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Expanded(child: Text(rel, style: _mono(context))),
                Text(
                  fmtBytes(size),
                  style: TextStyle(
                    fontSize: T.fsMicro,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildBody(BuildContext context, String body) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 14),
        _caption(context, 'SKILL.md 正文'),
        const SizedBox(height: 6),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: context.palette.codeBg,
            borderRadius: BorderRadius.circular(T.rInner),
          ),
          child: SelectableText(
            body,
            style: _mono(context).copyWith(height: 1.5),
          ),
        ),
      ],
    );
  }

  static String _ymd(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')} ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  Widget _avatar(BuildContext context, SkillInfo s) {
    final cs = Theme.of(context).colorScheme;
    final color = s.valid ? cs.secondary : cs.error;
    return CircleAvatar(
      radius: 18,
      backgroundColor: color.withValues(alpha: 0.13),
      child: Icon(
        s.valid ? Icons.bolt_outlined : Icons.broken_image_outlined,
        size: 18,
        color: color,
      ),
    );
  }

  TextStyle _mono(BuildContext context) => TextStyle(
    fontSize: T.fsMicro,
    height: 1.4,
    color: Theme.of(context).colorScheme.onSurface,
    fontFamily: 'monospace',
  );
  TextStyle _plain(BuildContext context) => TextStyle(
    fontSize: T.fsLabel,
    height: 1.4,
    color: Theme.of(context).colorScheme.onSurfaceVariant,
  );

  Widget _caption(BuildContext context, String t) => Text(
    t,
    style: TextStyle(
      fontSize: T.fsMicro,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.8,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    ),
  );

  // 两列:标签固定宽,值占满;值过长自动换行
  Widget _meta(BuildContext context, String label, Widget value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 44,
          child: Text(
            label,
            style: TextStyle(
              fontSize: T.fsLabel,
              height: 1.4,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Expanded(child: value),
      ],
    ),
  );
}
