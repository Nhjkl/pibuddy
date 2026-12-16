part of 'workspace_tree_sheet.dart';

/// 动作面:工作区(展开/切换/置顶/移除)、会话(长按删除)、恢复会话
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

  /// 从列表移除:服务端只记 hidden,目录与会话文件不动;「添加工作区」选回即恢复。
  /// 乐观更新,失败回滚三个容器(列表/展开态/子会话缓存)
  Future<void> _hideWs(WorkspaceInfo w) async {
    final beforeItems = _items;
    final beforeExpanded = Set<String>.of(_expanded);
    final beforeSessions = Map<String, List<SessionInfo>>.of(_sessions);
    _refresh(() {
      _items = [
        for (final it in _items)
          if (it.cwd != w.cwd) it,
      ];
      _expanded.remove(w.cwd);
      _sessions.remove(w.cwd);
      _rerank();
    });
    try {
      await c.api!.post('/api/workspaces/hide', {
        'cwd': w.cwd,
        'hidden': true,
      });
      if (!mounted) return;
      toast(context, '已移除「${w.name}」· 想再看时用「添加工作区」选回它', small: true);
    } catch (e) {
      if (!mounted) return;
      _refresh(() {
        _items = beforeItems;
        _expanded
          ..clear()
          ..addAll(beforeExpanded);
        _sessions
          ..clear()
          ..addAll(beforeSessions);
        _rerank();
      });
      c.error('移除失败: $e');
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
            // 当前工作区不提供移除:列表会为当前目录补占位节点,移了也会被补回来
            if (!cur && !temp)
              ListTile(
                leading: const Icon(Icons.folder_off_rounded),
                title: const Text('从列表移除'),
                onTap: () => Navigator.pop(sheetCtx, 'hide'),
              ),
          ],
        ),
      ),
    ).then((v) {
      if (v == null || !mounted) return;
      if (v == 'switch') {
        _switchTo(w);
      } else if (v == 'hide') {
        _hideWs(w);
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
            CwdPicker(settings: c.settings, initial: c.settings.cwd),
      ),
    );
    if (dir == null || dir.trim().isEmpty) return;
    final target = dir.trim(); // 与 switchWorkspace 的 trim 保持一致
    // 选中的就是临时目录:它不算工作区,等价于新建临时会话(不进 recent、
    // 不改 settings.cwd,也无需解除移除)
    if (target == ChatController.tempCwd) {
      if (!c.temp) await c.newSession(temp: true); // 已在临时会话里就原地不动
      return;
    }
    // 解除移除的唯一入口在这里:switchWorkspace 不解除(启动恢复/编辑服务器也走它);
    // fire-and-forget:失败只记错误日志,不拦切换、不 toast 打断
    unawaited(() async {
      try {
        await c.api!.post('/api/workspaces/hide', {
          'cwd': target,
          'hidden': false,
        });
      } catch (e) {
        ErrorLog.add('解除移除失败: $e');
      }
    }());
    await c.switchWorkspace(target);
  }

  // ---------------- 会话动作 ----------------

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
