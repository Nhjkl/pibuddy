import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../chat_controller.dart';
import '../error_log.dart';
import '../models.dart';
import '../tokens.dart';
import '../util.dart';
import 'settings_screen.dart' show CwdPicker;

/// 工作区树几何(逻辑 px),2026-12 原型 ws-style「紧凑」拍板:
/// 列表边距 12 / 卡片间距 4 / 搜索框到首卡 10 / 工作区行内距 4 / 会话行内距 5 / 会话缩进 40
const double _kListPadH = 12;
const double _kListPadTop = 4; // + 搜索框下 6 = 搜索框到首卡 10
const double _kGroupGap = 4;
const double _kWsPadV = 4;
const double _kSessPadV = 5;
const double _kSessIndent = 40; // 只有工作区 → 会话两层,不再画树线

/// 工作区 + 历史会话合并为一棵树(输入卡顶部路径条 / AppBar 标题的唯一入口):
/// - 工作区 = 父节点:点行展开/收起;行尾箭头切换过去(恢复上次会话);
///   长按 → 切换 / 置顶 / 移除(隐藏记录 或 删会话并隐藏);左滑 → 移除
/// - 会话 = 子节点:点按恢复;长按或「⋯」→ 重命名 / 置顶 / 删除;左滑 → 删除
/// - 临时会话(/tmp)作为末尾一个伪工作区节点;已隐藏工作区在底部可展开恢复/彻底删除
/// - 顶部搜索框跨工作区过滤会话(首次输入时自动拉全部子列表)
/// - 数据缓存在弹层外(按 serverUrl 隔离):再次打开直接渲染缓存并后台静默刷新;
///   标题栏右侧的刷新按钮可手动强刷所有已加载列表
Future<void> showWorkspaceTreeSheet(
  BuildContext context,
  ChatController c,
) async {
  if (c.api == null) return;
  if (!LayerGuard.begin('workspaceTree')) return;
  try {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _TreeSheet(c: c),
    );
  } finally {
    LayerGuard.end('workspaceTree');
  }
}

class _TreeSheet extends StatefulWidget {
  final ChatController c;
  const _TreeSheet({required this.c});

  @override
  State<_TreeSheet> createState() => _TreeSheetState();
}

class _TreeSheetState extends State<_TreeSheet> {
  ChatController get c => widget.c;

  /// 弹层关闭后仍保留的内存缓存:状态字段直接落在这份缓存上,
  /// 弹层内的增改自然写穿,下次打开瞬间渲染缓存再后台静默刷新。
  static _TreeCache? _cache;
  static bool get _hasCache => _cache != null && _cache!.items.isNotEmpty;

  /// 缓存按服务端隔离:换 serverUrl 后旧数据作废
  String get _apiIdent => c.api!.s.serverUrl;

  _TreeCache get _c => _cache ??= _TreeCache(apiIdent: _apiIdent);

  String get _home => _c.home;
  set _home(String v) => _c.home = v;
  List<WorkspaceInfo> get _items => _c.items;
  set _items(List<WorkspaceInfo> v) => _c.items = v;
  List<String> get _pins => _c.pins;
  set _pins(List<String> v) => _c.pins = v;
  List<String> get _hidden => _c.hidden;
  set _hidden(List<String> v) => _c.hidden = v;
  Set<String> get _expanded => _c.expanded;
  // cwd → 子会话列表(已加载);临时目录也走这张表,key 固定为 tempCwd
  Map<String, List<SessionInfo>> get _sessions => _c.sessions;
  Map<String, String> get _wsErr => _c.wsErr;

  bool _refreshing = false;
  bool _loading = true;
  String? _error;
  List<WorkspaceInfo> _ordered = [];
  final Set<String> _loadingWs = {};
  bool _hiddenOpen = false;
  Set<String> _pinned = {};
  final TextEditingController _search = TextEditingController();
  String _query = '';

  /// 批量删除模式:会话行变多选,标题行换计数 + 全选,底栏换删除钮
  bool _selecting = false;
  final Set<String> _sel = {};

  String get _cur =>
      c.openCwd ?? (c.temp ? ChatController.tempCwd : c.settings.cwd);
  bool get _searching => _query.trim().isNotEmpty;
  static bool _isTemp(String cwd) => cwd == ChatController.tempCwd;

  /// 临时会话伪工作区节点(列表里排在最后;当前是临时会话时排最前)
  WorkspaceInfo get _tempWs {
    final list = _sessions[ChatController.tempCwd] ?? const <SessionInfo>[];
    return WorkspaceInfo(
      cwd: ChatController.tempCwd,
      name: '临时会话',
      parent: '/tmp',
      sessionCount: list.length,
      running: list.where((s) => s.running).length,
    );
  }

  @override
  void initState() {
    super.initState();
    // 换了服务端连接:旧缓存作废,退回骨架屏冷加载
    if (_cache != null && _cache!.apiIdent != _apiIdent) _cache = null;
    _loading = !_hasCache;
    if (_hasCache) _rerank(); // 缓存直接可用,先摆好列表再静默刷新
    _loadPins();
    _reload(silent: _hasCache);
    _loadTemp();
    if (_hasCache) {
      // 展开着的子列表后台重拉:打开瞬间是缓存,稍后自动变新
      for (final cwd in _expanded.toList()) {
        if (!_isTemp(cwd)) _loadSessions(cwd, force: true);
      }
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  // ---------------- 数据 ----------------

  Future<void> _loadPins() async {
    final p = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _pinned = {...?p.getStringList('pinnedSessions')};
      // 置顶决定子列表分组, pins 可能晚于列表到达:到齐后重排一次
      _sessions.updateAll((_, v) => _sortSess(v));
    });
  }

  Future<void> _savePins() async {
    final p = await SharedPreferences.getInstance();
    await p.setStringList('pinnedSessions', _pinned.toList());
  }

  /// 置顶在前(保持存储顺序),其余维持服务端的 modified 倒序
  List<SessionInfo> _sortSess(List<SessionInfo> list) => [
    ...list.where((s) => _pinned.contains(s.id)),
    ...list.where((s) => !_pinned.contains(s.id)),
  ];

  SessionInfo _mk(Map j, {bool temp = false}) => SessionInfo(
    (j['id'] ?? '') as String,
    (j['name'] ?? '') as String,
    (j['path'] ?? '') as String,
    (j['modified'] ?? '') as String,
    ((j['messageCount'] ?? 0) as num).toInt(),
    running: j['running'] == true,
    cwd: (j['cwd'] ?? '') as String,
    isTemp: temp,
    preview: (j['preview'] ?? '') as String,
  );

  static List<String> _strs(Map r, String k) =>
      ((r[k] as List?) ?? const []).cast<String>();

  void _rerank() => _ordered = orderWorkspaces(_items, _pins, c.recentCwds);

  /// [silent] = 有缓存在展示,失败时保留旧数据不弹整屏错误
  Future<void> _reload({bool silent = false}) async {
    try {
      final r = await c.api!.get('/api/workspaces', {
        'recent': jsonEncode(c.recentCwds),
      });
      if (!mounted) return;
      final home = (r['home'] ?? '') as String;
      _pins = _strs(r, 'pins');
      _hidden = _strs(r, 'hidden');
      _home = home;
      if (home.isNotEmpty && home != c.serverHome) {
        c.serverHome = home;
        c.refresh();
      }
      _items = [
        for (final j in ((r['workspaces'] as List?) ?? const []))
          WorkspaceInfo.fromJson((j as Map).cast<String, dynamic>()),
      ];
      // 当前目录刚切过去还没会话时,服务端派生列表里没有它:补一个占位节点
      final cur = _cur;
      if (!c.temp && !_items.any((w) => w.cwd == cur)) {
        final cut = cur.lastIndexOf('/');
        _items = [
          WorkspaceInfo(
            cwd: cur,
            name: cut < 0 ? cur : cur.substring(cut + 1),
            parent: cut < 0 ? '' : cur.substring(0, cut),
            fromRecent: true,
          ),
          ..._items,
        ];
      }
      _rerank();
      _expanded.add(cur);
      setState(() => _loading = false);
      if (!_isTemp(cur)) _loadSessions(cur);
    } catch (e) {
      if (!mounted) return;
      if (silent && _items.isNotEmpty) return; // 静默刷新失败:继续用缓存
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  Future<void> _loadSessions(String cwd, {bool force = false}) async {
    if (_loadingWs.contains(cwd)) return;
    if (!force && _sessions.containsKey(cwd)) return;
    _loadingWs.add(cwd);
    try {
      final r = await c.api!.get('/api/sessions', {'cwd': cwd});
      if (!mounted) return;
      final list = [
        for (final j in ((r['sessions'] as List?) ?? const [])) _mk(j),
      ];
      setState(() {
        _sessions[cwd] = _sortSess(list);
        _wsErr.remove(cwd);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _wsErr[cwd] = '$e');
    } finally {
      _loadingWs.remove(cwd);
    }
  }

  /// 临时会话 = tempCwd 下的 + 早期直接落在 /tmp 的,合并按时间倒序
  Future<void> _loadTemp() async {
    Future<Map<String, dynamic>> quiet(String cwd) async {
      try {
        return await c.api!.get('/api/sessions', {'cwd': cwd});
      } catch (_) {
        return <String, dynamic>{};
      }
    }

    final rs = await Future.wait([
      quiet(ChatController.tempCwd),
      quiet('/tmp'),
    ]);
    if (!mounted) return;
    final list = [
      for (final r in rs)
        for (final j in ((r['sessions'] as List?) ?? const []))
          _mk(j, temp: true),
    ];
    list.sort((a, b) => b.modified.compareTo(a.modified));
    setState(() {
      _sessions[ChatController.tempCwd] = _sortSess(list);
      _wsErr.remove(ChatController.tempCwd);
    });
  }

  /// 手动刷新:重拉工作区 + 所有已加载的子列表 + 临时会话,期间按钮转圈
  Future<void> _manualRefresh() async {
    if (_refreshing) return;
    Haptics.light();
    setState(() {
      _refreshing = true;
      _error = null;
    });
    final cwds = [
      for (final cwd in _sessions.keys)
        if (!_isTemp(cwd)) cwd,
    ];
    await Future.wait<void>([
      _reload(silent: true),
      for (final cwd in cwds) _loadSessions(cwd, force: true),
      _loadTemp(),
    ]);
    if (!mounted) return;
    setState(() => _refreshing = false);
  }

  void _onQuery(String v) {
    setState(() => _query = v);
    if (v.trim().isEmpty) return;
    // 搜索跨工作区:把还没拉的子列表都拉起来
    for (final w in _ordered) {
      _loadSessions(w.cwd);
    }
  }

  // ---------------- 工作区动作 ----------------

  void _toggleWs(WorkspaceInfo w) {
    Haptics.light();
    setState(() {
      if (!_expanded.remove(w.cwd)) _expanded.add(w.cwd);
    });
    if (_expanded.contains(w.cwd)) _loadSessions(w.cwd);
  }

  void _switchTo(WorkspaceInfo w) {
    Navigator.pop(context);
    if (w.cwd == _cur) return;
    if (_isTemp(w.cwd)) {
      c.newSession(temp: true);
      return;
    }
    c.switchWorkspace(w.cwd);
  }

  Future<void> _togglePinWs(WorkspaceInfo w) async {
    final target = !_pins.contains(w.cwd);
    final before = _pins;
    setState(() {
      _pins = target
          ? [w.cwd, ..._pins.where((p) => p != w.cwd)]
          : _pins.where((p) => p != w.cwd).toList();
      _rerank();
    });
    try {
      final r = await c.api!.post('/api/workspaces/pin', {
        'cwd': w.cwd,
        'pinned': target,
      });
      if (!mounted) return;
      setState(() {
        _pins = _strs(r, 'pins');
        _rerank();
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _pins = before;
        _rerank();
      });
      c.error('置顶失败: $e');
    }
  }

  Future<void> _setHidden(List<String> cwds, {required bool value}) async {
    try {
      final r = await c.api!.post('/api/workspaces/hide', {
        'cwds': cwds,
        'hidden': value,
      });
      if (!mounted) return;
      _pins = _strs(r, 'pins');
      _hidden = _strs(r, 'hidden');
      await _reload();
    } catch (e) {
      c.error('操作失败: $e');
    }
  }

  /// 删会话并重拉列表;返回 {deleted, skipped},失败返回 null
  Future<Map<String, int>?> _clearSessions(List<String> cwds) async {
    try {
      final r = await c.api!.post('/api/workspaces/clear-sessions', {
        'cwds': cwds,
      });
      if (!mounted) return null;
      await _reload();
      return {
        'deleted': (r['deleted'] as num?)?.toInt() ?? 0,
        'skipped': (r['skipped'] as num?)?.toInt() ?? 0,
      };
    } catch (e) {
      c.error('删除会话失败: $e');
      return null;
    }
  }

  void _wsActions(WorkspaceInfo w) {
    Haptics.light();
    final cur = w.cwd == _cur;
    final temp = _isTemp(w.cwd);
    final pinned = _pins.contains(w.cwd);
    showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetCtx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 切换工作区不再单设入口:点开哪个会话,当前工作区就跟着切过去
            if (!cur && temp)
              ListTile(
                leading: const Icon(Icons.arrow_forward_rounded),
                title: const Text('新建临时会话'),
                onTap: () => Navigator.pop(sheetCtx, 'switch'),
              ),
            if (!temp)
              ListTile(
                leading: Icon(
                  pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
                ),
                title: Text(pinned ? '取消置顶' : '置顶'),
                onTap: () => Navigator.pop(sheetCtx, 'pin'),
              ),
            if (!cur && !temp)
              ListTile(
                leading: const Icon(Icons.visibility_off_outlined),
                title: const Text('移除…'),
                onTap: () => Navigator.pop(sheetCtx, 'remove'),
              ),
          ],
        ),
      ),
    ).then((v) {
      if (v == null || !mounted) return;
      if (v == 'switch') {
        _switchTo(w);
      } else if (v == 'pin') {
        _togglePinWs(w);
      } else if (v == 'remove') {
        _askRemove(w);
      }
    });
  }

  /// 左滑/长按移除:仅隐藏记录(会话文件保留,可在「已隐藏」恢复)或 删会话并隐藏
  Future<void> _askRemove(WorkspaceInfo w) async {
    final cs = Theme.of(context).colorScheme;
    final v = await showDialog<String>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: Text('移除「${w.name}」'),
        content: const Text(
          '仅隐藏记录:会话文件保留,工作区从列表消失,可在「已隐藏」里恢复。\n'
          '删会话并隐藏:先删除该目录下所有会话(运行中的保留),再隐藏。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dctx, 'hide'),
            child: const Text('仅隐藏记录'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: cs.error,
              foregroundColor: cs.onError,
            ),
            onPressed: () => Navigator.pop(dctx, 'purge'),
            child: const Text('删会话并隐藏'),
          ),
        ],
      ),
    );
    if (v == null || !mounted) return;
    if (v == 'hide') {
      await _setHidden([w.cwd], value: true);
      return;
    }
    final res = await _clearSessions([w.cwd]);
    if (res == null || !mounted) return;
    await _setHidden([w.cwd], value: true);
    if (!mounted) return;
    final skipped = res['skipped'] ?? 0;
    final deleted = res['deleted'] ?? 0;
    if (skipped > 0) {
      toast(context, '已删 $deleted 个会话,保留运行中 $skipped 个', small: true);
    } else {
      toast(context, '已删 $deleted 个会话,移除「${w.name}」', small: true);
      c.forgetWorkspace(w.cwd);
    }
  }

  /// 「已隐藏」里的彻底删除:删光会话 + 抹掉客户端记忆 + 移除隐藏记录
  Future<void> _purgeHidden(String cwd) async {
    final cs = Theme.of(context).colorScheme;
    final name = _basename(cwd);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: Text('彻底删除「$name」?'),
        content: const Text('删除该目录下所有会话文件(运行中的保留),并抹掉客户端对它的记忆。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: cs.error,
              foregroundColor: cs.onError,
            ),
            onPressed: () => Navigator.pop(dctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final res = await _clearSessions([cwd]);
    if (res == null || !mounted) return;
    final skipped = res['skipped'] ?? 0;
    if (skipped > 0) {
      toast(context, '保留运行中 $skipped 个会话,未彻底删除', small: true);
      return;
    }
    toast(context, '已删 ${res['deleted'] ?? 0} 个会话', small: true);
    c.forgetWorkspace(cwd);
    await _setHidden([cwd], value: false);
  }

  Future<void> _pickDir() async {
    final nav = Navigator.of(context);
    Navigator.pop(context);
    final dir = await nav.push<String>(
      MaterialPageRoute(
        builder: (_) =>
            CwdPicker(settings: c.settings, initial: c.settings.cwd),
      ),
    );
    if (dir != null && dir.trim().isNotEmpty) await c.switchWorkspace(dir);
  }

  static String _basename(String p) {
    final i = p.lastIndexOf('/');
    return i < 0 || i == p.length - 1 ? p : p.substring(i + 1);
  }

  // ---------------- 会话动作 ----------------

  void _actions(SessionInfo s) {
    Haptics.light();
    final cs = Theme.of(context).colorScheme;
    final pinned = _pinned.contains(s.id);
    showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetCtx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.checklist_rounded),
              title: const Text('多选'),
              onTap: () => Navigator.pop(sheetCtx, 'multi'),
            ),
            ListTile(
              leading: const Icon(Icons.drive_file_rename_outline_rounded),
              title: const Text('重命名'),
              onTap: () => Navigator.pop(sheetCtx, 'rename'),
            ),
            ListTile(
              leading: Icon(
                pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
              ),
              title: Text(pinned ? '取消置顶' : '置顶'),
              onTap: () => Navigator.pop(sheetCtx, 'pin'),
            ),
            ListTile(
              leading: Icon(Icons.delete_outline_rounded, color: cs.error),
              title: Text('删除', style: TextStyle(color: cs.error)),
              onTap: () => Navigator.pop(sheetCtx, 'delete'),
            ),
          ],
        ),
      ),
    ).then((v) {
      if (v == null || !mounted) return;
      if (v == 'rename') {
        _rename(s);
      } else if (v == 'pin') {
        _togglePin(s);
      } else if (v == 'multi') {
        _enterSelect(s);
      } else if (v == 'delete') {
        _deleteOne(s);
      }
    });
  }

  void _togglePin(SessionInfo s) {
    Haptics.light();
    setState(() {
      if (!_pinned.remove(s.id)) _pinned.add(s.id);
      _sessions.updateAll((_, v) => _sortSess(v));
    });
    _savePins();
  }

  SessionInfo _renamed(SessionInfo x, String name) => SessionInfo(
    x.id,
    name,
    x.path,
    x.modified,
    x.messageCount,
    running: x.running,
    cwd: x.cwd,
    isTemp: x.isTemp,
    preview: x.preview,
  );

  Future<void> _rename(SessionInfo s) async {
    final v = await showDialog<String>(
      context: context,
      builder: (dctx) => _RenameDialog(initial: s.name),
    );
    final name = v?.trim() ?? '';
    if (name.isEmpty || name == s.name || !mounted) return;
    try {
      await c.api!.post(
        '/api/sessions/${s.id}/rename?path=${Uri.encodeComponent(s.path)}',
        {'name': name},
      );
      if (!mounted) return;
      setState(() {
        _sessions.updateAll(
          (_, v) => [for (final x in v) x.id == s.id ? _renamed(x, name) : x],
        );
      });
      if (s.id == c.sessionId) {
        c.sessionName = name;
        c.refresh();
      }
      toast(context, '已重命名', small: true);
    } catch (e) {
      ErrorLog.add('rename failed: $e');
      if (mounted) toast(context, '重命名失败: $e', error: true);
    }
  }

  Future<void> _deleteOne(SessionInfo s) async {
    final cs = Theme.of(context).colorScheme;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: const Text('删除会话'),
        content: Text('删除「${s.name}」?此操作不可恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: cs.error,
              foregroundColor: cs.onError,
            ),
            onPressed: () => Navigator.pop(dctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    Haptics.alert();
    try {
      final cwd = s.cwd.isEmpty ? c.settings.cwd : s.cwd;
      await c.api!.delete(
        '/api/sessions/${s.id}?file=1&cwd=${Uri.encodeComponent(cwd)}',
      );
      if (!mounted) return;
      setState(() {
        _sessions.updateAll((_, v) => v.where((x) => x.id != s.id).toList());
      });
      if (s.id == c.sessionId) {
        Navigator.pop(context);
        c.clearAfterDelete();
      }
    } catch (e) {
      ErrorLog.add('delete failed: $e');
      if (mounted) toast(context, '删除「${s.name}」失败', error: true);
    }
  }

  // ---------------- 批量删除 ----------------

  /// 「全选」的范围:搜索态选当前命中,树态选已加载的全部(含临时);
  /// 运行中的不可删,不参与
  List<SessionInfo> _selCandidates() {
    final temp = _tempWs;
    final groups = _searching
        ? _hitGroups()
        : [
            for (final w in _ordered)
              (w, _sessions[w.cwd] ?? const <SessionInfo>[]),
            if (_sessions.containsKey(temp.cwd))
              (temp, _sessions[temp.cwd] ?? const <SessionInfo>[]),
          ];
    return [
      for (final (_, list) in groups)
        for (final s in list)
          if (!s.running) s,
    ];
  }

  void _enterSelect(SessionInfo s) {
    Haptics.light();
    setState(() {
      _selecting = true;
      if (!s.running) _sel.add(s.id);
    });
  }

  void _exitSelect() {
    Haptics.light();
    setState(() {
      _selecting = false;
      _sel.clear();
    });
  }

  void _toggleSel(SessionInfo s) {
    Haptics.light();
    setState(() {
      if (!_sel.remove(s.id)) _sel.add(s.id);
    });
  }

  /// 全选已是全选时反选清空,否则补齐
  void _toggleSelAll() {
    Haptics.light();
    final all = _selCandidates();
    setState(() {
      if (all.isNotEmpty && all.every((s) => _sel.contains(s.id))) {
        _sel.clear();
      } else {
        _sel.addAll(all.map((s) => s.id));
      }
    });
  }

  /// 删掉所选会话:逐个走单删接口(服务端会卸载并删文件),并发发出;
  /// 成功的从列表移除并退出多选,失败的留在列表里计数提示
  Future<void> _deleteSelected() async {
    final list = [
      for (final v in _sessions.values)
        for (final s in v)
          if (_sel.contains(s.id)) s,
    ];
    if (list.isEmpty) return;
    final cs = Theme.of(context).colorScheme;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: Text('删除 ${list.length} 个会话?'),
        content: const Text('将删除所选会话的全部记录,此操作不可恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: cs.error,
              foregroundColor: cs.onError,
            ),
            onPressed: () => Navigator.pop(dctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    Haptics.alert();
    final gone = <String>{};
    var failed = 0;
    await Future.wait([
      for (final s in list)
        () async {
          try {
            final cwd = s.cwd.isEmpty ? c.settings.cwd : s.cwd;
            await c.api!.delete(
              '/api/sessions/${s.id}?file=1&cwd=${Uri.encodeComponent(cwd)}',
            );
            gone.add(s.id);
          } catch (e) {
            ErrorLog.add('delete failed (${s.id}): $e');
            failed++;
          }
        }(),
    ]);
    if (!mounted) return;
    setState(() {
      _sessions.updateAll(
        (_, v) => v.where((x) => !gone.contains(x.id)).toList(),
      );
      _selecting = false;
      _sel.clear();
    });
    unawaited(_reload(silent: true)); // 会话数变了:刷新各工作区计数
    if (list.any((s) => s.id == c.sessionId && gone.contains(s.id))) {
      Navigator.pop(context);
      c.clearAfterDelete();
      return;
    }
    if (failed > 0) toast(context, '$failed 个会话删除失败', error: true);
    if (gone.isNotEmpty) toast(context, '已删 ${gone.length} 个会话', small: true);
  }

  void _resume(SessionInfo s) {
    Navigator.pop(context);
    final cwd = s.cwd.isEmpty ? c.settings.cwd : s.cwd;
    unawaited(() async {
      try {
        final r = await c.api!.post('/api/sessions', {
          'cwd': cwd,
          'path': s.path,
        });
        await c.useSession(
          r['id'] as String,
          s.name,
          temp: s.isTemp,
          running: r['running'] == true,
          cwd: s.cwd,
        );
      } catch (e) {
        c.error('$e');
      }
    }());
  }

  // ---------------- 布局 ----------------

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final h = mq.size.height;
    final kb = mq.viewInsets.bottom;
    // 键盘弹出时给搜索框让位,列表区随之压缩但不低于 220
    final sheetH = math.max(220.0, math.min(h * 0.82, h - kb - kToolbarHeight));
    return Padding(
      padding: EdgeInsets.only(bottom: kb),
      child: SizedBox(
        height: sheetH,
        child: Column(
          children: [
            _header(context),
            _searchField(context),
            Expanded(
              child: AnimatedSwitcher(
                duration: T.durBase,
                switchInCurve: T.curve,
                switchOutCurve: T.curve,
                child: _body(context),
              ),
            ),
            _footer(context),
          ],
        ),
      ),
    );
  }

  Widget _header(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (_selecting) {
      final all = _selCandidates();
      final allSel = all.isNotEmpty && all.every((s) => _sel.contains(s.id));
      return Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 2),
        child: Row(
          children: [
            IconButton(
              tooltip: '取消',
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              padding: EdgeInsets.zero,
              icon: Icon(
                Icons.close_rounded,
                size: 20,
                color: cs.onSurfaceVariant,
              ),
              onPressed: _exitSelect,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '已选 ${_sel.length} 个会话',
                style: const TextStyle(
                  fontSize: 15,
                  height: 1.3,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            TextButton(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              onPressed: all.isEmpty ? null : _toggleSelAll,
              child: Text(allSel ? '取消全选' : '全选'),
            ),
          ],
        ),
      );
    }
    final showTemp =
        _sessions.containsKey(ChatController.tempCwd) &&
        ((_sessions[ChatController.tempCwd]?.isNotEmpty ?? false) || c.temp);
    final totalWs = _ordered.length + (showTemp ? 1 : 0);
    var totalSess = 0;
    for (final w in _ordered) {
      totalSess += _sessions[w.cwd]?.length ?? w.sessionCount;
    }
    if (showTemp) totalSess += _sessions[ChatController.tempCwd]?.length ?? 0;
    final sub = TextStyle(fontSize: T.fsMicro, color: cs.onSurfaceVariant);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 8, 2),
      child: Row(
        children: [
          Icon(Icons.account_tree_outlined, size: 20, color: cs.primary),
          const SizedBox(width: 8),
          Text(
            _searching ? '搜索结果' : '工作区 / 历史',
            style: const TextStyle(
              fontSize: 15,
              height: 1.3,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _loading ? '' : '$totalWs 个工作区 · $totalSess 个会话',
              textAlign: TextAlign.right,
              style: sub,
            ),
          ),
          _refreshControl(context),
        ],
      ),
    );
  }

  /// 标题行右侧的主动刷新钮:刷新中转小圈,平时是普通图标
  Widget _refreshControl(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (_refreshing) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 8),
        child: SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    return IconButton(
      tooltip: '刷新',
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
      padding: EdgeInsets.zero,
      icon: Icon(Icons.refresh_rounded, size: 20, color: cs.onSurfaceVariant),
      onPressed: _manualRefresh,
    );
  }

  Widget _searchField(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(_kListPadH, 2, _kListPadH, 6),
      child: SizedBox(
        // 搜索图标默认占 48 高的最小触感盒,会把整框撑到 48;这里定死 40
        height: 40,
        child: TextField(
          controller: _search,
          onChanged: _onQuery,
          style: const TextStyle(fontSize: 14),
          decoration: InputDecoration(
            hintText: '搜索所有工作区的会话…',
            prefixIcon: const Icon(Icons.search_rounded, size: 20),
            suffixIcon: _searching
                ? IconButton(
                    tooltip: '清空',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.clear_rounded, size: 18),
                    onPressed: () {
                      _search.clear();
                      _onQuery('');
                    },
                  )
                : null,
            isDense: true,
            filled: true,
            fillColor: p.fillSubtle,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(T.rInner),
              borderSide: BorderSide.none,
            ),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 8,
            ),
          ),
        ),
      ),
    );
  }

  Widget _body(BuildContext context) {
    if (_loading) return const _RowsSkeleton(key: ValueKey('loading'));
    if (_error != null) {
      return Padding(
        key: const ValueKey('error'),
        padding: const EdgeInsets.only(bottom: 24),
        child: _errorView(context),
      );
    }
    if (_searching) {
      return KeyedSubtree(
        key: const ValueKey('search'),
        child: _searchResults(context),
      );
    }
    return KeyedSubtree(key: const ValueKey('tree'), child: _tree(context));
  }

  Widget _errorView(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.cloud_off_rounded, size: 36, color: cs.onSurfaceVariant),
          const SizedBox(height: 10),
          Text(
            '加载失败',
            style: TextStyle(fontSize: T.fsBody, color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: () => setState(() {
              _loading = true;
              _error = null;
              _reload();
            }),
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('重试'),
          ),
        ],
      ),
    );
  }

  Widget _tree(BuildContext context) {
    final temp = _tempWs;
    final showTemp =
        _sessions.containsKey(temp.cwd) &&
        ((_sessions[temp.cwd]?.isNotEmpty ?? false) || c.temp);
    // 工作区卡片之间留呼吸感:组与组之间隔 _kGroupGap;同组内的会话子行紧贴卡片下方
    final groups = <List<Widget>>[
      if (c.temp && showTemp) _wsNodes(temp),
      for (final w in _ordered) _wsNodes(w),
      if (!c.temp && showTemp) _wsNodes(temp),
    ];
    final children = <Widget>[];
    for (final g in groups) {
      if (children.isNotEmpty) {
        children.add(const SizedBox(height: _kGroupGap));
      }
      children.addAll(g);
    }
    if (_hidden.isNotEmpty) {
      if (children.isNotEmpty) {
        children.add(const SizedBox(height: _kGroupGap));
      }
      children.add(_hiddenHeader(context));
      if (_hiddenOpen) {
        children.addAll([for (final cwd in _hidden) _hiddenRow(context, cwd)]);
      }
    }
    children.add(const SizedBox(height: 6));
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        _kListPadH,
        _kListPadTop,
        _kListPadH,
        0,
      ),
      children: children,
    );
  }

  /// 搜索命中(名称或预览包含关键词),按工作区分组;临时会话排在最后
  List<(WorkspaceInfo, List<SessionInfo>)> _hitGroups() {
    final q = _query.trim().toLowerCase();
    final temp = _tempWs;
    final out = <(WorkspaceInfo, List<SessionInfo>)>[];
    for (final w in [..._ordered, if (_sessions.containsKey(temp.cwd)) temp]) {
      final list = _sessions[w.cwd] ?? const <SessionInfo>[];
      final m = [
        for (final s in list)
          if (s.name.toLowerCase().contains(q) ||
              s.preview.toLowerCase().contains(q))
            s,
      ];
      if (m.isNotEmpty) out.add((w, m));
    }
    return out;
  }

  Widget _searchResults(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final pending = _ordered.any(
      (w) => !_sessions.containsKey(w.cwd) && !_wsErr.containsKey(w.cwd),
    );
    final groups = <Widget>[];
    var hits = 0;
    for (final (w, m) in _hitGroups()) {
      hits += m.length;
      groups.add(_wsHeaderLite(context, w));
      groups.addAll([for (final s in m) _sessRow(s)]);
    }
    final muted = TextStyle(fontSize: T.fsBody, color: cs.onSurfaceVariant);
    return ListView(
      padding: const EdgeInsets.fromLTRB(_kListPadH, 0, _kListPadH, 8),
      children: [
        if (pending)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: LinearProgressIndicator(minHeight: 2),
          ),
        if (!pending && hits == 0)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 28),
            child: Column(
              children: [
                Icon(
                  Icons.search_off_rounded,
                  size: 36,
                  color: cs.onSurfaceVariant,
                ),
                const SizedBox(height: 8),
                Text('没有匹配“$_query”的会话', style: muted),
              ],
            ),
          ),
        ...groups,
      ],
    );
  }

  /// 搜索结果里的工作区小标题(不可点,只做归属标识)
  Widget _wsHeaderLite(BuildContext context, WorkspaceInfo w) {
    final cs = Theme.of(context).colorScheme;
    final muted = TextStyle(fontSize: T.fsMicro, color: cs.onSurfaceVariant);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 10, 4, 4),
      child: Row(
        children: [
          Icon(
            _isTemp(w.cwd) ? Icons.bolt_rounded : Icons.folder_rounded,
            size: 14,
            color: cs.primary,
          ),
          const SizedBox(width: 8),
          Text(
            w.name,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              shortHome(w.cwd, _home),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: muted,
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _wsNodes(WorkspaceInfo w) {
    final open = _expanded.contains(w.cwd);
    final list = _sessions[w.cwd];
    final nodes = <Widget>[_wsRow(w, open)];
    if (!open) return nodes;
    if (list == null) {
      nodes.add(_wsErr.containsKey(w.cwd) ? _errRow(w) : _loadingRow(w));
    } else if (list.isEmpty) {
      nodes.add(_emptyRow(w));
    } else {
      for (var i = 0; i < list.length; i++) {
        nodes.add(_sessRow(list[i]));
      }
    }
    return nodes;
  }

  Widget _wsRow(WorkspaceInfo w, bool open) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final cur = w.cwd == _cur;
    final temp = _isTemp(w.cwd);
    final pinned = _pins.contains(w.cwd);
    final count = _sessions[w.cwd]?.length ?? w.sessionCount;
    final muted = TextStyle(fontSize: T.fsMicro, color: cs.onSurfaceVariant);
    final radius = BorderRadius.circular(T.rCard);
    return _slideDelete(
      key: ValueKey('ws-${w.cwd}'),
      enabled: !cur && !pinned && !temp,
      onDismiss: () => _askRemove(w),
      child: Material(
        color: cur ? cs.primary.withValues(alpha: 0.10) : p.fillSubtle,
        borderRadius: radius,
        child: InkWell(
          borderRadius: radius,
          onTap: () => _toggleWs(w),
          onLongPress: () => _wsActions(w),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(6, _kWsPadV, 10, _kWsPadV),
            child: Row(
              children: [
                AnimatedRotation(
                  turns: open ? 0.25 : 0,
                  duration: T.durBase,
                  curve: T.curve,
                  child: Icon(
                    Icons.chevron_right_rounded,
                    size: 20,
                    color: cs.onSurfaceVariant,
                  ),
                ),
                CircleAvatar(
                  radius: 12,
                  backgroundColor: cs.primary.withValues(alpha: 0.10),
                  child: Icon(
                    temp
                        ? Icons.bolt_rounded
                        : pinned
                        ? Icons.push_pin_rounded
                        : Icons.folder_rounded,
                    size: 15,
                    color: cs.primary,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        w.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          height: 1.3,
                          fontWeight: cur ? FontWeight.w700 : FontWeight.w600,
                          color: cur ? cs.primary : cs.onSurface,
                        ),
                      ),
                      Row(
                        children: [
                          if (w.running > 0) ...[
                            Icon(
                              Icons.play_circle_rounded,
                              size: 12,
                              color: cs.primary,
                            ),
                            const SizedBox(width: 3),
                          ],
                          Expanded(
                            child: Text(
                              '${shortHome(w.cwd, _home)}'
                              '${count == 0 ? ' · 还没有会话' : ' · $count 个会话'}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: muted,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                // 右侧只给当前工作区挂标签;切换靠点开它下面的会话完成
                if (cur) ...[const SizedBox(width: 8), _tag(context, '当前')],
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 多选态的会话行:左侧换勾选圈,点按只改选中不改会话;
  /// 运行中的不可删(不参与选择),行高与普通行一致(28 内容 + 上下内距)
  Widget _sessPickRow(SessionInfo s, ColorScheme cs, BorderRadius radius) {
    final picked = _sel.contains(s.id);
    final pickable = !s.running;
    final dim = cs.onSurfaceVariant.withValues(alpha: 0.35);
    return _treeChild(
      child: Material(
        color: picked ? cs.primary.withValues(alpha: 0.10) : Colors.transparent,
        borderRadius: radius,
        child: InkWell(
          borderRadius: radius,
          onTap: pickable ? () => _toggleSel(s) : null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 28),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(6, _kSessPadV, 12, _kSessPadV),
              child: Row(
                children: [
                  Icon(
                    picked
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    size: 18,
                    color: picked
                        ? cs.primary
                        : (pickable ? cs.onSurfaceVariant : dim),
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      s.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.3,
                        fontWeight: picked ? FontWeight.w600 : FontWeight.w500,
                        color: picked ? cs.primary : cs.onSurface,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (s.running) ...[
                    Icon(
                      Icons.play_circle_rounded,
                      size: 14,
                      color: cs.primary,
                    ),
                    const SizedBox(width: 3),
                    Text(
                      '运行中',
                      style: TextStyle(
                        fontSize: T.fsMicro,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ] else
                    Text(
                      relTime(s.modified),
                      style: TextStyle(
                        fontSize: T.fsMicro,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _tag(BuildContext context, String text) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: cs.primary.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(T.rInner),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: T.fsMicro,
          fontWeight: FontWeight.w600,
          color: cs.primary,
        ),
      ),
    );
  }

  Widget _sessRow(SessionInfo s) {
    final cs = Theme.of(context).colorScheme;
    final cur = s.id == c.sessionId;
    final pinned = _pinned.contains(s.id);
    final accent = cur || s.running;
    final radius = BorderRadius.only(
      topRight: Radius.circular(T.rCard),
      bottomRight: Radius.circular(T.rCard),
    );
    if (_selecting) return _sessPickRow(s, cs, radius);
    return _treeChild(
      child: _slideDelete(
        key: ValueKey('sess-${s.id}'),
        onDismiss: () => _deleteOne(s),
        child: Material(
          color: cur ? cs.primary.withValues(alpha: 0.10) : Colors.transparent,
          borderRadius: radius,
          child: InkWell(
            borderRadius: radius,
            onTap: () => _resume(s),
            onLongPress: () => _actions(s),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(6, _kSessPadV, 2, _kSessPadV),
              child: Row(
                children: [
                  Icon(
                    s.running
                        ? Icons.play_circle_rounded
                        : pinned
                        ? Icons.push_pin_rounded
                        : Icons.chat_bubble_outline_rounded,
                    size: 15,
                    color: accent ? cs.primary : cs.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      s.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.3,
                        fontWeight: cur ? FontWeight.w600 : FontWeight.w500,
                        color: cur ? cs.primary : cs.onSurface,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    relTime(s.modified),
                    style: TextStyle(
                      fontSize: T.fsMicro,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 2),
                  if (cur)
                    _tag(context, '当前')
                  else
                    IconButton(
                      tooltip: '更多',
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(
                        minWidth: 36,
                        minHeight: 36,
                      ),
                      icon: Icon(
                        Icons.more_horiz_rounded,
                        size: 18,
                        color: cs.onSurfaceVariant,
                      ),
                      onPressed: () => _actions(s),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _loadingRow(WorkspaceInfo w) => _treeChild(
    child: const Padding(
      padding: EdgeInsets.fromLTRB(8, 14, 8, 14),
      child: Row(
        children: [
          SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          SizedBox(width: 10),
          Text('加载会话…', style: TextStyle(fontSize: T.fsMicro)),
        ],
      ),
    ),
  );

  Widget _errRow(WorkspaceInfo w) {
    final cs = Theme.of(context).colorScheme;
    return _treeChild(
      child: InkWell(
        borderRadius: BorderRadius.circular(T.rInner),
        onTap: () {
          setState(() => _wsErr.remove(w.cwd));
          _loadSessions(w.cwd);
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 12, 8, 12),
          child: Row(
            children: [
              Icon(Icons.error_outline_rounded, size: 16, color: cs.error),
              const SizedBox(width: 8),
              Text(
                '会话加载失败,点此重试',
                style: TextStyle(fontSize: T.fsMicro, color: cs.error),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _emptyRow(WorkspaceInfo w) {
    final cs = Theme.of(context).colorScheme;
    return _treeChild(
      child: InkWell(
        borderRadius: BorderRadius.circular(T.rInner),
        onTap: _selecting ? null : () => _switchTo(w),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 12, 8, 12),
          child: Row(
            children: [
              Icon(Icons.add_rounded, size: 16, color: cs.onSurfaceVariant),
              const SizedBox(width: 8),
              Text(
                _isTemp(w.cwd) ? '还没有临时会话 · 点此新建' : '还没有会话 · 切换过去开始新对话',
                style: TextStyle(
                  fontSize: T.fsMicro,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 会话子行缩进:结构只有工作区 → 会话两层,不画树线
  Widget _treeChild({required Widget child}) => Padding(
    padding: const EdgeInsets.only(left: _kSessIndent),
    child: child,
  );

  /// 左滑删除/移除:确认后不真的 dismiss(列表由我们自己更新)
  Widget _slideDelete({
    required Key key,
    required Future<void> Function() onDismiss,
    required Widget child,
    bool enabled = true,
  }) {
    if (!enabled) return child;
    final cs = Theme.of(context).colorScheme;
    return Dismissible(
      key: key,
      direction: DismissDirection.endToStart,
      confirmDismiss: (_) async {
        await onDismiss();
        return false;
      },
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        decoration: BoxDecoration(
          color: cs.errorContainer,
          borderRadius: BorderRadius.circular(T.rCard),
        ),
        child: Icon(Icons.delete_outline_rounded, color: cs.onErrorContainer),
      ),
      child: child,
    );
  }

  Widget _hiddenHeader(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(T.rInner),
      onTap: () => setState(() => _hiddenOpen = !_hiddenOpen),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 10, 4, 6),
        child: Row(
          children: [
            Icon(
              Icons.visibility_off_outlined,
              size: 18,
              color: cs.onSurfaceVariant,
            ),
            const SizedBox(width: 10),
            Text(
              '已隐藏 (${_hidden.length})',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: cs.onSurfaceVariant,
              ),
            ),
            const Spacer(),
            Icon(
              _hiddenOpen
                  ? Icons.expand_less_rounded
                  : Icons.expand_more_rounded,
              size: 20,
              color: cs.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }

  Widget _hiddenRow(BuildContext context, String cwd) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: p.fillSubtle,
        borderRadius: BorderRadius.circular(T.rCard),
        child: ListTile(
          contentPadding: const EdgeInsets.fromLTRB(14, 0, 4, 0),
          leading: CircleAvatar(
            radius: 12,
            backgroundColor: p.stroke,
            child: Icon(
              Icons.folder_off_outlined,
              size: 16,
              color: cs.onSurfaceVariant,
            ),
          ),
          title: Text(
            _basename(cwd),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 14, height: 1.3),
          ),
          subtitle: Text(
            shortHome(cwd, _home),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: T.fsMicro, color: cs.onSurfaceVariant),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton(
                onPressed: () => _setHidden([cwd], value: false),
                child: const Text('恢复'),
              ),
              IconButton(
                tooltip: '彻底删除',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  Icons.delete_forever_rounded,
                  size: 20,
                  color: cs.error,
                ),
                onPressed: () => _purgeHidden(cwd),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _footer(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final hairline = context.palette.hairline;
    if (_selecting) {
      return Container(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: hairline)),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(_kListPadH, 8, _kListPadH, 8),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: cs.error,
                  foregroundColor: cs.onError,
                ),
                onPressed: _sel.isEmpty ? null : _deleteSelected,
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                label: Text(_sel.isEmpty ? '删除' : '删除 (${_sel.length})'),
              ),
            ),
          ),
        ),
      );
    }
    return Container(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: hairline)),
      ),
      child: SafeArea(
        top: false,
        child: InkWell(
          onTap: _pickDir,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 12, 10),
            child: Row(
              children: [
                Icon(Icons.add_rounded, size: 22, color: cs.primary),
                const SizedBox(width: 8),
                Text(
                  '添加工作区',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: cs.primary,
                  ),
                ),
                const Spacer(),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 20,
                  color: cs.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 弹层关闭后保留的数据缓存:工作区列表 + 已加载的子会话列表 + 展开状态 + 隐藏记录。
/// 内存级(app 进程内),按 serverUrl 隔离;打开弹层先渲染缓存,再后台静默刷新。
class _TreeCache {
  final String apiIdent;
  String home = '';
  List<WorkspaceInfo> items = [];
  List<String> pins = [];
  List<String> hidden = [];
  final Map<String, List<SessionInfo>> sessions = {};
  final Map<String, String> wsErr = {};
  final Set<String> expanded = {};
  _TreeCache({required this.apiIdent});
}

/// 首次加载的占位:几条工作区形状的灰条,避免闪一下"空"
class _RowsSkeleton extends StatelessWidget {
  const _RowsSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    Widget bar(double w, double h, double r) => Container(
      width: w,
      height: h,
      decoration: BoxDecoration(
        color: p.fillHover,
        borderRadius: BorderRadius.circular(r),
      ),
    );
    return ListView(
      padding: const EdgeInsets.fromLTRB(_kListPadH, 0, _kListPadH, 8),
      children: [
        for (var i = 0; i < 6; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: _kGroupGap),
            child: Container(
              height: 44,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              decoration: BoxDecoration(
                color: p.fillSubtle,
                borderRadius: BorderRadius.circular(T.rCard),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [bar(120, 10, 5), bar(i.isEven ? 200 : 160, 8, 4)],
              ),
            ),
          ),
      ],
    );
  }
}

/// 重命名对话框:输入框自持 controller,弹层退场动画期间外部 dispose 不会炸到它
class _RenameDialog extends StatefulWidget {
  final String initial;
  const _RenameDialog({required this.initial});

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final TextEditingController _ctl = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('重命名会话'),
      content: TextField(
        controller: _ctl,
        autofocus: true,
        decoration: const InputDecoration(hintText: '会话名称'),
        onSubmitted: (v) => Navigator.pop(context, v),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _ctl.text),
          child: const Text('保存'),
        ),
      ],
    );
  }
}
