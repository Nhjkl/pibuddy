part of 'workspace_tree_sheet.dart';

/// build 的子块:标题行、刷新钮、主体路由(骨架/错误/搜索/树)、底栏
extension _TreeLayout on _TreeSheetState {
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
            onPressed: () => _refresh(() {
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
