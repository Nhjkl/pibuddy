part of 'workspace_tree_sheet.dart';

/// 数据面:置顶存取、工作区列表/子会话/临时会话的拉取与刷新;extension 放不了实例字段,状态全在 _TreeSheetState 上
extension _TreeLoad on _TreeSheetState {
  // ---------------- 数据 ----------------

  Future<void> _loadPins() async {
    final pinned = await Store.instance.getStringList(K.pinnedSessions);
    if (!mounted) return;
    _refresh(() {
      _pinned = {...?pinned};
      // 置顶决定子列表分组, pins 可能晚于列表到达:到齐后重排一次
      _sessions.updateAll((_, v) => _sortSess(v));
    });
  }

  Future<void> _savePins() async {
    await Store.instance.setStringList(K.pinnedSessions, _pinned.toList());
  }

  /// 置顶在前(保持存储顺序),其余维持服务端的 modified 倒序
  List<SessionInfo> _sortSess(List<SessionInfo> list) => [
    ...list.where((s) => _pinned.contains(s.id)),
    ...list.where((s) => !_pinned.contains(s.id)),
  ];

  SessionInfo _mk(Map j, {bool temp = false}) =>
      SessionInfo.fromMap(j, temp: temp);

  void _rerank() => _ordered = orderWorkspaces(_items, _pins, c.recentCwds);

  /// [silent] = 有缓存在展示,失败时保留旧数据不弹整屏错误
  Future<void> _reload({bool silent = false}) async {
    try {
      final r = await c.api!.get('/api/workspaces', {
        'recent': jsonEncode(c.recentCwds),
      });
      if (!mounted) return;
      final home = (r['home'] ?? '') as String;
      _pins = _TreeSheetState._strs(r, 'pins');
      _hidden = _TreeSheetState._strs(r, 'hidden');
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
      _refresh(() => _loading = false);
      if (!_TreeSheetState._isTemp(cur)) _loadSessions(cur);
    } catch (e) {
      if (!mounted) return;
      if (silent && _items.isNotEmpty) return; // 静默刷新失败:继续用缓存
      _refresh(() {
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
      _refresh(() {
        _sessions[cwd] = _sortSess(list);
        _wsErr.remove(cwd);
      });
    } catch (e) {
      if (!mounted) return;
      _refresh(() => _wsErr[cwd] = '$e');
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
    _refresh(() {
      _sessions[ChatController.tempCwd] = _sortSess(list);
      _wsErr.remove(ChatController.tempCwd);
    });
  }

  /// 手动刷新:重拉工作区 + 所有已加载的子列表 + 临时会话,期间按钮转圈
  Future<void> _manualRefresh() async {
    if (_refreshing) return;
    Haptics.light();
    _refresh(() {
      _refreshing = true;
      _error = null;
    });
    final cwds = [
      for (final cwd in _sessions.keys)
        if (!_TreeSheetState._isTemp(cwd)) cwd,
    ];
    await Future.wait<void>([
      _reload(silent: true),
      for (final cwd in cwds) _loadSessions(cwd, force: true),
      _loadTemp(),
    ]);
    if (!mounted) return;
    _refresh(() => _refreshing = false);
  }
}
