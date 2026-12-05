import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../chat_controller.dart';
import '../error_log.dart';
import '../models.dart';
import '../tokens.dart';
import '../util.dart';
import 'workspace_sheet.dart';

// ---------------- 历史会话抽屉 ----------------
// 打开即弹层(A5):列表在层内异步加载,加载期显示骨架屏,不再阻塞弹层出现。
// 层内支持搜索、按时间分组、末条消息预览、重命名与置顶(C3)。

/// 弹层入口:只负责防重 + 弹层壳,数据加载交给 [_SessionsBody]
Future<void> showSessionsSheet(BuildContext context, ChatController c) async {
  if (c.api == null) return;
  if (!LayerGuard.begin('sessions')) return; // 连点防重:已有历史悬浮层(或加载中)时忽略
  try {
    await showModalBottomSheet(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _SessionsBody(c: c),
    );
  } finally {
    LayerGuard.end('sessions');
  }
}

class _SessionsBody extends StatefulWidget {
  final ChatController c;
  const _SessionsBody({required this.c});

  @override
  State<_SessionsBody> createState() => _SessionsBodyState();
}

class _SessionsBodyState extends State<_SessionsBody> {
  bool _loading = true;
  String? _error;
  List<SessionInfo> _formal = [];
  List<SessionInfo> _temp = [];
  var _tab = 0; // 0=正式 1=临时
  var _selecting = false;
  final _picked = <String>{};
  final _search = TextEditingController();
  String _query = '';
  Set<String> _pinned = {};

  ChatController get c => widget.c;

  @override
  void initState() {
    super.initState();
    _load();
    _loadPins();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _loadPins() async {
    final p = await SharedPreferences.getInstance();
    if (mounted)
      setState(
        () => _pinned = (p.getStringList('pinnedSessions') ?? const []).toSet(),
      );
  }

  Future<void> _togglePin(SessionInfo s) async {
    final next = {..._pinned};
    if (!next.remove(s.id)) next.add(s.id);
    final p = await SharedPreferences.getInstance();
    await p.setStringList('pinnedSessions', next.toList());
    Haptics.light();
    if (mounted) setState(() => _pinned = next);
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      SessionInfo mk(Map r, {bool temp = false}) => SessionInfo(
        (r['id'] ?? '') as String,
        (r['name'] ?? '') as String,
        (r['path'] ?? '') as String,
        (r['modified'] ?? '') as String,
        ((r['messageCount'] ?? 0) as num).toInt(),
        running: r['running'] == true,
        cwd: (r['cwd'] ?? c.settings.cwd) as String,
        isTemp: temp,
        preview: (r['preview'] ?? '') as String,
      );
      // 各列表互相独立,并行拉:加载等待更短
      final rs = await Future.wait<Map<String, dynamic>>([
        c.api!.get('/api/sessions', {'cwd': c.settings.cwd}),
        // 临时会话 cwd=ChatController.tempCwd;旧版临时会话 cwd=/tmp(文件在 SDK 的 --tmp-- 目录),
        // 一并并入临时 tab。分 tab 展示,不做自动清理
        c.api!
            .get('/api/sessions', {'cwd': ChatController.tempCwd})
            .catchError((_) => <String, dynamic>{}),
        c.api!
            .get('/api/sessions', {'cwd': '/tmp'})
            .catchError((_) => <String, dynamic>{}),
      ]);
      final formal = ((rs[0]['sessions'] as List?) ?? const [])
          .map((s) => mk(s as Map<String, dynamic>))
          .toList();
      final temp = [
        ...(rs[1]['sessions'] as List? ?? const []),
        ...(rs[2]['sessions'] as List? ?? const []),
      ].map((s) => mk(s as Map<String, dynamic>, temp: true)).toList();
      // modified 是 ISO 串,字典序即时间序
      temp.sort((a, b) => b.modified.compareTo(a.modified));
      if (!mounted) return;
      setState(() {
        _formal = formal;
        _temp = temp;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  List<SessionInfo> get _curTab => _tab == 0 ? _formal : _temp;

  /// 搜索过滤(名字/预览,大小写不敏感)
  List<SessionInfo> get _filtered {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return _curTab;
    return _curTab
        .where(
          (s) =>
              s.name.toLowerCase().contains(q) ||
              s.preview.toLowerCase().contains(q),
        )
        .toList();
  }

  /// 时间分组:置顶 / 今天 / 近 7 天 / 更早
  Map<String, List<SessionInfo>> get _groups {
    final list = _filtered;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final week = today.add(const Duration(days: 7));
    final groups = <String, List<SessionInfo>>{};
    void add(String k, SessionInfo s) => (groups[k] ??= []).add(s);
    for (final s in list.where((s) => _pinned.contains(s.id))) {
      add('置顶', s);
    }
    for (final s in list.where((s) => !_pinned.contains(s.id))) {
      final t = DateTime.tryParse(s.modified);
      if (t == null) {
        add('更早', s);
      } else if (!t.isBefore(today)) {
        add('今天', s);
      } else if (t.isBefore(week)) {
        add('近 7 天', s);
      } else {
        add('更早', s);
      }
    }
    // 置顶组内保持服务端时间序(已按 modified 倒序拉取)
    return groups;
  }

  static const _groupOrder = ['置顶', '今天', '近 7 天', '更早'];

  Future<void> _rename(SessionInfo s) async {
    // 控制器交给 _RenameDialog 自持:showDialog 的 future 在 pop 时即完成,
    // 退场动画里 TextField 还活着,外部立即 dispose 会炸("used after disposed")
    final name = await showDialog<String>(
      context: context,
      builder: (dctx) => _RenameDialog(initial: s.name),
    );
    final v = name?.trim();
    if (v == null || v.isEmpty || v == s.name) return;
    try {
      await c.api!.post(
        '/api/sessions/${s.id}/rename?path=${Uri.encodeComponent(s.path)}',
        {'name': v},
      );
      ErrorLog.add('已重命名会话: ${s.name} → $v');
      if (!mounted) return;
      setState(() {
        SessionInfo repl(SessionInfo x) => x.id == s.id
            ? SessionInfo(
                x.id,
                v,
                x.path,
                x.modified,
                x.messageCount,
                running: x.running,
                cwd: x.cwd,
                isTemp: x.isTemp,
                preview: x.preview,
              )
            : x;
        _formal = _formal.map(repl).toList();
        _temp = _temp.map(repl).toList();
      });
      if (s.id == c.sessionId) c.sessionName = v; // 同步当前会话标题
      toastSmall(context, '已重命名');
    } catch (e) {
      ErrorLog.add('重命名失败: $e');
      if (mounted) toast(context, '重命名失败:$e', error: true);
    }
  }

  /// 卡片长按/更多按钮:重命名 / 置顶 / 删除
  Future<void> _actions(
    SessionInfo s,
    Future<void> Function() deleteOne,
  ) async {
    final pinned = _pinned.contains(s.id);
    final act = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (bctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.drive_file_rename_outline),
              title: const Text('重命名'),
              onTap: () => Navigator.pop(bctx, 'rename'),
            ),
            ListTile(
              leading: Icon(pinned ? Icons.push_pin_outlined : Icons.push_pin),
              title: Text(pinned ? '取消置顶' : '置顶'),
              onTap: () => Navigator.pop(bctx, 'pin'),
            ),
            ListTile(
              leading: Icon(
                Icons.delete_outline,
                color: Theme.of(bctx).colorScheme.error,
              ),
              title: Text(
                '删除',
                style: TextStyle(color: Theme.of(bctx).colorScheme.error),
              ),
              onTap: () => Navigator.pop(bctx, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (act) {
      case 'rename':
        _rename(s);
      case 'pin':
        _togglePin(s);
      case 'delete':
        await deleteOne();
    }
  }

  // 删除确认弹窗(单个/批量共用),危险操作用 error 实色
  Future<bool> _confirmDelete(String body) async =>
      await showDialog<bool>(
        context: context,
        builder: (dctx) => AlertDialog(
          title: const Text('删除会话'),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(dctx).colorScheme.error,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(dctx, true),
              child: const Text('删除'),
            ),
          ],
        ),
      ) ==
      true;

  Future<void> _deleteOne(SessionInfo s) async {
    final ok = await _confirmDelete('删除「${s.name}」？聊天记录文件将被删除，不可恢复。');
    if (!ok) return;
    Haptics.alert();
    try {
      await c.api!.delete(
        '/api/sessions/${s.id}?file=1&cwd=${Uri.encodeComponent(s.cwd.isEmpty ? c.settings.cwd : s.cwd)}',
      );
      ErrorLog.add('已删除会话: ${s.name}');
      if (!mounted) return;
      setState(() {
        _formal.removeWhere((x) => x.id == s.id);
        _temp.removeWhere((x) => x.id == s.id);
        _picked.remove(s.id);
      });
      if (s.id == c.sessionId) {
        Navigator.pop(context);
        c.clearAfterDelete();
      }
    } catch (e) {
      ErrorLog.add('删除会话失败: $e');
      if (mounted) toast(context, '删除「${s.name}」失败', error: true);
    }
  }

  Future<void> _deleteBatch() async {
    final targets = [
      ..._formal,
      ..._temp,
    ].where((s) => _picked.contains(s.id)).toList();
    final anyRunning = targets.any((s) => s.running);
    final ok = await _confirmDelete(
      '删除选中的 ${targets.length} 个会话？聊天记录文件将被删除，不可恢复。'
      '${anyRunning ? '\n\n注意：其中有正在运行的会话，任务将被中止。' : ''}',
    );
    if (!ok) return;
    Haptics.alert();
    // 只把真正删成功的从列表移除：部分失败时保留条目，用户可重试，不能凭空消失
    final okDeleted = <SessionInfo>[];
    final failed = <String>[];
    for (final s in targets) {
      try {
        await c.api!.delete(
          '/api/sessions/${s.id}?file=1&cwd=${Uri.encodeComponent(s.cwd.isEmpty ? c.settings.cwd : s.cwd)}',
        );
        okDeleted.add(s);
        ErrorLog.add('已删除会话: ${s.name}');
      } catch (e) {
        // 删除失败不进气泡(transcript 属于会话),汇总提示
        failed.add(s.name);
        ErrorLog.add('删除「${s.name}」失败: $e');
      }
    }
    if (!mounted) return;
    if (failed.isNotEmpty) {
      toast(
        context,
        '${failed.length} 个会话删除失败：${failed.join('、')}',
        error: true,
      );
    }
    if (okDeleted.isEmpty) return;
    final deletedCur = okDeleted.any((s) => s.id == c.sessionId);
    setState(() {
      for (final t in okDeleted) {
        _formal.removeWhere((x) => x.id == t.id);
        _temp.removeWhere((x) => x.id == t.id);
      }
      _picked.removeAll(okDeleted.map((s) => s.id));
      if (_picked.isEmpty) _selecting = false; // 还有未删成的选中项时保持多选态,方便重试
    });
    if (deletedCur) {
      Navigator.pop(context);
      c.clearAfterDelete();
    }
  }

  Future<void> _resume(SessionInfo s) async {
    Navigator.pop(context);
    try {
      final r = await c.api!.post('/api/sessions', {
        'cwd': s.cwd.isEmpty ? c.settings.cwd : s.cwd,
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
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final sheetH = MediaQuery.of(context).size.height * 0.78; // 固定高度,不随会话数伸缩
    final muted = TextStyle(
      fontSize: T.fsMicro,
      height: 1.3,
      color: cs.onSurfaceVariant,
    );
    return SizedBox(
      height: sheetH,
      child: SafeArea(
        child: Column(
          children: [
            // 头部:标题 + 多选切换
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 8, 2),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '历史会话 (${_formal.length + _temp.length})',
                      style: TextStyle(
                        fontSize: 15,
                        height: 1.3,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                  ),
                  if (!_selecting)
                    // 工作区入口(原输入卡芯片移到这里):切换后列表会变,
                    // 先收历史层再开工作区层,避免两层叠加后内容过期
                    TextButton.icon(
                      onPressed: () async {
                        final nav = Navigator.of(context); // 活跃时先取引用
                        nav.pop(); // 收历史层
                        await Future.delayed(const Duration(milliseconds: 260));
                        if (!nav.mounted) return;
                        showWorkspaceSheet(
                          nav.context,
                          c,
                        ); // 用根导航 context 开工作区层
                      },
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        minimumSize: const Size(44, 40),
                      ),
                      icon: const Icon(Icons.folder_open_outlined, size: 16),
                      label: const Text(
                        '工作区',
                        style: TextStyle(fontSize: T.fsLabel),
                      ),
                    ),
                  if (_selecting)
                    TextButton(
                      onPressed: () => setState(() {
                        final cur = _curTab;
                        if (cur.every((s) => _picked.contains(s.id))) {
                          _picked.removeAll(cur.map((s) => s.id));
                        } else {
                          _picked.addAll(cur.map((s) => s.id));
                        }
                      }),
                      child: Text(
                        _curTab.every((s) => _picked.contains(s.id))
                            ? '取消全选'
                            : '全选',
                      ),
                    ),
                  TextButton(
                    onPressed: () => setState(() {
                      _selecting = !_selecting;
                      _picked.clear();
                    }),
                    child: Text(_selecting ? '取消' : '选择'),
                  ),
                ],
              ),
            ),
            // tab 胶囊
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 0),
              child: Row(
                children: [
                  _tabPill(
                    context,
                    '正式 (${_formal.length})',
                    _tab == 0,
                    () => setState(() => _tab = 0),
                  ),
                  const SizedBox(width: 8),
                  _tabPill(
                    context,
                    '临时 (${_temp.length})',
                    _tab == 1,
                    () => setState(() => _tab = 1),
                  ),
                ],
              ),
            ),
            // 搜索框
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
              child: TextField(
                controller: _search,
                onChanged: (v) => setState(() => _query = v),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: '搜索会话…',
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  prefixIconConstraints: const BoxConstraints(
                    minWidth: 40,
                    minHeight: 40,
                  ),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.close_rounded, size: 18),
                          tooltip: '清空搜索',
                          onPressed: () {
                            _search.clear();
                            setState(() => _query = '');
                          },
                        ),
                  contentPadding: const EdgeInsets.symmetric(vertical: 10),
                ),
              ),
            ),
            // 列表:加载骨架 / 错误重试 / 空态 / 分组列表
            Expanded(
              child: _loading
                  ? const _Skeleton()
                  : _error != null
                  ? Padding(
                      padding: const EdgeInsets.all(32),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.cloud_off_outlined,
                            size: 36,
                            color: cs.onSurfaceVariant,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            '加载失败',
                            style: TextStyle(
                              fontSize: T.fsBody,
                              color: cs.onSurface,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            _error!,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: muted,
                          ),
                          const SizedBox(height: 16),
                          OutlinedButton.icon(
                            onPressed: _load,
                            icon: const Icon(Icons.refresh_rounded, size: 18),
                            label: const Text('重试'),
                          ),
                        ],
                      ),
                    )
                  : _buildList(muted),
            ),
            if (_selecting)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: cs.error,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: _picked.isEmpty ? null : _deleteBatch,
                    child: Text('删除 (${_picked.length})'),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildList(TextStyle muted) {
    final cs = Theme.of(context).colorScheme;
    final groups = _groups;
    final visibleCount = groups.values.fold<int>(0, (a, l) => a + l.length);
    if (visibleCount == 0) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 40),
        child: Center(
          child: Text(
            _query.isNotEmpty
                ? '没有匹配“$_query”的会话'
                : (_tab == 0 ? '暂无会话' : '还没有临时会话'),
            style: TextStyle(fontSize: T.fsBody, color: cs.onSurfaceVariant),
          ),
        ),
      );
    }
    // 分组列表:组头 + 条目平铺(条目数有限,无需 Sliver)
    final rows = <Widget>[];
    for (final g in _groupOrder) {
      final list = groups[g];
      if (list == null || list.isEmpty) continue;
      rows.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 4),
          child: Row(
            children: [
              if (g == '置顶') ...[
                Icon(Icons.push_pin, size: 12, color: cs.onSurfaceVariant),
                const SizedBox(width: 4),
              ],
              Text(
                g,
                style: TextStyle(
                  fontSize: T.fsMicro,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.5,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
      for (final s in list) {
        rows.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: _sessionCard(s, muted),
          ),
        );
      }
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      children: rows,
    );
  }

  Widget _sessionCard(SessionInfo s, TextStyle muted) {
    final cs = Theme.of(context).colorScheme;
    final cur = s.id == c.sessionId;
    final r = BorderRadius.circular(T.rBubble);
    // 卡片本体(Material + ListTile)
    final card = Material(
      // 当前会话用主色淡底标记,不靠描边
      color: cur
          ? cs.primary.withValues(alpha: 0.10)
          : context.palette.fillSubtle,
      borderRadius: r,
      child: ListTile(
        shape: RoundedRectangleBorder(borderRadius: r),
        onLongPress: _selecting ? null : () => _actions(s, () => _deleteOne(s)),
        leading: _selecting
            ? SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: SizedBox(
                    width: 24,
                    height: 24,
                    child: Checkbox(
                      value: _picked.contains(s.id),
                      onChanged: (_) => setState(
                        () => _picked.contains(s.id)
                            ? _picked.remove(s.id)
                            : _picked.add(s.id),
                      ),
                    ),
                  ),
                ),
              )
            : CircleAvatar(
                radius: 17,
                backgroundColor: context.palette.stroke,
                child: Icon(
                  cur
                      ? Icons.chat_bubble
                      : _pinned.contains(s.id)
                      ? Icons.push_pin
                      : Icons.chat_bubble_outline_rounded,
                  size: 17,
                  color: cur ? cs.primary : cs.onSurfaceVariant,
                ),
              ),
        title: Text(
          s.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 14,
            height: 1.3,
            color: cs.onSurface,
            fontWeight: cur ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 1),
            Text.rich(
              TextSpan(
                children: [
                  if (s.running) ...[
                    WidgetSpan(
                      alignment: PlaceholderAlignment.middle,
                      child: Icon(
                        Icons.play_circle,
                        size: 12,
                        color: cs.primary,
                      ),
                    ),
                    TextSpan(
                      text: ' 运行中 · ',
                      style: TextStyle(color: cs.primary),
                    ),
                  ],
                  TextSpan(text: '${relTime(s.modified)} · ${s.messageCount}条'),
                ],
              ),
              style: muted,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            // 末条消息预览:一眼认出会话内容
            if (s.preview.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Text(
                  s.preview,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: muted,
                ),
              ),
          ],
        ),
        trailing: _selecting
            ? null
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (cur)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: cs.primary.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(T.rInner),
                      ),
                      child: Text(
                        '当前',
                        style: TextStyle(
                          fontSize: T.fsMicro,
                          height: 1.3,
                          fontWeight: FontWeight.w600,
                          color: cs.primary,
                        ),
                      ),
                    )
                  else
                    IconButton(
                      icon: Icon(
                        Icons.more_horiz,
                        size: 20,
                        color: cs.onSurfaceVariant,
                      ),
                      tooltip: '更多操作(重命名/置顶/删除)',
                      onPressed: () => _actions(s, () => _deleteOne(s)),
                    ),
                  IconButton(
                    icon: Icon(
                      Icons.delete_outline,
                      size: 18,
                      color: cs.onSurfaceVariant,
                    ),
                    tooltip: '删除',
                    onPressed: () => _deleteOne(s),
                  ),
                ],
              ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        onTap: () {
          if (_selecting) {
            return setState(
              () => _picked.contains(s.id)
                  ? _picked.remove(s.id)
                  : _picked.add(s.id),
            );
          }
          _resume(s);
        },
      ),
    );
    // 左滑删除(批量选择模式下禁用):确认后手动删除并 setState 移除,
    // confirmDismiss 恒 false(条目由列表重建移除,避免 Dismissible 与树状态竞态)
    return _selecting
        ? card
        : Dismissible(
            key: ValueKey('session-${s.id}'),
            direction: DismissDirection.endToStart,
            confirmDismiss: (_) async {
              await _deleteOne(s);
              return false;
            },
            background: Container(
              alignment: Alignment.centerRight,
              padding: const EdgeInsets.only(right: 20),
              decoration: BoxDecoration(color: cs.error, borderRadius: r),
              child: const Icon(
                Icons.delete_outline,
                color: Colors.white,
                size: 22,
              ),
            ),
            child: card,
          );
  }
}

/// 加载骨架:几条淡色卡片占位,避免先空白后跳变
class _Skeleton extends StatelessWidget {
  const _Skeleton();
  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      itemCount: 6,
      itemBuilder: (_, i) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Container(
          height: 64,
          decoration: BoxDecoration(
            color: p.fillSubtle,
            borderRadius: BorderRadius.circular(T.rBubble),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          alignment: Alignment.centerLeft,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 140 + (i % 3) * 30,
                height: 10,
                decoration: BoxDecoration(
                  color: p.fillHover,
                  borderRadius: BorderRadius.circular(5),
                ),
              ),
              const SizedBox(height: 8),
              Container(
                width: 90 + (i % 2) * 40,
                height: 8,
                decoration: BoxDecoration(
                  color: p.fillHover,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// 历史 tab 胶囊(正式/临时切换):选中 = 主色淡底 + 主色加粗,不描边
Widget _tabPill(
  BuildContext context,
  String label,
  bool sel,
  VoidCallback onTap,
) {
  final cs = Theme.of(context).colorScheme;
  final r = BorderRadius.circular(T.rChip);
  return Expanded(
    child: Material(
      color: Colors.transparent,
      borderRadius: r,
      child: InkWell(
        borderRadius: r,
        onTap: () {
          Haptics.light();
          onTap();
        },
        child: AnimatedContainer(
          duration: reduceMotion(context) ? Duration.zero : T.durFast,
          curve: T.curve,
          padding: const EdgeInsets.symmetric(vertical: 9),
          decoration: BoxDecoration(
            color: sel
                ? cs.primary.withValues(alpha: 0.14)
                : context.palette.fillSubtle,
            borderRadius: r,
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: T.fsLabel,
              height: 1.3,
              color: sel ? cs.primary : cs.onSurfaceVariant,
              fontWeight: sel ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    ),
  );
}

/// 重命名对话框:TextField 控制器由本 State 自持,随对话框销毁,
/// 避开"退场动画期间控制器已被外部 dispose"的时序坑
class _RenameDialog extends StatefulWidget {
  final String initial;
  const _RenameDialog({required this.initial});

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final TextEditingController _ctl = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('重命名会话'),
      content: TextField(
        controller: _ctl,
        autofocus: true,
        maxLines: 1,
        decoration: const InputDecoration(hintText: '会话名称'),
        onSubmitted: (v) => Navigator.pop(context, v),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _ctl.text),
          child: const Text('保存'),
        ),
      ],
    );
  }
}
