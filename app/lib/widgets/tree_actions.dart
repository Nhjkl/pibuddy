part of 'workspace_tree_sheet.dart';

/// 动作面:工作区(展开/切换/置顶/隐藏/移除)、会话(重命名/置顶/删除)、批量多选删除、恢复会话
extension _TreeActions on _TreeSheetState {
  // ---------------- 工作区动作 ----------------

  void _toggleWs(WorkspaceInfo w) {
    Haptics.light();
    _refresh(() {
      if (!_expanded.remove(w.cwd)) _expanded.add(w.cwd);
    });
    if (_expanded.contains(w.cwd)) _loadSessions(w.cwd);
  }

  void _switchTo(WorkspaceInfo w) {
    Navigator.pop(context);
    if (w.cwd == _cur) return;
    if (_TreeSheetState._isTemp(w.cwd)) {
      c.newSession(temp: true);
      return;
    }
    c.switchWorkspace(w.cwd);
  }

  Future<void> _togglePinWs(WorkspaceInfo w) async {
    final target = !_pins.contains(w.cwd);
    final before = _pins;
    _refresh(() {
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
      _refresh(() {
        _pins = _TreeSheetState._strs(r, 'pins');
        _rerank();
      });
    } catch (e) {
      if (!mounted) return;
      _refresh(() {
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
      _pins = _TreeSheetState._strs(r, 'pins');
      _hidden = _TreeSheetState._strs(r, 'hidden');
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
    final temp = _TreeSheetState._isTemp(w.cwd);
    final pinned = _pins.contains(w.cwd);
    showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetCtx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 切换工作区不单设入口:点开哪个会话,当前工作区就跟着切过去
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
    final name = _TreeSheetState._basename(cwd);
    final ok = await confirmDialog(
      context,
      title: '彻底删除「$name」?',
      content: '删除该目录下所有会话文件(运行中的保留),并抹掉客户端对它的记忆。',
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
            CwdPicker(
              settings: c.settings,
              initial: c.settings.cwd,
              recents: c.recentCwds,
            ),
      ),
    );
    if (dir != null && dir.trim().isNotEmpty) await c.switchWorkspace(dir);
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
    _refresh(() {
      if (!_pinned.remove(s.id)) _pinned.add(s.id);
      _sessions.updateAll((_, v) => _sortSess(v));
    });
    _savePins();
  }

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
      _refresh(() {
        _sessions.updateAll(
          (_, v) => [
            for (final x in v) x.id == s.id ? x.copyWith(name: name) : x,
          ],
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
    final ok = await confirmDialog(
      context,
      title: '删除会话',
      content: '删除「${s.name}」?此操作不可恢复。',
    );
    if (ok != true || !mounted) return;
    Haptics.alert();
    _refresh(() => _dying.add(s.id)); // 先播消散;接口与动画并行,都收尾了才移除数据
    final settled = Future<void>.delayed(T.durDissolve);
    try {
      final cwd = s.cwd.isEmpty ? c.settings.cwd : s.cwd;
      await c.api!.delete(
        '/api/sessions/${s.id}?file=1&cwd=${Uri.encodeComponent(cwd)}',
      );
      await settled; // 高度塌缩归零后再移除,邻行不跳变
      if (!mounted) return;
      _refresh(() {
        _dying.remove(s.id);
        _sessions.updateAll((_, v) => v.where((x) => x.id != s.id).toList());
      });
      if (s.id == c.sessionId) {
        Navigator.pop(context);
        c.clearAfterDelete();
      }
    } catch (e) {
      ErrorLog.add('delete failed: $e');
      if (!mounted) return;
      _refresh(() => _dying.remove(s.id)); // 删失败:行从消散中复原
      toast(context, '删除「${s.name}」失败', error: true);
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
    _refresh(() {
      _selecting = true;
      if (!s.running) _sel.add(s.id);
    });
  }

  void _exitSelect() {
    Haptics.light();
    _refresh(() {
      _selecting = false;
      _sel.clear();
    });
  }

  void _toggleSel(SessionInfo s) {
    Haptics.light();
    _refresh(() {
      if (!_sel.remove(s.id)) _sel.add(s.id);
    });
  }

  /// 全选已是全选时反选清空,否则补齐
  void _toggleSelAll() {
    Haptics.light();
    final all = _selCandidates();
    _refresh(() {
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
    final ok = await confirmDialog(
      context,
      title: '删除 ${list.length} 个会话?',
      content: '将删除所选会话的全部记录,此操作不可恢复。',
    );
    if (ok != true || !mounted) return;
    Haptics.alert();
    _refresh(() {
      // 先整体播消散并退出多选(行恢复普通样式散掉);接口并行,动画收尾后才移除数据
      _dying.addAll(list.map((s) => s.id));
      _selecting = false;
      _sel.clear();
    });
    final settled = Future<void>.delayed(T.durDissolve);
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
    await settled;
    if (!mounted) return;
    _refresh(() {
      _sessions.updateAll(
        (_, v) => v.where((x) => !gone.contains(x.id)).toList(),
      );
      // 删掉的随行移出 dying;失败的撒掉标记,行从消散中复原
      _dying.removeAll(list.map((s) => s.id));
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
}
