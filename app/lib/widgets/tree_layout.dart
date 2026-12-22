part of 'workspace_tree_sheet.dart';

/// build 的子块:标题行、刷新钮、主体路由(骨架/错误/树)、底栏
extension _TreeLayout on _TreeSheetState {
  Widget _header(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final showTemp =
        store.sessions.containsKey(ChatController.tempCwd) &&
        ((store.sessions[ChatController.tempCwd]?.isNotEmpty ?? false) ||
            c.temp);
    final totalWs = store.ordered.length + (showTemp ? 1 : 0);
    var totalSess = 0;
    for (final w in store.ordered) {
      totalSess += store.sessions[w.cwd]?.length ?? w.sessionCount;
    }
    if (showTemp) {
      totalSess += store.sessions[ChatController.tempCwd]?.length ?? 0;
    }
    final sub = TextStyle(fontSize: T.fsMicro, color: cs.onSurfaceVariant);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 8, 2),
      child: Row(
        children: [
          Icon(Icons.account_tree_outlined, size: 20, color: cs.primary),
          const SizedBox(width: 8),
          Text(
            '工作区 / 历史',
            style: const TextStyle(
              fontSize: T.fsRead,
              height: 1.3,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              store.loading ? '' : '$totalWs 个工作区 · $totalSess 个会话',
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
    if (store.refreshing) {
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
      onPressed: store.refresh,
    );
  }

  Widget _body(BuildContext context) {
    if (store.loading) return const _RowsSkeleton(key: ValueKey('loading'));
    if (store.error != null) {
      return Padding(
        key: const ValueKey('error'),
        padding: const EdgeInsets.only(bottom: 24),
        child: _errorView(context),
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
            onPressed: () {
              store
                ..loading = true
                ..error = null
                ..notify()
                ..reload();
            },
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('重试'),
          ),
        ],
      ),
    );
  }

  Widget _tree(BuildContext context) {
    final temp = store.tempWs;
    // 拉取失败时也必须露出伪节点:错误行挂在它下面,节点不可见就无从重试
    final showTemp =
        store.sessions.containsKey(temp.cwd) &&
            ((store.sessions[temp.cwd]?.isNotEmpty ?? false) || c.temp) ||
        store.wsErr.containsKey(temp.cwd);
    // 组与组之间隔 _kGroupGap;组内父卡与首个子行之间由 _wsNodes 留 _kChildGap
    final groups = <List<Widget>>[
      if (c.temp && showTemp) _wsNodes(temp),
      // 落在自管树里的工作区行不渲染:由对应树的折叠组承载(树列表没拉到时
      // hiddenByWorktree 回 false,回退平铺,不丢当前会话入口)
      for (final w in store.ordered)
        if (!store.hiddenByWorktree(w.cwd)) _wsNodes(w),
      if (!c.temp && showTemp) _wsNodes(temp),
    ];
    final children = <Widget>[];
    for (final g in groups) {
      if (children.isNotEmpty) {
        children.add(const SizedBox(height: _kGroupGap));
      }
      children.addAll(g);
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

  Widget _footer(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final hairline = context.palette.hairline;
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
                    fontSize: T.fsBody,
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
