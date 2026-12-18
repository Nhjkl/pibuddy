import 'dart:async';

import 'package:flutter/material.dart' hide Badge;
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';

import '../agent_info.dart';
import '../api.dart';
import '../load_gate.dart';
import '../settings.dart';
import '../tokens.dart';
import '../util.dart';
import 'manage_common.dart';

part 'agent_edit_sheet.dart';
part 'agent_create_sheet.dart';

/// GET /api/agents 的整包:全量列表(含禁用与被遮蔽)+ 项目是否受信 + cwd/userDir(拼 AI 创建提示词的目标目录)
class AgentCatalog {
  final List<AgentInfo> agents;
  final bool trusted;
  final String cwd;
  final String userDir;
  const AgentCatalog({
    required this.agents,
    required this.trusted,
    required this.cwd,
    required this.userDir,
  });

  factory AgentCatalog.fromJson(Map<String, dynamic> r) => AgentCatalog(
    agents: [
      for (final a in (r['agents'] as List? ?? const []))
        if (a is Map) AgentInfo.fromJson(Map<String, dynamic>.from(a)),
    ],
    trusted: r['trusted'] != false,
    cwd: r['cwd'] as String? ?? '',
    userDir: r['userDir'] as String? ?? '~/.pi/agent/agents',
  );
}

/// 设置页「子代理」:看得见(全量定义 + 正文)+ 管得住(新建 / 编辑 / 启停 / 删除)。
/// 定义就是 agents/*.md 纯文件,与终端 pi 共用;写后服务端 resetAgentCache 立即生效,
/// 本页用响应刷新,不依赖 SSE 到达时序。
class AgentManagePage extends StatefulWidget {
  final Settings settings;
  final Api? api; // 测试注入;缺省按 settings 新建
  final void Function(String prompt)? onAskTemp; // AI 创建的落点:新开临时会话并直接发送提示词
  const AgentManagePage({
    super.key,
    required this.settings,
    this.api,
    this.onAskTemp,
  });

  @override
  State<AgentManagePage> createState() => _AgentManagePageState();
}

class _AgentManagePageState extends State<AgentManagePage> {
  late final Api _api =
      widget.api ?? Api(widget.settings.serverUrl, widget.settings.token);
  AgentCatalog? _cat;
  Object? _error;
  bool _loading = false;
  String _scope = 'user'; // user | project:只是过滤 + 新建默认作用域,开关写的是文件本身
  String? _busy; // 正在启停的 path:该行转圈,期间不接受第二次点击
  bool _trusting = false; // 「信任本项目」请求在途
  final _gate = LoadGate(); // 列表 GET 的代际:过期响应晚到不落状态

  bool get _project => _scope == 'project';

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final g = _gate.begin();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await _api.get('/api/agents', {'cwd': widget.settings.cwd});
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
      _cat = AgentCatalog.fromJson(r);
      _loading = false;
      _error = null;
    });
  }

  Future<void> _toggle(AgentInfo a) async {
    if (_busy != null) return;
    setState(() => _busy = a.path);
    try {
      final r = await _api.post(
        '/api/agent/toggle?cwd=${Uri.encodeQueryComponent(widget.settings.cwd)}',
        {'path': a.path},
      );
      if (mounted) {
        setState(() => _busy = null);
        _adopt(r);
      }
    } catch (e) {
      // 失败保持原开关,toast 报错可重试
      if (!mounted) return;
      setState(() => _busy = null);
      toast(context, '切换失败:${describeApiError(e)}', error: true, small: true);
    }
  }

  /// 保存(新建或编辑)。编辑 = 带 initial → overwrite:true、scope 用原文件的作用域。
  /// 由编辑底单在保存时 await:成功返回 true(底单关闭),失败抛出(底单留在原地显示错误)。
  Future<void> _save(AgentDraft d, AgentInfo? initial) async {
    final r = await _api.post(
      '/api/agent?cwd=${Uri.encodeQueryComponent(widget.settings.cwd)}',
      {
        'name': d.name,
        'description': d.description,
        'scope': initial?.scope ?? d.scope,
        'tools': d.tools,
        'model': d.model,
        'thinking': d.thinking,
        'readonly': d.readonly,
        'enabled': d.enabled,
        'body': d.body,
        if (initial != null) 'overwrite': true,
      },
    );
    _adopt(r);
  }

  Future<void> _newAgent() async {
    final models = await _ensureModels();
    if (!mounted) return;
    final prompt = await showAgentCreateSheet(
      context,
      scope: _scope,
      targetDir: _targetDir,
      models: models,
    );
    if (prompt == null) return;
    widget.onAskTemp?.call(prompt); // 新开临时会话发送;页面随之关闭露出会话,生成全程可见
    if (mounted) {
      Navigator.pop(context, prompt); // 提示词继续沿导航栈回传(chat_screen 落临时会话)
    }
  }

  /// AI 创建提示词里的目标目录:项目级跟工作区,全局级用服务端告知的用户目录
  String get _targetDir => _scope == 'project'
      ? '${widget.settings.cwd}/.pi/agents'
      : (_cat?.userDir ?? '~/.pi/agent/agents');

  // 模型下拉数据懒加载一次;/api/models 失败只剩「继承父会话」,不阻断创建
  List<AgentModelOpt> _models = const [];
  bool _modelsLoaded = false;

  Future<List<AgentModelOpt>> _ensureModels() async {
    if (_modelsLoaded) return _models;
    _modelsLoaded = true;
    try {
      final r = await _api.get('/api/models');
      if (mounted) {
        _models = [
          for (final m in (r['models'] ?? []) as List)
            if (m is Map && m['id'] is String)
              AgentModelOpt(
                id: m['id'] as String,
                label: ((m['name'] ?? '') as String).isEmpty
                    ? m['id'] as String
                    : m['name'] as String,
              ),
        ];
      }
    } catch (_) {} // 拉取失败保持空列表:只剩「继承父会话」,不阻断创建
    return _models;
  }

  Future<void> _remove(AgentInfo a) async {
    final cs = Theme.of(context).colorScheme;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除子代理'),
        content: Text(
          '删除子代理 ${a.name}?\n文件会移到 ~/.pi/agent/agents-trash,可手动恢复。',
          style: TextStyle(
            fontSize: T.fsLabel,
            height: 1.5,
            color: cs.onSurfaceVariant,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: cs.error),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final r = await _api.delete(
        '/api/agent?path=${Uri.encodeQueryComponent(a.path)}&cwd=${Uri.encodeQueryComponent(widget.settings.cwd)}',
      );
      _adopt(r);
    } catch (e) {
      // 列表保持原样,toast 报错
      if (!mounted) return;
      toast(context, '删除失败:${describeApiError(e)}', error: true, small: true);
    }
  }

  Future<void> _trustProject() async {
    if (_trusting) return;
    setState(() => _trusting = true);
    try {
      // 信任只会让项目目录进入扫描;trust 响应是 skills 载荷,重拉 agents 列表即可
      await trustProject(_api, widget.settings.cwd);
      if (mounted) {
        setState(() => _trusting = false);
        await _reload();
      }
    } catch (e) {
      // 信任失败保持横幅,toast 报错可重试
      if (!mounted) return;
      setState(() => _trusting = false);
      toast(context, '信任失败:${describeApiError(e)}', error: true, small: true);
    }
  }

  // ---- 分组:当前作用域在前、另一作用域在后;启用在前、禁用沉底;组内按名 ----

  List<AgentInfo> _pick(bool Function(AgentInfo) test) {
    final list = [
      for (final a in _cat?.agents ?? const <AgentInfo>[])
        if (test(a)) a,
    ];
    list.sort((x, y) {
      if (x.enabled != y.enabled) return x.enabled ? -1 : 1;
      return x.name.compareTo(y.name);
    });
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final cat = _cat;
    return Scaffold(
      appBar: AppBar(
        title: const Text('子代理'),
        actions: [
          IconButton(
            tooltip: '新建子代理',
            onPressed: cat == null
                ? null
                : _newAgent, // 新建 = AI 极简底单(描述/模型/思考,其余 AI 生成)
            icon: const Icon(Icons.add_rounded, size: 22),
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
            ScopeBar(
              scope: _scope,
              onChanged: (s) => setState(() => _scope = s),
            ),
            if (_project && cat != null && !cat.trusted)
              TrustHint(
                message: '这个工作区还没被 Pi 信任:项目级子代理不会被加载。信任会记到 ~/.pi/agent/trust.json,与终端 pi 共用。',
                busy: _trusting,
                onTrust: _trustProject,
              ),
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
    final here = _pick((a) => a.scope == _scope);
    final other = _pick((a) => a.scope != _scope);
    final hereTitle = _project ? '项目 · ${cat.cwd}' : '全局';
    final otherTitle = _project ? '全局' : '项目 · 只读';
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      children: [
        _group(context, hereTitle, here),
        _group(context, otherTitle, other),
        if (here.isEmpty && other.isEmpty)
          const ManageEmpty(
            icon: Icons.groups_outlined,
            title: '还没有子代理',
            hint:
                '放在 ~/.pi/agent/agents 或项目 .pi/agents 下的 .md 定义会被自动发现,右上角 + 新建',
          ),
        const SizedBox(height: 8),
        _footNote(context, cat),
      ],
    );
  }

  Widget _group(BuildContext context, String title, List<AgentInfo> items) {
    if (items.isEmpty) return const SizedBox.shrink();
    final cs = Theme.of(context).colorScheme;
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
              color: cs.onSurfaceVariant,
            ),
          ),
        ),
        for (final a in items)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: _AgentRow(
              agent: a,
              dimmed: !a.enabled || a.shadowed,
              trailing: _trailing(a),
              readOnly: _readOnly(a),
              onTap: () => showAgentDetailSheet(context, a),
              onEdit: () => showAgentEditSheet(
                context,
                initial: a,
                scope: a.scope,
                onSave: _save,
              ),
              onDelete: () => _remove(a),
            ),
          ),
      ],
    );
  }

  // 全局视图里项目自己的项:只能看,启停/编辑/删除去「本项目」视图操作(与 skill_manage_page 同语义)
  bool _readOnly(AgentInfo a) => !_project && a.scope == 'project';

  Widget _trailing(AgentInfo a) {
    if (_busy == a.path) {
      return const SizedBox(
        width: 20,
        height: 20,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    if (_readOnly(a)) {
      return Tooltip(
        message: '项目子代理请切到「本项目」视图操作',
        child: Icon(
          Icons.lock_outline,
          size: 18,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      );
    }
    return Switch(value: a.enabled, onChanged: (_) => _toggle(a));
  }

  Widget _footNote(BuildContext context, AgentCatalog cat) {
    final cs = Theme.of(context).colorScheme;
    final n = cat.agents.where((a) => a.enabled && !a.shadowed).length;
    return Center(
      child: Text(
        '定义文件在 ~/.pi/agent/agents 与 <cwd>/.pi/agents,与终端 pi 共用 · $n 个可用',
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

/// 一行:图标 + 名称/徽标 + 说明 + 右侧开关;readOnly 行(全局视图里的项目项)只展示不操作
class _AgentRow extends StatelessWidget {
  final AgentInfo agent;
  final bool dimmed;
  final bool readOnly; // true:不渲染更多操作菜单(编辑/删除都真写,只读行不能给)
  final Widget trailing;
  final VoidCallback onTap;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  const _AgentRow({
    required this.agent,
    required this.dimmed,
    required this.trailing,
    required this.onTap,
    required this.onEdit,
    required this.onDelete,
    this.readOnly = false,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final a = agent;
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
            backgroundColor: cs.secondary.withValues(alpha: 0.13),
            child: Icon(Icons.groups_outlined, size: 17, color: cs.secondary),
          ),
          title: Row(
            children: [
              Flexible(
                child: Text(
                  a.name,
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
              if (a.readonly) ...[
                const SizedBox(width: 6),
                Badge('只读', cs.onSurfaceVariant),
              ],
              if (a.shadowed) ...[
                const SizedBox(width: 6),
                Badge('被全局遮蔽', cs.onSurfaceVariant),
              ],
              if (a.model.isNotEmpty) ...[
                const SizedBox(width: 6),
                Badge(shortModel(a.model), cs.primary),
              ],
            ],
          ),
          subtitle: a.description.isEmpty
              ? null
              : Text(
                  a.description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: T.fsLabel,
                    height: 1.35,
                    color: cs.onSurfaceVariant,
                  ),
                ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              trailing,
              if (!readOnly)
                PopupMenuButton<String>(
                  tooltip: '更多操作',
                  onSelected: (v) => v == 'edit' ? onEdit() : onDelete(),
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                      value: 'edit',
                      height: 40,
                      child: Row(
                        children: [
                          Icon(Icons.edit_outlined, size: 16),
                          SizedBox(width: 8),
                          Text('编辑'),
                        ],
                      ),
                    ),
                    PopupMenuItem(
                      value: 'delete',
                      height: 40,
                      child: Row(
                        children: [
                          Icon(Icons.delete_outline, size: 16),
                          SizedBox(width: 8),
                          Text('删除'),
                        ],
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 模型串去命名空间:bigmodel/glm-5.4 → glm-5.4(徽标放不下全名)
String shortModel(String m) {
  final i = m.indexOf('/');
  return i < 0 ? m : m.substring(i + 1);
}

/// 详情底单(只读):描述 / 作用域 / 工具 / 模型 / 正文(Markdown)
Future<void> showAgentDetailSheet(BuildContext context, AgentInfo a) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _AgentDetailSheet(a),
    );

class _AgentDetailSheet extends StatelessWidget {
  final AgentInfo agent;
  const _AgentDetailSheet(this.agent);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final a = agent;
    final label = TextStyle(fontSize: T.fsMicro, color: cs.onSurfaceVariant);
    final value = TextStyle(
      fontSize: T.fsLabel,
      height: 1.4,
      color: cs.onSurface,
    );
    final rows = <(String, String)>[
      ('作用域', a.scope == 'project' ? '项目' : '全局'),
      ('模型', a.model.isEmpty ? '继承父会话' : a.model),
      ('思考', a.thinking.isEmpty ? '继承' : a.thinking),
      (
        '工具',
        a.tools.isEmpty
            ? AgentInfo.defaultTools.join(' / ')
            : a.tools.join(' / '),
      ),
      ('路径', a.path),
      if (a.shadowed) ('注意', '同名全局子代理已启用,这个项目级定义当前不会生效'),
    ];
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
        child: DraggableScrollableSheet(
          expand: false,
          builder: (ctx, scroll) => ListView(
            controller: scroll,
            children: [
              Text(
                a.name,
                style: TextStyle(
                  fontSize: T.fsTitle,
                  fontWeight: FontWeight.w700,
                  color: cs.onSurface,
                ),
              ),
              const SizedBox(height: 10),
              Text(a.description, style: value),
              const SizedBox(height: 14),
              for (final (k, v) in rows)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(width: 56, child: Text(k, style: label)),
                      Expanded(child: Text(v, style: value)),
                    ],
                  ),
                ),
              if (a.body.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text('正文(系统提示)', style: label),
                const SizedBox(height: 6),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: MarkdownBody(
                    data: a.body,
                    styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context))
                        .copyWith(
                          p: TextStyle(
                            fontSize: T.fsLabel,
                            height: 1.45,
                            color: cs.onSurface,
                          ),
                        ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
