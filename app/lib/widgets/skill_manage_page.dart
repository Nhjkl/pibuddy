import 'dart:async';

import 'package:flutter/material.dart' hide Badge;

import '../api.dart';
import '../load_gate.dart';
import '../models.dart' show packageShortName;
import '../settings.dart';
import '../skill_info.dart';
import '../skill_prefs.dart';
import '../skill_prompts.dart';
import '../tokens.dart';
import '../util.dart';
import 'manage_common.dart';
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
        if (d is Map)
          '${_tail(d['path'])}: ${d['message'] ?? d['error'] ?? ''}',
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
  const SkillManagePage({
    super.key,
    required this.settings,
    this.api,
    this.onPrefill,
  });

  @override
  State<SkillManagePage> createState() => _SkillManagePageState();
}

class _SkillManagePageState extends State<SkillManagePage> {
  late final Api _api =
      widget.api ?? Api(widget.settings.serverUrl, widget.settings.token);
  late final SkillPrefs _prefs = SkillPrefs.instance;
  SkillCatalog? _cat;
  Object? _error;
  bool _loading = false;
  String _scope = 'user'; // user | project:两套 settings,各自独立的启停
  String _query = '';
  String? _busy; // 正在切换的 skill path:该行转圈,期间不接受第二次点击
  bool _trusting = false; // 「信任本项目」请求在途
  final _gate = LoadGate(); // 列表 GET 的代际:过期响应晚到不落状态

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
    final g = _gate.begin();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await _api.get('/api/skills', {
        'cwd': widget.settings.cwd,
        if (fresh) 'fresh': '1',
      });
      if (!_gate.isCurrent(g)) return; // 过期响应:丢弃,不写状态也不报错
      _adopt(r);
    } catch (e) {
      if (!mounted || !_gate.isCurrent(g)) return; // 过期错误同样丢弃(_loading 归最新一轮所有)
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  void _adopt(Map<String, dynamic> r) {
    if (!mounted) return;
    // POST 结果(toggle/trust)从另一条路进来,比在途 GET 新:先作废之,旧 GET 晚到才不会覆盖回去
    _gate.invalidate();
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
        {'path': s.path, 'scope': _scope, 'enabled': ?enabled, 'state': ?state},
      );
      if (mounted) {
        setState(() => _busy = null);
        _adopt(r);
      }
    } catch (e) {
      // 失败保持原开关状态,toast 报错可重试
      if (!mounted) return;
      setState(() => _busy = null);
      toast(context, '切换失败:${describeApiError(e)}', error: true, small: true);
    }
  }

  // ---- 分组与排序 ----

  bool _isOn(SkillInfo s) => _project ? s.enabled : s.inheritedEnabled;
  bool _inherited(SkillInfo s) => _project && !s.isProject; // 项目视图里来自全局的项:三态
  // 只锁项目独有的项:被项目数组以路径引进的全局项(inheritedGlobal)不锁,放回全局组后照常切换
  bool _readOnly(SkillInfo s) => !_project && s.isProject && !s.inheritedGlobal;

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

  @override
  Widget build(BuildContext context) {
    final cat = _cat;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Skill 管理'),
        actions: [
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
            ScopeBar(
              scope: _scope,
              onChanged: (s) => setState(() => _scope = s),
            ),
            _searchBar(context),
            if (_project && cat != null && !cat.trusted)
              TrustHint(
                message: '这个工作区还没被 Pi 信任:项目级 skill 与 .pi 下的 packages、扩展、MCP 配置都不会加载。信任会记到 ~/.pi/agent/trust.json,与终端 pi 共用。',
                busy: _trusting,
                onTrust: _trustProject,
              ),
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
      if (_error != null) {
        return CatalogErrorBox(error: _error!, onRetry: _reload);
      }
      return const Center(child: CircularProgressIndicator());
    }
    // 被项目数组引进的全局项(inheritedGlobal)不属于项目组,放回全局/包组才能在全局视图切换
    final project = _pick((s) => s.isProject && !s.inheritedGlobal);
    final global = _pick(
      (s) => (!s.isProject || s.inheritedGlobal) && s.origin != 'package',
    );
    final pkgs = _pick(
      (s) => (!s.isProject || s.inheritedGlobal) && s.origin == 'package',
    );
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
          ManageEmpty(
            icon: Icons.auto_awesome_outlined,
            title: q.isEmpty ? '没有发现 skill' : '没有匹配「$q」的 skill',
            hint: q.isEmpty
                ? '放在 ~/.pi/agent/skills、~/.agents/skills 或项目的 .pi/skills、.agents/skills 下的 SKILL.md 目录会被自动发现'
                : '',
          ),
        const SizedBox(height: 8),
        _footNote(context, cat),
      ],
    );
  }

  Widget _searchBar(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
      child: TextField(
        decoration: InputDecoration(
          hintText: '搜索名称或说明',
          prefixIcon: Icon(
            Icons.search_rounded,
            size: 18,
            color: cs.onSurfaceVariant,
          ),
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 10,
            vertical: 8,
          ),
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

  Future<void> _trustProject() async {
    if (_trusting) return;
    setState(() => _trusting = true);
    try {
      final r = await trustProject(_api, widget.settings.cwd);
      if (mounted) {
        setState(() => _trusting = false);
        _adopt(r);
      }
    } catch (e) {
      // 信任失败保持横幅,toast 报错可重试
      if (!mounted) return;
      setState(() => _trusting = false);
      toast(context, '信任失败:${describeApiError(e)}', error: true, small: true);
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
              Expanded(
                child: Text('${diags.length} 个 skill 加载异常,已被忽略:', style: line),
              ),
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
                  onPressed: () => handoffPrompt(
                    context,
                    widget.onPrefill,
                    skillFixPrompt(d),
                  ),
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
              onTap: () =>
                  showSkillDetailSheet(context, _api, widget.settings.cwd, s),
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
        child: Icon(
          Icons.lock_outline,
          size: 18,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      );
    }
    return Switch(
      value: _isOn(s),
      onChanged: (v) => _project
          ? _toggle(s, state: v ? 'load' : 'unload')
          : _toggle(s, enabled: v),
    );
  }

  Widget _footNote(BuildContext context, SkillCatalog cat) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Text(
        '开关直接写 Pi 的 settings.json(改前自动备份),与终端 pi config 互通 · ${cat.skills.length} 个',
        textAlign: TextAlign.center,
        style: TextStyle(
          color: cs.onSurfaceVariant.withValues(alpha: 0.7),
          fontSize: T.fsMicro,
          height: 1.4,
        ),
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
  const _SkillRow({
    required this.skill,
    required this.dimmed,
    this.pinned = false,
    required this.trailing,
    required this.onTap,
  });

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
            child: Icon(
              s.valid ? Icons.bolt_outlined : Icons.broken_image_outlined,
              size: 17,
              color: color,
            ),
          ),
          title: Row(
            children: [
              Flexible(
                child: Text(
                  s.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: T.fsBody,
                    height: 1.3,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface,
                  ),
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
                Badge('无效', cs.error),
              ],
              if (s.origin == 'package') ...[
                const SizedBox(width: 6),
                Badge(packageShortName(s.package), cs.primary),
              ],
            ],
          ),
          subtitle: s.description.isEmpty
              ? null
              : Text(
                  s.description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: T.fsLabel,
                    height: 1.35,
                    color: cs.onSurfaceVariant,
                  ),
                ),
          trailing: trailing,
        ),
      ),
    );
  }
}

/// 项目视图里继承自全局的 skill:三态(继承 / 此项目启用 / 此项目禁用)
class _TriStateButton extends StatelessWidget {
  final String state; // inherit | load | unload
  final bool enabled; // 继承态下的实际效果
  final ValueChanged<String> onChanged;
  const _TriStateButton({
    required this.state,
    required this.enabled,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final (icon, label, color) = switch (state) {
      'load' => (Icons.check_circle_outline, '已启用', cs.primary),
      'unload' => (Icons.block, '已禁用', cs.onSurfaceVariant),
      _ => (
        Icons.link_rounded,
        '继承 · ${enabled ? '开' : '关'}',
        cs.onSurfaceVariant,
      ),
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
            Text(
              label,
              style: TextStyle(fontSize: T.fsMicro, color: color),
            ),
            Icon(Icons.arrow_drop_down_rounded, size: 16, color: color),
          ],
        ),
      ),
    );
  }

  static PopupMenuItem<String> _item(
    String value,
    String label,
    IconData icon,
  ) => PopupMenuItem<String>(
    value: value,
    child: Row(
      children: [Icon(icon, size: 16), const SizedBox(width: 8), Text(label)],
    ),
  );
}
