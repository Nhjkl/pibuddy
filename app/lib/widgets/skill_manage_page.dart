import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../api.dart';
import '../settings.dart';
import '../skill_info.dart';
import '../skill_prefs.dart';
import '../skill_prompts.dart';
import '../tokens.dart';
import 'skill_create_sheet.dart';
import 'skill_detail_sheet.dart';

/// GET /api/skills 的整包:全量列表(含禁用项)+ 加载诊断 + 项目是否受信
class SkillCatalog {
  final List<SkillInfo> skills;
  final List<String> diagnostics;
  final bool trusted;
  final String cwd;
  const SkillCatalog({
    required this.skills,
    required this.diagnostics,
    required this.trusted,
    required this.cwd,
  });

  factory SkillCatalog.fromJson(Map<String, dynamic> r) => SkillCatalog(
    skills: [
      for (final s in (r['skills'] as List? ?? const []))
        if (s is Map) SkillInfo.fromJson(Map<String, dynamic>.from(s)),
    ],
    diagnostics: [
      for (final d in (r['diagnostics'] as List? ?? const []))
        if (d is Map) '${_tail(d['path'])}: ${d['message'] ?? d['error'] ?? ''}',
    ],
    trusted: r['trusted'] != false,
    cwd: r['cwd'] as String? ?? '',
  );

  // 诊断只留最后两段路径(<skill 目录>/SKILL.md),免得一行被绝对路径撑爆
  static String _tail(dynamic p) {
    final segs = '$p'.split('/');
    return segs.length > 2 ? segs.sublist(segs.length - 2).join('/') : '$p';
  }
}

/// 设置页「Skill 管理」:看得见(全量 + 详情)+ 管得住(全局 / 本项目两视图启停)。
/// 启停直接写服务端 Pi 原生 settings(与 `pi config` 同一套模式串),成功后服务端广播
/// skills_changed,/ 联想列表随之重拉;本页自己用响应刷新,不依赖 SSE 到达时序。
class SkillManagePage extends StatefulWidget {
  final Settings settings;
  final Api? api; // 测试注入;缺省按 settings 新建
  final void Function(String prompt)? onPrefill; // 「交给 AI」的落点:预填到聊天输入框
  final VoidCallback? onOpenPackages; // 包内 skill 详情里跳到「Pi 包管理」
  const SkillManagePage({
    super.key,
    required this.settings,
    this.api,
    this.onPrefill,
    this.onOpenPackages,
  });

  @override
  State<SkillManagePage> createState() => _SkillManagePageState();
}

class _SkillManagePageState extends State<SkillManagePage> {
  late final Api _api = widget.api ?? Api(widget.settings);
  late final SkillPrefs _prefs = SkillPrefs.instance;
  SkillCatalog? _cat;
  Object? _error;
  bool _loading = false;
  String _scope = 'user'; // user | project:两套 settings,各自独立的启停
  String _query = '';
  String? _busy; // 正在切换的 skill path:该行转圈,期间不接受第二次点击
  bool _trusting = false; // 「信任本项目」请求在途

  bool get _project => _scope == 'project';

  @override
  void initState() {
    super.initState();
    _prefs.addListener(_onPrefs);
    unawaited(_prefs.ensureLoaded());
    _reload();
  }

  @override
  void dispose() {
    _prefs.removeListener(_onPrefs);
    super.dispose();
  }

  void _onPrefs() {
    if (mounted) setState(() {});
  }

  /// [fresh] = true 绕过服务端 60s 缓存:AI 刚建好的 skill 要立刻可见
  Future<void> _reload({bool fresh = true}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      _adopt(await _api.get('/api/skills', {'cwd': widget.settings.cwd, if (fresh) 'fresh': '1'}));
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e;
          _loading = false;
        });
      }
    }
  }

  void _adopt(Map<String, dynamic> r) {
    if (!mounted) return;
    setState(() {
      _cat = SkillCatalog.fromJson(r);
      _loading = false;
      _error = null;
    });
  }

  /// 全局视图发 enabled;项目视图发三态 state(项目自己的 skill 只有 load/unload 两态)
  Future<void> _toggle(SkillInfo s, {bool? enabled, String? state}) async {
    if (_busy != null) return;
    setState(() => _busy = s.path);
    try {
      final r = await _api.post(
        '/api/skills/toggle?cwd=${Uri.encodeQueryComponent(widget.settings.cwd)}',
        {
          'path': s.path,
          'scope': _scope,
          'enabled': ?enabled,
          'state': ?state,
        },
      );
      if (mounted) {
        setState(() {
          _busy = null;
          _cat = SkillCatalog.fromJson(r);
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = null);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('切换失败:${_describe(e)}')));
    }
  }

  static String _describe(Object e) {
    if (e is ApiException) {
      try {
        final j = jsonDecode(e.body);
        if (j is Map && j['error'] is String) return j['error'] as String;
      } catch (_) {}
      return e.toString();
    }
    return '$e';
  }

  // ---- 分组与排序 ----

  bool _isOn(SkillInfo s) => _project ? s.enabled : s.inheritedEnabled;
  bool _inherited(SkillInfo s) => _project && s.scope != 'project'; // 项目视图里来自全局的项:三态
  bool _readOnly(SkillInfo s) => !_project && s.scope == 'project'; // 全局视图里项目自己的项:只能看

  List<SkillInfo> _pick(bool Function(SkillInfo) test) {
    final q = _query.trim().toLowerCase();
    final list = [
      for (final s in _cat?.skills ?? const <SkillInfo>[])
        if (test(s) &&
            (q.isEmpty ||
                s.name.toLowerCase().contains(q) ||
                s.description.toLowerCase().contains(q)))
          s,
    ];
    // 开着的在前,关掉的置灰沉底;组内按名
    list.sort((a, b) {
      final (onA, onB) = (_isOn(a), _isOn(b));
      if (onA != onB) return onA ? -1 : 1;
      return a.name.compareTo(b.name);
    });
    return list;
  }

  /// 新建:表单收 名称 / 用途 / 范围 → 提示词交给会话里的 AI 写 SKILL.md
  Future<void> _create() async {
    final prompt = await showSkillCreateSheet(
      context,
      cwd: widget.settings.cwd,
      trusted: _cat?.trusted ?? false,
      existing: [for (final s in _cat?.skills ?? const <SkillInfo>[]) s.name],
    );
    if (prompt == null || !mounted) return;
    handoffPrompt(context, widget.onPrefill, prompt);
  }

  @override
  Widget build(BuildContext context) {
    final cat = _cat;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Skill 管理'),
        actions: [
          IconButton(
            tooltip: '新建 skill',
            onPressed: _loading ? null : _create,
            icon: const Icon(Icons.add_rounded, size: 20),
          ),
          IconButton(
            tooltip: '刷新',
            onPressed: _loading ? null : _reload,
            icon: const Icon(Icons.refresh_rounded, size: 20),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _scopeBar(context),
            _searchBar(context),
            if (_project && cat != null && !cat.trusted) _trustHint(context),
            if (cat != null && cat.diagnostics.isNotEmpty)
              _diagBanner(context, cat.diagnostics),
            Expanded(child: _body(context)),
          ],
        ),
      ),
    );
  }

  Widget _body(BuildContext context) {
    final cat = _cat;
    if (cat == null) {
      if (_error != null) return _errorBox(context);
      return const Center(child: CircularProgressIndicator());
    }
    final project = _pick((s) => s.scope == 'project');
    final global = _pick((s) => s.scope != 'project' && s.origin != 'package');
    final pkgs = _pick((s) => s.scope != 'project' && s.origin == 'package');
    final groups = [
      if (_project) ('项目 · ${cat.cwd}', project),
      ('全局', global),
      ('来自包', pkgs),
      if (!_project) ('项目 · 只读', project),
    ];
    final q = _query.trim();
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      children: [
        for (final (title, items) in groups) _group(context, title, items),
        if (project.isEmpty && global.isEmpty && pkgs.isEmpty)
          _empty(context, q),
        const SizedBox(height: 8),
        _footNote(context, cat),
      ],
    );
  }

  Widget _scopeBar(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final name = widget.settings.cwd.split('/').where((x) => x.isNotEmpty).lastOrNull ?? '本项目';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'user', label: Text('全局')),
              ButtonSegment(value: 'project', label: Text('本项目')),
            ],
            selected: {_scope},
            showSelectedIcon: false,
            onSelectionChanged: (set) => setState(() => _scope = set.first),
          ),
          const SizedBox(height: 6),
          Text(
            _project
                ? '写入 $name/.pi/settings.json,只影响这个工作区;继承自全局的可单独覆盖'
                : '写入服务端 ~/.pi/agent/settings.json,对所有项目生效',
            style: TextStyle(fontSize: T.fsMicro, height: 1.4, color: cs.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _searchBar(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
      child: TextField(
        decoration: InputDecoration(
          hintText: '搜索名称或说明',
          prefixIcon: Icon(Icons.search_rounded, size: 18, color: cs.onSurfaceVariant),
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(T.rInner),
            borderSide: BorderSide.none,
          ),
          filled: true,
          fillColor: context.palette.fillSubtle,
        ),
        onChanged: (v) => setState(() => _query = v),
      ),
    );
  }

  /// 未信任横幅 + 「信任本项目」:服务端写 ~/.pi/agent/trust.json(与终端 pi 同一份决定),
  /// 之后项目 skill 与 .pi 下的 packages/扩展/MCP 才会加载;活会话由服务端顺手 reload
  Widget _trustHint(BuildContext context) {
    final color = context.palette.warn;
    final line = TextStyle(fontSize: T.fsMicro, height: 1.4, color: color);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      padding: const EdgeInsets.fromLTRB(10, 8, 6, 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(T.rInner),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(padding: const EdgeInsets.only(top: 2), child: Icon(Icons.shield_outlined, size: 16, color: color)),
          const SizedBox(width: 8),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                '这个工作区还没被 Pi 信任:项目级 skill 与 .pi 下的 packages、扩展、MCP 配置都不会加载。信任会记到 ~/.pi/agent/trust.json,与终端 pi 共用。',
                style: line,
              ),
            ),
          ),
          TextButton(
            onPressed: _trusting ? null : _trustProject,
            child: Text(_trusting ? '处理中' : '信任本项目'),
          ),
        ],
      ),
    );
  }

  Future<void> _trustProject() async {
    if (_trusting) return;
    setState(() => _trusting = true);
    try {
      final r = await _api.post('/api/skills/trust?cwd=${Uri.encodeQueryComponent(widget.settings.cwd)}', const {});
      if (mounted) {
        setState(() {
          _trusting = false;
          _cat = SkillCatalog.fromJson(r);
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _trusting = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('信任失败:${_describe(e)}')));
    }
  }

  Widget _diagBanner(BuildContext context, List<String> diags) {
    final color = context.palette.dangerText;
    final line = TextStyle(fontSize: T.fsMicro, height: 1.4, color: color);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      padding: const EdgeInsets.fromLTRB(10, 8, 6, 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(T.rInner),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.error_outline, size: 16, color: color),
              const SizedBox(width: 8),
              Expanded(child: Text('${diags.length} 个 skill 加载异常,已被忽略:', style: line)),
            ],
          ),
          // 每条都可交给 AI 修:多数是 frontmatter 缺 description / YAML 写坏
          for (final (i, d) in diags.indexed)
            Row(
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(left: 24, top: 4, bottom: 4),
                    child: Text(d, style: line),
                  ),
                ),
                TextButton.icon(
                  key: ValueKey('skill-fix-$i'),
                  onPressed: () => handoffPrompt(context, widget.onPrefill, skillFixPrompt(d)),
                  icon: const Icon(Icons.auto_fix_high_outlined, size: 14),
                  label: const Text('交给 AI 修'),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _group(BuildContext context, String title, List<SkillInfo> items) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 10, 4, 6),
          child: Text(
            '$title · ${items.length}',
            style: TextStyle(
              fontSize: T.fsMicro,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.8,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        for (final s in items)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: _SkillRow(
              skill: s,
              dimmed: !_isOn(s),
              pinned: _prefs.isPinned(s.name),
              trailing: _trailing(s),
              onTap: () => showSkillDetailSheet(
                context,
                _api,
                widget.settings.cwd,
                s,
                onPrefill: widget.onPrefill,
                onOpenPackages: widget.onOpenPackages,
                onChanged: () => _reload(),
                onDeleted: (trash) => ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                  SnackBar(content: Text('已移到 $trash')),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _trailing(SkillInfo s) {
    if (_busy == s.path) {
      return const SizedBox(
        width: 20,
        height: 20,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    if (_inherited(s)) {
      return _TriStateButton(
        state: s.projectState,
        enabled: s.inheritedEnabled, // 继承态下它到底开没开
        onChanged: (st) => _toggle(s, state: st),
      );
    }
    if (_readOnly(s)) {
      return Tooltip(
        message: '项目 skill 请切到「本项目」视图操作',
        child: Icon(Icons.lock_outline, size: 18, color: Theme.of(context).colorScheme.onSurfaceVariant),
      );
    }
    return Switch(
      value: _isOn(s),
      onChanged: (v) => _project
          ? _toggle(s, state: v ? 'load' : 'unload')
          : _toggle(s, enabled: v),
    );
  }

  Widget _empty(BuildContext context, String q) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 24),
      child: Column(
        children: [
          Icon(Icons.auto_awesome_outlined, size: 36, color: cs.onSurfaceVariant),
          const SizedBox(height: 12),
          Text(q.isEmpty ? '没有发现 skill' : '没有匹配「$q」的 skill', style: TextStyle(fontSize: T.fsBody, color: cs.onSurface)),
          if (q.isEmpty) ...[
            const SizedBox(height: 6),
            Text(
              '放在 ~/.pi/agent/skills、~/.agents/skills 或项目的 .pi/skills、.agents/skills 下的 SKILL.md 目录会被自动发现',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: T.fsLabel, height: 1.4, color: cs.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );
  }

  Widget _errorBox(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_off_outlined, size: 36, color: cs.onSurfaceVariant),
            const SizedBox(height: 12),
            Text('加载失败', style: TextStyle(fontSize: T.fsBody, color: cs.onSurface)),
            const SizedBox(height: 4),
            Text(_describe(_error!), maxLines: 4, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: TextStyle(color: cs.onSurfaceVariant, fontSize: T.fsLabel, height: 1.4)),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: _reload,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _footNote(BuildContext context, SkillCatalog cat) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Text(
        '开关直接写 Pi 的 settings.json(改前自动备份),与终端 pi config 互通 · ${cat.skills.length} 个',
        textAlign: TextAlign.center,
        style: TextStyle(color: cs.onSurfaceVariant.withValues(alpha: 0.7), fontSize: T.fsMicro, height: 1.4),
      ),
    );
  }
}

/// 一行:图标 + 名称/徽标 + 说明 + 右侧控件
class _SkillRow extends StatelessWidget {
  final SkillInfo skill;
  final bool dimmed;
  final bool pinned;
  final Widget trailing;
  final VoidCallback onTap;
  const _SkillRow({required this.skill, required this.dimmed, this.pinned = false, required this.trailing, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final s = skill;
    final color = s.valid ? cs.secondary : cs.error;
    return Opacity(
      opacity: dimmed ? 0.55 : 1,
      child: Material(
        color: context.palette.fillSubtle,
        borderRadius: BorderRadius.circular(T.rBubble),
        child: ListTile(
          onTap: onTap,
          contentPadding: const EdgeInsets.only(left: 12, right: 6),
          leading: CircleAvatar(
            radius: 17,
            backgroundColor: color.withValues(alpha: 0.13),
            child: Icon(s.valid ? Icons.bolt_outlined : Icons.broken_image_outlined, size: 17, color: color),
          ),
          title: Row(
            children: [
              Flexible(
                child: Text(
                  s.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14, height: 1.3, fontWeight: FontWeight.w600, color: cs.onSurface),
                ),
              ),
              if (pinned) ...[
                const SizedBox(width: 5),
                Icon(Icons.push_pin_rounded, size: 13, color: cs.primary),
              ],
              if (s.disableModelInvocation) ...[
                const SizedBox(width: 6),
                Icon(Icons.lock_outline, size: 13, color: cs.onSurfaceVariant),
              ],
              if (!s.valid) ...[
                const SizedBox(width: 6),
                _Badge('无效', cs.error),
              ],
              if (s.origin == 'package') ...[
                const SizedBox(width: 6),
                _Badge(_pkgName(s.package), cs.primary),
              ],
            ],
          ),
          subtitle: s.description.isEmpty
              ? null
              : Text(
                  s.description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: T.fsLabel, height: 1.35, color: cs.onSurfaceVariant),
                ),
          trailing: trailing,
        ),
      ),
    );
  }

  // npm:pi-tidy → pi-tidy;git:github.com/x/y → x/y;本地路径 → 末两段;都去掉 @版本
  static String _pkgName(String src) {
    var s = src.replaceFirst(RegExp(r'^(npm|git):'), '');
    if (s.contains('://')) s = s.substring(s.indexOf('://') + 3);
    final segs = s.split('/').where((x) => x.isNotEmpty).toList();
    final tail = segs.length > 2 ? segs.sublist(segs.length - 2) : segs;
    return tail.join('/').split('@').first;
  }
}

class _Badge extends StatelessWidget {
  final String text;
  final Color color;
  const _Badge(this.text, this.color);

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(T.rChip),
    ),
    child: Text(text, style: TextStyle(fontSize: T.fsMicro, height: 1.4, color: color)),
  );
}

/// 项目视图里继承自全局的 skill:三态(继承 / 此项目启用 / 此项目禁用)
class _TriStateButton extends StatelessWidget {
  final String state; // inherit | load | unload
  final bool enabled; // 继承态下的实际效果
  final ValueChanged<String> onChanged;
  const _TriStateButton({required this.state, required this.enabled, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final (icon, label, color) = switch (state) {
      'load' => (Icons.check_circle_outline, '已启用', cs.primary),
      'unload' => (Icons.block, '已禁用', cs.onSurfaceVariant),
      _ => (Icons.link_rounded, '继承 · ${enabled ? '开' : '关'}', cs.onSurfaceVariant),
    };
    return PopupMenuButton<String>(
      tooltip: '本项目里的加载方式',
      onSelected: onChanged,
      itemBuilder: (_) => [
        _item('inherit', '继承全局设置', Icons.link_rounded),
        _item('load', '本项目启用', Icons.check_circle_outline),
        _item('unload', '本项目禁用', Icons.block),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(T.rChip),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 4),
            Text(label, style: TextStyle(fontSize: T.fsMicro, color: color)),
            Icon(Icons.arrow_drop_down_rounded, size: 16, color: color),
          ],
        ),
      ),
    );
  }

  static PopupMenuItem<String> _item(String value, String label, IconData icon) =>
      PopupMenuItem<String>(value: value, child: Row(children: [Icon(icon, size: 16), const SizedBox(width: 8), Text(label)]));
}
