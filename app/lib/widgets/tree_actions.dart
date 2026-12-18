part of 'workspace_tree_sheet.dart';

/// 动作面:工作区(展开/切换/置顶/移除)、会话(长按删除)、恢复会话。
/// 一次性用户动作的请求留在 UI 侧,成功后的状态写走 store(与
/// agent_manage_page 的 _adopt 语义一致:POST 结果比在途 GET 新,先作废之)
extension _TreeActions on _TreeSheetState {
  // ---------------- 工作区动作 ----------------

  void _toggleWs(WorkspaceInfo w) {
    Haptics.light();
    if (!store.expanded.remove(w.cwd)) store.expanded.add(w.cwd);
    store.notify();
    if (store.expanded.contains(w.cwd)) store.loadSessions(w.cwd);
  }

  void _switchTo(WorkspaceInfo w) {
    Navigator.pop(context);
    if (w.cwd == _cur) return;
    if (WorkspaceTreeStore.isTemp(w.cwd)) {
      c.newSession(temp: true);
      return;
    }
    c.switchWorkspace(w.cwd);
  }

  Future<void> _togglePinWs(WorkspaceInfo w) async {
    final target = !store.pins.contains(w.cwd);
    final before = store.pins;
    store.pins = target
        ? [w.cwd, ...store.pins.where((p) => p != w.cwd)]
        : store.pins.where((p) => p != w.cwd).toList();
    store.rerank();
    store.notify();
    try {
      final r = await c.api!.post('/api/workspaces/pin', {
        'cwd': w.cwd,
        'pinned': target,
      });
      store.reloadGate.invalidate();
      store.pins = WorkspaceTreeStore.strs(r, 'pins');
      store.rerank();
      store.notify();
    } catch (e) {
      store.pins = before;
      store.rerank();
      store.notify();
      if (mounted) c.error('置顶失败: $e');
    }
  }

  /// 从列表移除:服务端只记 hidden,目录与会话文件不动;「添加工作区」选回即恢复。
  /// 乐观更新,失败回滚三个容器(列表/展开态/子会话缓存)
  Future<void> _hideWs(WorkspaceInfo w) async {
    final beforeItems = store.items;
    final beforeExpanded = Set<String>.of(store.expanded);
    final beforeSessions = Map<String, List<SessionInfo>>.of(store.sessions);
    store.items = [
      for (final it in store.items)
        if (it.cwd != w.cwd) it,
    ];
    store.expanded.remove(w.cwd);
    store.sessions.remove(w.cwd);
    store.rerank();
    store.notify();
    try {
      await c.api!.post('/api/workspaces/hide', {'cwd': w.cwd, 'hidden': true});
      // 服务端已 hidden:此工作区的在途 GET 晚到会把行带回列表,作废之
      store.reloadGate.invalidate();
      store.sessionsGate.invalidate(w.cwd);
      if (mounted) {
        toast(context, '已移除「${w.name}」· 想再看时用「添加工作区」选回它', small: true);
      }
    } catch (e) {
      store.items = beforeItems;
      store.expanded
        ..clear()
        ..addAll(beforeExpanded);
      store.sessions
        ..clear()
        ..addAll(beforeSessions);
      store.rerank();
      store.notify();
      if (mounted) c.error('移除失败: $e');
    }
  }

  void _wsActions(WorkspaceInfo w) {
    final cur = w.cwd == _cur;
    final temp = WorkspaceTreeStore.isTemp(w.cwd);
    if (cur && temp) return; // 当前就是临时会话时没有可用动作
    Haptics.light();
    final pinned = store.pins.contains(w.cwd);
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
      await c.api!.delete(
        '/api/sessions/${s.id}?file=1&cwd=${Uri.encodeComponent(s.cwd)}',
      );
      // 删除落在缓存上(与弹层开关无关),已加载的子列表同步去掉该会话
      store.sessions.updateAll((_, v) => v.where((x) => x.id != s.id).toList());
      store.notify();
      if (s.id == c.sessionId && mounted) {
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
    unawaited(c.resumeSession(s));
  }
}
