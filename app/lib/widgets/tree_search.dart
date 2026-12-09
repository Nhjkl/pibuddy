part of 'workspace_tree_sheet.dart';

/// 搜索:输入框 + 跨工作区命中分组 + 结果列表(首次输入时自动拉全部子列表)
extension _TreeSearch on _TreeSheetState {
  void _onQuery(String v) {
    _refresh(() => _query = v);
    if (v.trim().isEmpty) return;
    // 搜索跨工作区:把还没拉的子列表都拉起来
    for (final w in _ordered) {
      _loadSessions(w.cwd);
    }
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
            _TreeSheetState._isTemp(w.cwd)
                ? Icons.bolt_rounded
                : Icons.folder_rounded,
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
}
