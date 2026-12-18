part of 'workspace_tree_sheet.dart';

/// 数据面:工作区列表/子会话/临时会话的拉取与刷新;extension 放不了实例字段,状态全在 _TreeSheetState 上
extension _TreeLoad on _TreeSheetState {
  // ---------------- 数据 ----------------

  SessionInfo _mk(Map j, {bool temp = false}) =>
      SessionInfo.fromMap(j, temp: temp, cwdFallback: c.settings.cwd);

  void _rerank() => _ordered = orderWorkspaces(_items, _pins, c.recentCwds);

  /// [silent] = 有缓存在展示,失败时保留旧数据不弹整屏错误
  Future<void> _reload({bool silent = false}) async {
    final g = _reloadGate.begin();
    try {
      final r = await c.api!.get('/api/workspaces', {
        'recent': jsonEncode(c.recentCwds),
      });
      if (!mounted || !_reloadGate.isCurrent(g)) return; // 过期响应:丢弃,不写状态也不报错
      final home = (r['home'] ?? '') as String;
      _pins = _TreeSheetState._strs(r, 'pins');
      _home = home;
      if (home.isNotEmpty && home != c.serverHome) {
        c.serverHome = home;
        c.refresh();
      }
      // 临时目录不算工作区,只由末尾「临时会话」伪节点承载;旧服务端的 recent
      // 兜底没排除 tempCwd 时会把它回显成普通工作区行,这里兜底滤掉
      _items = [
        for (final j in ((r['workspaces'] as List?) ?? const []))
          if (!_TreeSheetState._isTemp((j['cwd'] ?? '') as String))
            WorkspaceInfo.fromJson((j as Map).cast<String, dynamic>()),
      ];
      // 当前目录刚切过去还没会话时,服务端派生列表里没有它:补一个占位节点
      // (临时目录不算工作区:settings.cwd 残留为 tempCwd 时不补;「临时会话」伪节点仅在 c.temp 或已有临时会话时显示)
      final cur = _cur;
      if (!c.temp &&
          !_TreeSheetState._isTemp(cur) &&
          !_items.any((w) => w.cwd == cur)) {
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
      if (!mounted || !_reloadGate.isCurrent(g)) {
        return; // 过期错误同样丢弃(_loading 归最新一轮所有)
      }
      if (silent && _items.isNotEmpty) return; // 静默刷新失败:继续用缓存
      _refresh(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  Future<void> _loadSessions(String cwd, {bool force = false}) async {
    if (!force && _sessions.containsKey(cwd)) return;
    final g = _sessionsGate.begin(cwd);
    _loadingWs.add(cwd);
    try {
      final r = await c.api!.get('/api/sessions', {'cwd': cwd});
      if (!mounted || !_sessionsGate.isCurrent(cwd, g)) return; // 过期响应:丢弃
      final list = [
        for (final j in ((r['sessions'] as List?) ?? const [])) _mk(j),
      ];
      _refresh(() {
        _sessions[cwd] = list;
        _wsErr.remove(cwd);
      });
    } catch (e) {
      if (!mounted || !_sessionsGate.isCurrent(cwd, g)) return; // 过期错误:丢弃
      _refresh(() => _wsErr[cwd] = '$e');
    } finally {
      // 只在最新一次完成时摘标记:被更新的请求超越时不摘,行内转圈由 _sessions/_wsErr 驱动
      if (_sessionsGate.isCurrent(cwd, g)) _loadingWs.remove(cwd);
    }
  }

  /// 临时会话 = tempCwd 下的 + 早期直接落在 /tmp 的,合并按时间倒序。
  /// 任一请求失败都算失败:保留旧列表,只写 _wsErr 交错误行重试(吞成空列表
  /// 会让节点显示「还没有临时会话」,断网时是误导)
  Future<void> _loadTemp() async {
    Future<(Map<String, dynamic>?, String?)> one(String cwd) async {
      try {
        return (await c.api!.get('/api/sessions', {'cwd': cwd}), null);
      } catch (e) {
        return (null, '$e');
      }
    }

    final g = _sessionsGate.begin(ChatController.tempCwd);
    final rs = await Future.wait([one(ChatController.tempCwd), one('/tmp')]);
    if (!mounted || !_sessionsGate.isCurrent(ChatController.tempCwd, g)) {
      return; // 过期结果:丢弃
    }
    final errs = [for (final (_, e) in rs) ?e];
    if (errs.isNotEmpty) {
      _refresh(() => _wsErr[ChatController.tempCwd] = errs.first);
      return;
    }
    final list = [
      for (final (r, _) in rs)
        for (final j in ((r?['sessions'] as List?) ?? const []))
          _mk(j, temp: true),
    ];
    list.sort((a, b) => b.modified.compareTo(a.modified));
    _refresh(() {
      _sessions[ChatController.tempCwd] = list;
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
