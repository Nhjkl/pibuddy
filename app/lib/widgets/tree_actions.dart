part of 'workspace_tree_sheet.dart';

/// 动作面:工作区(展开/切换/置顶)、会话(重命名/置顶/删除)、恢复会话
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

  void _wsActions(WorkspaceInfo w) {
    final cur = w.cwd == _cur;
    final temp = _TreeSheetState._isTemp(w.cwd);
    if (cur && temp) return; // 当前就是临时会话时没有可用动作
    Haptics.light();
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
          ],
        ),
      ),
    ).then((v) {
      if (v == null || !mounted) return;
      if (v == 'switch') {
        _switchTo(w);
      } else if (v == 'pin') {
        _togglePinWs(w);
      }
    });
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
    try {
      final cwd = s.cwd.isEmpty ? c.settings.cwd : s.cwd;
      await c.api!.delete(
        '/api/sessions/${s.id}?file=1&cwd=${Uri.encodeComponent(cwd)}',
      );
      if (!mounted) return;
      _refresh(() {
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
