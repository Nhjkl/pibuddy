import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../chat_controller.dart';
import '../error_log.dart';
import '../load_gate.dart';
import '../models.dart';
import '../tokens.dart';
import '../util.dart';
import 'dialogs.dart';
import 'settings_screen.dart' show CwdPicker;

part 'rows_skeleton.dart';
part 'tree_actions.dart';
part 'tree_cache.dart';
part 'tree_layout.dart';
part 'tree_load.dart';
part 'tree_rows.dart';

/// 工作区树几何(逻辑 px),2026-12 原型 ws-style「紧凑」拍板:
/// 列表边距 12 / 卡片间距 4 / 父子间距 4 / 搜索框到首卡 10 / 工作区行内距 4 / 会话行内距 5 / 会话缩进 40
const double _kListPadH = 12;
const double _kListPadTop = 4; // + 搜索框下 6 = 搜索框到首卡 10
const double _kGroupGap = 4;
const double _kChildGap = 4; // 父工作区与首个子行间的缝,避免双选中态贴成一块
const double _kWsPadV = 4;
const double _kSessPadV = 5;
const double _kSessIndent = 40; // 只有工作区 → 会话两层,不画树线

/// 工作区 + 历史会话合并为一棵树(输入卡顶部路径条 / AppBar 标题的唯一入口):
/// - 工作区 = 父节点:点行展开/收起;长按 → 置顶(或临时节点新建临时会话);
///   非当前的还可从列表移除(会话保留,添加工作区可恢复)
/// - 会话 = 子节点:点按恢复;长按 → 删除
/// - 临时会话(/tmp)作为末尾一个伪工作区节点
/// - 数据缓存在弹层外(按 serverUrl 隔离):再次打开直接渲染缓存并后台静默刷新;
///   标题栏右侧的刷新按钮可手动强刷所有已加载列表
Future<void> showWorkspaceTreeSheet(
  BuildContext context,
  ChatController c,
) async {
  if (c.api == null) return;
  if (!LayerGuard.begin('workspaceTree')) return;
  try {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _TreeSheet(c: c),
    );
  } finally {
    LayerGuard.end('workspaceTree');
  }
}

class _TreeSheet extends StatefulWidget {
  final ChatController c;
  const _TreeSheet({required this.c});

  @override
  State<_TreeSheet> createState() => _TreeSheetState();
}

class _TreeSheetState extends State<_TreeSheet> {
  ChatController get c => widget.c;

  /// 弹层关闭后仍保留的内存缓存:状态字段直接落在这份缓存上,
  /// 弹层内的增改自然写穿,下次打开瞬间渲染缓存再后台静默刷新。
  static _TreeCache? _cache;
  static bool get _hasCache => _cache != null && _cache!.items.isNotEmpty;

  /// 缓存按服务端隔离:换 serverUrl 后旧数据作废
  String get _apiIdent => c.api!.s.serverUrl;

  _TreeCache get _c => _cache ??= _TreeCache(apiIdent: _apiIdent);

  String get _home => _c.home;
  set _home(String v) => _c.home = v;
  List<WorkspaceInfo> get _items => _c.items;
  set _items(List<WorkspaceInfo> v) => _c.items = v;
  List<String> get _pins => _c.pins;
  set _pins(List<String> v) => _c.pins = v;
  Set<String> get _expanded => _c.expanded;
  // cwd → 子会话列表(已加载);临时目录也走这张表,key 固定为 tempCwd
  Map<String, List<SessionInfo>> get _sessions => _c.sessions;
  Map<String, String> get _wsErr => _c.wsErr;

  bool _refreshing = false;
  bool _loading = true;
  String? _error;
  List<WorkspaceInfo> _ordered = [];
  final Set<String> _loadingWs = {}; // 最新一次在途的 cwd;配合 _sessionsGate 只在最新完成时摘除
  final LoadGate _reloadGate = LoadGate(); // 工作区列表 GET 的代际:过期响应晚到不落状态
  final LoadGateMap _sessionsGate = LoadGateMap(); // 按 cwd 分流的子列表代际

  String get _cur => c.cwdPath;
  static bool _isTemp(String cwd) => cwd == ChatController.tempCwd;

  /// extension 里的方法经这里刷 UI(setState 是 @protected,extension 不算子类)
  void _refresh(VoidCallback fn) => setState(fn);

  /// 临时会话伪工作区节点(列表里排在最后;当前是临时会话时排最前)
  WorkspaceInfo get _tempWs {
    final list = _sessions[ChatController.tempCwd] ?? const <SessionInfo>[];
    return WorkspaceInfo(
      cwd: ChatController.tempCwd,
      name: '临时会话',
      parent: '/tmp',
      sessionCount: list.length,
      running: list.where((s) => s.running).length,
    );
  }

  @override
  void initState() {
    super.initState();
    // 换了服务端连接:旧缓存作废,退回骨架屏冷加载
    if (_cache != null && _cache!.apiIdent != _apiIdent) _cache = null;
    _loading = !_hasCache;
    if (_hasCache) _rerank(); // 缓存直接可用,先摆好列表再静默刷新
    _reload(silent: _hasCache);
    _loadTemp();
    if (_hasCache) {
      // 展开着的子列表后台重拉:打开瞬间是缓存,稍后自动变新
      for (final cwd in _expanded.toList()) {
        if (!_isTemp(cwd)) _loadSessions(cwd, force: true);
      }
    }
  }

  static List<String> _strs(Map r, String k) =>
      ((r[k] as List?) ?? const []).cast<String>();

  // ---------------- 布局 ----------------

  @override
  Widget build(BuildContext context) {
    // 弹层固定高,不随键盘让位(弹层内没有输入框;重命名走对话框)
    final h = MediaQuery.sizeOf(context).height;
    final sheetH = math.max(220.0, math.min(h * 0.82, h - kToolbarHeight));
    return SizedBox(
      height: sheetH,
      child: Column(
        children: [
          _header(context),
          Expanded(
            child: AnimatedSwitcher(
              duration: T.durBase,
              switchInCurve: T.curve,
              switchOutCurve: T.curve,
              child: _body(context),
            ),
          ),
          _footer(context),
        ],
      ),
    );
  }
}
