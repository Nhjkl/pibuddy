part of 'workspace_tree_sheet.dart';

/// 行渲染:工作区行、会话行、加载/出错/空占位行
extension _TreeRows on _TreeSheetState {
  /// 会话行标题:选中态主色加粗,其余 onSurface
  Expanded _sessionTitle(String name, bool picked) {
    final cs = Theme.of(context).colorScheme;
    return Expanded(
      child: Text(
        name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: T.fsLabel,
          height: 1.3,
          fontWeight: picked ? FontWeight.w600 : FontWeight.w500,
          color: picked ? cs.primary : cs.onSurface,
        ),
      ),
    );
  }

  List<Widget> _wsNodes(WorkspaceInfo w) {
    final open = store.expanded.contains(w.cwd);
    final list = store.sessions[w.cwd];
    final nodes = <Widget>[_wsRow(w, open)];
    if (!open) return nodes;
    nodes.add(const SizedBox(height: _kChildGap));
    if (list == null) {
      nodes.add(store.wsErr.containsKey(w.cwd) ? _errRow(w) : _loadingRow(w));
    } else if (list.isEmpty) {
      nodes.add(_emptyRow(w));
    } else {
      for (var i = 0; i < list.length; i++) {
        nodes.add(_sessRow(list[i]));
      }
    }
    // git 工作区:会话行之后追加 worktree 区块(拉取失败/未就绪也不吞会话列表)
    if (w.repo != null) _appendWorktreeNodes(nodes, w);
    return nodes;
  }

  /// worktree 区块:小节头 + 行(或加载/出错占位);未拉到数据不出空块
  void _appendWorktreeNodes(List<Widget> nodes, WorkspaceInfo w) {
    final repo = w.repo!;
    final wts = store.worktrees[repo];
    final hasRows = wts != null && wts.isNotEmpty;
    // 与 sessions 区块优先级一致:有缓存行照常渲染,一次瞬时失败不把整个区块顶成错误行;
    // 仅当无行可画(wts 为 null/空)且 wtErr 有值时才显错误行(tap 重拉)
    if (wts != null && wts.isEmpty && !store.wtErr.containsKey(repo))
      return; // 没有 worktree:不出块
    nodes.add(_wtHeader());
    if (hasRows) {
      for (final wt in wts) {
        nodes.add(_wtRow(w, wt));
      }
    } else if (store.wtErr.containsKey(repo)) {
      nodes.add(_wtErrRow(w));
    } else {
      nodes.add(_wtLoadingRow());
    }
  }

  Widget _wtHeader() => Padding(
    padding: const EdgeInsets.fromLTRB(_kSessIndent + 8, 2, 8, 2),
    child: Text(
      'worktree',
      style: TextStyle(
        fontSize: T.fsMicro,
        fontWeight: FontWeight.w600,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );

  /// worktree 行:tap 切到该目录,long-press 移除(dirty 时先确认带 force)
  Widget _wtRow(WorkspaceInfo w, WorktreeInfo wt) {
    final cs = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(T.rCard);
    return _treeChild(
      child: Material(
        color: Colors.transparent,
        borderRadius: radius,
        child: InkWell(
          borderRadius: radius,
          onTap: () {
            Navigator.pop(context);
            c.switchWorkspace(wt.path);
          },
          // long-press 出菜单:合并回主检出 / 移除
          onLongPress: () => _wtActions(wt, w),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, _kSessPadV, 10, _kSessPadV),
            child: Row(
              children: [
                Icon(
                  Icons.call_split_rounded,
                  size: 15,
                  color: cs.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 名字旁的小标要贴着名字而不是靠右:Flexible 让名字短时
                      // tag 跟在文字后面,名字长时才被压缩换 ellipsis
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              wt.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: T.fsLabel,
                                height: 1.3,
                                fontWeight: FontWeight.w500,
                                color: cs.onSurface,
                              ),
                            ),
                          ),
                          // 延迟命名:wt-tmp- 前缀 = 自动名还没定,长按可重命名
                          if (wt.name.startsWith('wt-tmp-')) ...[
                            const SizedBox(width: 6),
                            _tag(context, '待定名', muted: true),
                          ],
                        ],
                      ),
                      Text(
                        wt.branch,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: T.fsMicro,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (wt.dirty) ...[
                  const SizedBox(width: 8),
                  Icon(Icons.circle, size: 8, color: cs.error),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _wtLoadingRow() => _treeChild(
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
          Text('加载 worktree…', style: TextStyle(fontSize: T.fsMicro)),
        ],
      ),
    ),
  );

  Widget _wtErrRow(WorkspaceInfo w) {
    final cs = Theme.of(context).colorScheme;
    return _treeChild(
      child: InkWell(
        borderRadius: BorderRadius.circular(T.rInner),
        onTap: () {
          store.wtErr.remove(w.repo);
          store.notify();
          store.loadWorktrees(w.repo!);
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 12, 8, 12),
          child: Row(
            children: [
              Icon(Icons.error_outline_rounded, size: 16, color: cs.error),
              const SizedBox(width: 8),
              Text(
                'worktree 加载失败,点此重试',
                style: TextStyle(fontSize: T.fsMicro, color: cs.error),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _wsRow(WorkspaceInfo w, bool open) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final cur = w.cwd == _cur;
    final temp = WorkspaceTreeStore.isTemp(w.cwd);
    final pinned = store.pins.contains(w.cwd);
    final count = store.sessions[w.cwd]?.length ?? w.sessionCount;
    final muted = TextStyle(fontSize: T.fsMicro, color: cs.onSurfaceVariant);
    final radius = BorderRadius.circular(T.rCard);
    return Material(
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
                        fontSize: T.fsBody,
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
                            '${shortHome(w.cwd, store.home)}'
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
    );
  }

  /// 小胶囊标签;muted = 灰调(状态提示,如「待定名」),默认主色(如「当前」)
  Widget _tag(BuildContext context, String text, {bool muted = false}) {
    final cs = Theme.of(context).colorScheme;
    final fg = muted ? cs.onSurfaceVariant : cs.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: fg.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(T.rInner),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: T.fsMicro,
          fontWeight: FontWeight.w600,
          color: fg,
        ),
      ),
    );
  }

  Widget _sessRow(SessionInfo s) {
    final cs = Theme.of(context).colorScheme;
    final cur = s.id == c.sessionId;
    final radius = BorderRadius.circular(T.rCard);
    return _treeChild(
      child: Material(
        color: cur ? cs.primary.withValues(alpha: 0.10) : Colors.transparent,
        borderRadius: radius,
        child: InkWell(
          borderRadius: radius,
          onTap: () => _resume(s),
          onLongPress: () => _deleteOne(s),
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              8,
              _kSessPadV,
              cur ? 10 : 2,
              _kSessPadV,
            ),
            child: Row(
              children: [
                Icon(
                  s.running
                      ? Icons.play_circle_rounded
                      : Icons.chat_bubble_outline_rounded,
                  size: 15,
                  color: cur || s.running ? cs.primary : cs.onSurfaceVariant,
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
                if (cur) ...[const SizedBox(width: 8), _tag(context, '当前')],
              ],
            ),
          ),
        ),
      ),
    );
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
          store.wsErr.remove(w.cwd);
          store.notify();
          // 临时节点两路合并走 loadTemp,普通工作区才走 loadSessions
          if (WorkspaceTreeStore.isTemp(w.cwd)) {
            store.loadTemp();
          } else {
            store.loadSessions(w.cwd);
          }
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
        onTap: () => _switchTo(w),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 12, 8, 12),
          child: Row(
            children: [
              Icon(Icons.add_rounded, size: 16, color: cs.onSurfaceVariant),
              const SizedBox(width: 8),
              Text(
                WorkspaceTreeStore.isTemp(w.cwd)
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
}
