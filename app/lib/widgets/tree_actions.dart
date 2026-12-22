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
    if (store.expanded.contains(w.cwd)) {
      store.loadSessions(w.cwd);
      // repo 工作区:worktree 列表随展开一起拉
      if (w.repo != null) store.loadWorktrees(w.repo!);
    }
  }

  /// worktree 折叠组头 tap:切换展开;展开时首拉该树名下会话(已缓存时内部早退)。
  /// 头行不再切目录:切换走长按菜单的「切换过去」或树内会话行
  void _toggleWt(WorktreeInfo wt) {
    Haptics.light();
    if (!store.expandedWt.remove(wt.path)) store.expandedWt.add(wt.path);
    store.notify();
    if (store.expandedWt.contains(wt.path)) store.loadSessions(wt.path);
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
            // git 工作区才有 worktree 入口(repo 为 null 的不出现)
            if (w.repo != null)
              ListTile(
                leading: const Icon(Icons.call_split_rounded),
                title: const Text('新建 worktree'),
                onTap: () => Navigator.pop(sheetCtx, 'newwt'),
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
      } else if (v == 'newwt') {
        _newWorktree(w);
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

  // ---------------- worktree 动作 ----------------

  /// worktree 行菜单:切换过去 / 重命名 / 合并回主检出 / 移除(动作码弹层,与 _wsActions 同款样板)
  void _wtActions(WorktreeInfo wt, WorkspaceInfo w) {
    Haptics.light();
    showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetCtx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.arrow_forward_rounded),
              title: const Text('切换过去'),
              onTap: () => Navigator.pop(sheetCtx, 'switchwt'),
            ),
            ListTile(
              leading: const Icon(Icons.edit_rounded),
              title: const Text('重命名'),
              onTap: () => Navigator.pop(sheetCtx, 'renamewt'),
            ),
            ListTile(
              leading: const Icon(Icons.merge_type_rounded),
              title: const Text('合并回主检出'),
              onTap: () => Navigator.pop(sheetCtx, 'mergewt'),
            ),
            ListTile(
              leading: const Icon(Icons.folder_off_rounded),
              title: const Text('移除 worktree'),
              onTap: () => Navigator.pop(sheetCtx, 'removewt'),
            ),
          ],
        ),
      ),
    ).then((v) {
      if (v == null || !mounted) return;
      if (v == 'switchwt') {
        Navigator.pop(context);
        if (wt.path != _cur) c.switchWorkspace(wt.path);
      } else if (v == 'renamewt') {
        _renameWorktree(wt, w);
      } else if (v == 'mergewt') {
        _mergeWorktree(wt, w.repo!);
      } else if (v == 'removewt') {
        _removeWorktree(wt, w.repo!);
      }
    });
  }

  /// 重命名 worktree:输入弹层预填现名 → POST rename → 成功强刷 worktree
  /// 缓存(服务端连目录与分支一起改名,行名字/分支/路径都换新)
  Future<void> _renameWorktree(WorktreeInfo wt, WorkspaceInfo w) async {
    final repo = w.repo;
    if (repo == null || !mounted) return;
    final newName = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetCtx) => Padding(
        // 键盘顶起输入弹层,别盖住输入框
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(sheetCtx).bottom,
        ),
        child: _WorktreeNameSheet(
          wsName: w.name,
          title: '重命名 worktree',
          submitLabel: '重命名',
          initialValue: wt.name,
          helper: '「${w.name}」下的 worktree;目录与分支一起改名',
        ),
      ),
    );
    if (newName == null || !mounted) return; // 取消
    try {
      await c.api!.post('/api/worktrees/rename', {
        'repo': repo,
        'name': wt.name,
        'newName': newName,
      });
      // 与 merge 同款刷新:行名字/分支/缓存路径都可能变,强拉 + 作废工作区列表
      await store.loadWorktrees(repo, force: true);
      store.reloadGate.invalidate();
      store.notify();
      if (mounted) toast(context, '已重命名为「$newName」', small: true);
    } on ApiException catch (e) {
      if (mounted) toast(context, _renameErrMsg(e), error: true, small: true);
    } catch (e) {
      if (mounted) toast(context, '重命名失败: $e', error: true, small: true);
    }
  }

  /// 合并回主检出:确认层(branch → repo + 预检提示)→ POST merge →
  /// 结果文案映射;成功强刷 worktree 缓存并作废工作区列表(分支永不自动删)
  Future<void> _mergeWorktree(WorktreeInfo wt, String repoTop) async {
    final ok = await confirmDialog(
      context,
      title: '合并回主检出',
      content:
          '「${wt.branch}」→ ${shortHome(repoTop, store.home)}\n'
          '合并前预检:两边都无未提交改动、目录无会话在干活;有冲突会自动回滚并提示。',
      action: '合并',
      destructive: false,
    );
    if (ok != true || !mounted) return;
    try {
      final r = await c.api!.post('/api/worktrees/merge', {
        'repo': repoTop,
        'name': wt.name,
      });
      // 成功后重拉:dirty 状态与 ahead/behind 都可能变;分支保留,行不会消失
      await store.loadWorktrees(repoTop, force: true);
      store.reloadGate.invalidate(); // 工作区列表下次打开重拉
      store.notify();
      if (mounted) {
        toast(
          context,
          r['upToDate'] == true ? '本就同步,无需合并(分支保留)' : '已合并(分支 ${wt.branch} 保留)',
          small: true,
        );
      }
    } on ApiException catch (e) {
      if (mounted) toast(context, _mergeErrMsg(e), error: true, small: true);
    } catch (e) {
      if (mounted) toast(context, '合并失败: $e', error: true, small: true);
    }
  }

  /// 新建 worktree:输入弹层(可空 = 服务端自动名)→ POST → 展开该工作区并重拉列表
  Future<void> _newWorktree(WorkspaceInfo w) async {
    final repo = w.repo;
    if (repo == null || !mounted) return;
    final name = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetCtx) => Padding(
        // 键盘顶起输入弹层,别盖住输入框
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(sheetCtx).bottom,
        ),
        child: _WorktreeNameSheet(wsName: w.name),
      ),
    );
    if (name == null || !mounted) return; // 取消
    try {
      await c.api!.post('/api/worktrees', {
        'repo': repo,
        if (name.isNotEmpty) 'name': name,
      });
      store.expanded.add(w.cwd);
      await store.loadWorktrees(repo, force: true);
      store.notify();
      if (mounted) toast(context, 'worktree 已创建', small: true);
    } on ApiException catch (e) {
      if (mounted) toast(context, _srvErrMsg(e), error: true, small: true);
    } catch (e) {
      if (mounted)
        toast(context, '创建 worktree 失败: $e', error: true, small: true);
    }
  }

  /// 移除 worktree:dirty 先确认(确认后带 force);成功乐观摘行;
  /// 409(占用)/400 toast 服务端 error 文案
  Future<void> _removeWorktree(WorktreeInfo wt, String repoTop) async {
    Haptics.light();
    if (wt.dirty) {
      final ok = await confirmDialog(
        context,
        title: '移除 worktree',
        content: '「${wt.name}」有未提交改动,移除后目录将删除(分支保留)。仍要移除?',
        action: '移除',
      );
      if (ok != true || !mounted) return;
    }
    try {
      await c.api!.post('/api/worktrees/remove', {
        'repo': repoTop,
        'name': wt.name,
        if (wt.dirty) 'force': true,
      });
      final list = store.worktrees[repoTop];
      if (list != null) {
        store.worktrees[repoTop] = list
            .where((x) => x.name != wt.name)
            .toList();
        store.notify();
      }
      // 乐观摘工作区行:只摘 cwd 精确等于 wt.path 的行;树内子路径的派生行不动,
      // 由服务端 remove 落盘后的派生缓存失效负责,下次拉取自消。失败不回滚,
      // 与上方摘 worktrees 行的乐观粒度一致(弹层重开即重拉)
      store.items = store.items.where((x) => x.cwd != wt.path).toList();
      store.expandedWt.remove(wt.path);
      store.sessions.remove(wt.path);
      store.rerank();
      store.notify();
      if (mounted) toast(context, '已移除「${wt.name}」', small: true);
    } on ApiException catch (e) {
      if (mounted) toast(context, _srvErrMsg(e), error: true, small: true);
    } catch (e) {
      if (mounted)
        toast(context, '移除 worktree 失败: $e', error: true, small: true);
    }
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

/// merge 结果码 → 人话;merge-conflict 附上冲突文件清单;其余回退服务端原文
String _mergeErrMsg(ApiException e) {
  try {
    final m = (jsonDecode(e.body) as Map).cast<String, dynamic>();
    switch (m['error']) {
      case 'worktree-dirty':
        return 'worktree 有未提交改动,先提交再合并';
      case 'main-dirty':
        return '主检出有未提交改动,先提交再合并';
      case 'occupied':
        return '有会话正在该目录干活,稍后再合';
      case 'merge-conflict':
        final files = ((m['files'] as List?) ?? const []).join('、');
        return '合并冲突${files.isEmpty ? '' : ': $files'},请到终端解决冲突';
      case 'abort-failed':
        return '冲突回滚失败,仓库可能卡在合并态,请到终端处理';
    }
  } catch (_) {}
  return _srvErrMsg(e);
}

/// rename 结果码 → 人话;其余回退服务端原文
String _renameErrMsg(ApiException e) {
  try {
    final m = (jsonDecode(e.body) as Map).cast<String, dynamic>();
    switch (m['error']) {
      case 'exists':
        return '同名 worktree 已存在';
      case 'attached':
        return '先把会话切走再改名';
      case 'occupied':
        return '有会话在跑,稍后再试';
      case 'bad-name':
        return '名字限16字内';
      case 'name-required':
        return '名字不能为空';
      case 'not-found':
        return 'worktree 不存在或已移除';
    }
  } catch (_) {}
  return _srvErrMsg(e);
}

/// 服务端错误体是 JSON 字符串,解析取 error 文案;解析失败回退 toString
String _srvErrMsg(ApiException e) {
  try {
    final m = (jsonDecode(e.body) as Map).cast<String, dynamic>();
    if (m['error'] is String && (m['error'] as String).isNotEmpty) {
      return m['error'] as String;
    }
  } catch (_) {}
  return '$e';
}

/// 新建/重命名 worktree 输入弹层:新建空名提交 = 服务端自动名;
/// 重命名预填现名。回车/提交返回名字,null = 取消
class _WorktreeNameSheet extends StatefulWidget {
  final String wsName; // 提示用:哪个工作区
  final String title; // 弹层标题
  final String submitLabel; // 提交键文案
  final String? initialValue; // 预填(重命名传现名)
  final String? helper; // 标题下的提示行;null = 新建流默认文案
  const _WorktreeNameSheet({
    required this.wsName,
    this.title = '新建 worktree',
    this.submitLabel = '创建',
    this.initialValue,
    this.helper,
  });

  @override
  State<_WorktreeNameSheet> createState() => _WorktreeNameSheetState();
}

class _WorktreeNameSheetState extends State<_WorktreeNameSheet> {
  // 首次访问时才取 widget.initialValue(late),预填重命名现名
  late final _ctrl = TextEditingController(text: widget.initialValue);

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() => Navigator.pop(context, _ctrl.text.trim());

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final helper = widget.helper ?? '「${widget.wsName}」下创建;留空自动建,首次干活后自动定名';
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.title,
              style: t.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: _kChildGap),
            Text(
              helper,
              style: t.textTheme.bodySmall?.copyWith(
                color: t.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: _kChildGap),
            TextField(
              controller: _ctrl,
              autofocus: true,
              decoration: const InputDecoration(hintText: 'worktree 名称'),
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: _kChildGap),
            FilledButton(onPressed: _submit, child: Text(widget.submitLabel)),
          ],
        ),
      ),
    );
  }
}
