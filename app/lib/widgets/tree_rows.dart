part of 'workspace_tree_sheet.dart';

/// 行渲染:工作区行、会话行(含多选态)、加载/出错/空占位行、左滑删除壳、已隐藏区
extension _TreeRows on _TreeSheetState {
  /// 会话行标题:选中态主色加粗,其余 onSurface(多选行/工作区行共用)
  Expanded _sessionTitle(String name, bool picked) {
    final cs = Theme.of(context).colorScheme;
    return Expanded(
      child: Text(
        name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 13,
          height: 1.3,
          fontWeight: picked ? FontWeight.w600 : FontWeight.w500,
          color: picked ? cs.primary : cs.onSurface,
        ),
      ),
    );
  }

  List<Widget> _wsNodes(WorkspaceInfo w) {
    final open = _expanded.contains(w.cwd);
    final list = _sessions[w.cwd];
    final nodes = <Widget>[_wsRow(w, open)];
    if (!open) return nodes;
    if (list == null) {
      nodes.add(_wsErr.containsKey(w.cwd) ? _errRow(w) : _loadingRow(w));
    } else if (list.isEmpty) {
      nodes.add(_emptyRow(w));
    } else {
      for (var i = 0; i < list.length; i++) {
        nodes.add(_sessRow(list[i]));
      }
    }
    return nodes;
  }

  Widget _wsRow(WorkspaceInfo w, bool open) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final cur = w.cwd == _cur;
    final temp = _TreeSheetState._isTemp(w.cwd);
    final pinned = _pins.contains(w.cwd);
    final count = _sessions[w.cwd]?.length ?? w.sessionCount;
    final muted = TextStyle(fontSize: T.fsMicro, color: cs.onSurfaceVariant);
    final radius = BorderRadius.circular(T.rCard);
    return _slideDelete(
      key: ValueKey('ws-${w.cwd}'),
      enabled: !cur && !pinned && !temp,
      onDismiss: () => _askRemove(w),
      child: Material(
        color: cur ? cs.primary.withValues(alpha: 0.10) : p.fillSubtle,
        borderRadius: radius,
        child: InkWell(
          borderRadius: radius,
          onTap: () => _toggleWs(w),
          onLongPress: () => _wsActions(w),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(6, _kWsPadV, 10, _kWsPadV),
            child: Row(
              children: [
                AnimatedRotation(
                  turns: open ? 0.25 : 0,
                  duration: T.durBase,
                  curve: T.curve,
                  child: Icon(
                    Icons.chevron_right_rounded,
                    size: 20,
                    color: cs.onSurfaceVariant,
                  ),
                ),
                CircleAvatar(
                  radius: 12,
                  backgroundColor: cs.primary.withValues(alpha: 0.10),
                  child: Icon(
                    temp
                        ? Icons.bolt_rounded
                        : pinned
                        ? Icons.push_pin_rounded
                        : Icons.folder_rounded,
                    size: 15,
                    color: cs.primary,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        w.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          height: 1.3,
                          fontWeight: cur ? FontWeight.w700 : FontWeight.w600,
                          color: cur ? cs.primary : cs.onSurface,
                        ),
                      ),
                      Row(
                        children: [
                          if (w.running > 0) ...[
                            Icon(
                              Icons.play_circle_rounded,
                              size: 12,
                              color: cs.primary,
                            ),
                            const SizedBox(width: 3),
                          ],
                          Expanded(
                            child: Text(
                              '${shortHome(w.cwd, _home)}'
                              '${count == 0 ? ' · 还没有会话' : ' · $count 个会话'}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: muted,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                // 右侧只给当前工作区挂标签;切换靠点开它下面的会话完成
                if (cur) ...[const SizedBox(width: 8), _tag(context, '当前')],
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 多选态的会话行:左侧换勾选圈,点按只改选中不改会话;
  /// 运行中的不可删(不参与选择),行高与普通行一致(28 内容 + 上下内距)
  Widget _sessPickRow(SessionInfo s, ColorScheme cs, BorderRadius radius) {
    final picked = _sel.contains(s.id);
    final pickable = !s.running;
    final dim = cs.onSurfaceVariant.withValues(alpha: 0.35);
    return _treeChild(
      child: Material(
        color: picked ? cs.primary.withValues(alpha: 0.10) : Colors.transparent,
        borderRadius: radius,
        child: InkWell(
          borderRadius: radius,
          onTap: pickable ? () => _toggleSel(s) : null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 28),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(6, _kSessPadV, 12, _kSessPadV),
              child: Row(
                children: [
                  Icon(
                    picked
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    size: 18,
                    color: picked
                        ? cs.primary
                        : (pickable ? cs.onSurfaceVariant : dim),
                  ),
                  const SizedBox(width: 5),
                  _sessionTitle(s.name, picked),
                  const SizedBox(width: 8),
                  if (s.running) ...[
                    Icon(
                      Icons.play_circle_rounded,
                      size: 14,
                      color: cs.primary,
                    ),
                    const SizedBox(width: 3),
                    Text(
                      '运行中',
                      style: TextStyle(
                        fontSize: T.fsMicro,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ] else
                    Text(
                      relTime(s.modified),
                      style: TextStyle(
                        fontSize: T.fsMicro,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _tag(BuildContext context, String text) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: cs.primary.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(T.rInner),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: T.fsMicro,
          fontWeight: FontWeight.w600,
          color: cs.primary,
        ),
      ),
    );
  }

  Widget _sessRow(SessionInfo s) {
    final cs = Theme.of(context).colorScheme;
    final cur = s.id == c.sessionId;
    final pinned = _pinned.contains(s.id);
    final accent = cur || s.running;
    final radius = BorderRadius.only(
      topRight: Radius.circular(T.rCard),
      bottomRight: Radius.circular(T.rCard),
    );
    if (_selecting) {
      return _Dissolving(dying: _dying.contains(s.id), child: _sessPickRow(s, cs, radius));
    }
    return _Dissolving(
      dying: _dying.contains(s.id),
      child: _treeChild(
      child: _slideDelete(
        key: ValueKey('sess-${s.id}'),
        onDismiss: () => _deleteOne(s),
        child: Material(
          color: cur ? cs.primary.withValues(alpha: 0.10) : Colors.transparent,
          borderRadius: radius,
          child: InkWell(
            borderRadius: radius,
            onTap: () => _resume(s),
            onLongPress: () => _actions(s),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(6, _kSessPadV, 2, _kSessPadV),
              child: Row(
                children: [
                  Icon(
                    s.running
                        ? Icons.play_circle_rounded
                        : pinned
                        ? Icons.push_pin_rounded
                        : Icons.chat_bubble_outline_rounded,
                    size: 15,
                    color: accent ? cs.primary : cs.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  _sessionTitle(s.name, cur),
                  const SizedBox(width: 8),
                  Text(
                    relTime(s.modified),
                    style: TextStyle(
                      fontSize: T.fsMicro,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 2),
                  if (cur)
                    _tag(context, '当前')
                  else
                    IconButton(
                      tooltip: '更多',
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(
                        minWidth: 36,
                        minHeight: 36,
                      ),
                      icon: Icon(
                        Icons.more_horiz_rounded,
                        size: 18,
                        color: cs.onSurfaceVariant,
                      ),
                      onPressed: () => _actions(s),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    ));
  }

  Widget _loadingRow(WorkspaceInfo w) => _treeChild(
    child: const Padding(
      padding: EdgeInsets.fromLTRB(8, 14, 8, 14),
      child: Row(
        children: [
          SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          SizedBox(width: 10),
          Text('加载会话…', style: TextStyle(fontSize: T.fsMicro)),
        ],
      ),
    ),
  );

  Widget _errRow(WorkspaceInfo w) {
    final cs = Theme.of(context).colorScheme;
    return _treeChild(
      child: InkWell(
        borderRadius: BorderRadius.circular(T.rInner),
        onTap: () {
          _refresh(() => _wsErr.remove(w.cwd));
          _loadSessions(w.cwd);
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 12, 8, 12),
          child: Row(
            children: [
              Icon(Icons.error_outline_rounded, size: 16, color: cs.error),
              const SizedBox(width: 8),
              Text(
                '会话加载失败,点此重试',
                style: TextStyle(fontSize: T.fsMicro, color: cs.error),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _emptyRow(WorkspaceInfo w) {
    final cs = Theme.of(context).colorScheme;
    return _treeChild(
      child: InkWell(
        borderRadius: BorderRadius.circular(T.rInner),
        onTap: _selecting ? null : () => _switchTo(w),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 12, 8, 12),
          child: Row(
            children: [
              Icon(Icons.add_rounded, size: 16, color: cs.onSurfaceVariant),
              const SizedBox(width: 8),
              Text(
                _TreeSheetState._isTemp(w.cwd)
                    ? '还没有临时会话 · 点此新建'
                    : '还没有会话 · 切换过去开始新对话',
                style: TextStyle(
                  fontSize: T.fsMicro,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 会话子行缩进:结构只有工作区 → 会话两层,不画树线
  Widget _treeChild({required Widget child}) => Padding(
    padding: const EdgeInsets.only(left: _kSessIndent),
    child: child,
  );

  /// 左滑删除/移除:确认后不真的 dismiss(列表由我们自己更新)
  Widget _slideDelete({
    required Key key,
    required Future<void> Function() onDismiss,
    required Widget child,
    bool enabled = true,
  }) {
    if (!enabled) return child;
    final cs = Theme.of(context).colorScheme;
    return Dismissible(
      key: key,
      direction: DismissDirection.endToStart,
      confirmDismiss: (_) async {
        await onDismiss();
        return false;
      },
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        decoration: BoxDecoration(
          color: cs.errorContainer,
          borderRadius: BorderRadius.circular(T.rCard),
        ),
        child: Icon(Icons.delete_outline_rounded, color: cs.onErrorContainer),
      ),
      child: child,
    );
  }

  Widget _hiddenHeader(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(T.rInner),
      onTap: () => _refresh(() => _hiddenOpen = !_hiddenOpen),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 10, 4, 6),
        child: Row(
          children: [
            Icon(
              Icons.visibility_off_outlined,
              size: 18,
              color: cs.onSurfaceVariant,
            ),
            const SizedBox(width: 10),
            Text(
              '已隐藏 (${_hidden.length})',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: cs.onSurfaceVariant,
              ),
            ),
            const Spacer(),
            Icon(
              _hiddenOpen
                  ? Icons.expand_less_rounded
                  : Icons.expand_more_rounded,
              size: 20,
              color: cs.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }

  Widget _hiddenRow(BuildContext context, String cwd) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: p.fillSubtle,
        borderRadius: BorderRadius.circular(T.rCard),
        child: ListTile(
          contentPadding: const EdgeInsets.fromLTRB(14, 0, 4, 0),
          leading: CircleAvatar(
            radius: 12,
            backgroundColor: p.stroke,
            child: Icon(
              Icons.folder_off_outlined,
              size: 16,
              color: cs.onSurfaceVariant,
            ),
          ),
          title: Text(
            _TreeSheetState._basename(cwd),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 14, height: 1.3),
          ),
          subtitle: Text(
            shortHome(cwd, _home),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: T.fsMicro, color: cs.onSurfaceVariant),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton(
                onPressed: () => _setHidden([cwd], value: false),
                child: const Text('恢复'),
              ),
              IconButton(
                tooltip: '彻底删除',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  Icons.delete_forever_rounded,
                  size: 20,
                  color: cs.error,
                ),
                onPressed: () => _purgeHidden(cwd),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
