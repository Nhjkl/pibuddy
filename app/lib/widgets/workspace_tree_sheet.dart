import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../api.dart';
import '../chat_controller.dart';
import '../error_log.dart';
import '../models.dart';
import '../tokens.dart';
import '../util.dart';
import '../workspace_tree_store.dart';
import 'dialogs.dart';
import 'cwd_picker.dart';

part 'rows_skeleton.dart';
part 'tree_actions.dart';
part 'tree_layout.dart';
part 'tree_rows.dart';

/// 工作区树几何(逻辑 px),紧凑风格:
/// 列表边距 12 / 卡片间距 4 / 父子间距 4 / 搜索框到首卡 10 / 工作区行内距 4 / 会话行内距 5 / 会话缩进 40
const double _kListPadH = 12;
const double _kListPadTop = 4; // + 搜索框下 6 = 搜索框到首卡 10
const double _kGroupGap = 4;
const double _kChildGap = 4; // 父工作区与首个子行间的缝,避免双选中态贴成一块
const double _kWsPadV = 4;
const double _kSessPadV = 5;
const double _kSessIndent = 40; // 只有工作区 → 会话两层,不画树线
const double _kWtSessIndent = 16; // 树折叠组内会话行的追加缩进(工作区→树→会话第三层)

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

  /// 数据与加载状态在 store(ChangeNotifier)上:State 只留交互动作与 build。
  /// 弹层关闭后在途请求照常落缓存,下次打开瞬间渲染缓存再后台静默刷新
  late final WorkspaceTreeStore _store = WorkspaceTreeStore(c);

  /// part 里短写
  WorkspaceTreeStore get store => _store;

  String get _cur => c.cwdPath;

  @override
  void initState() {
    super.initState();
    _store.bootstrap(); // 冷启动骨架屏直载;热启动先摆缓存再静默刷新
  }

  // ---------------- 布局 ----------------

  @override
  Widget build(BuildContext context) {
    // 弹层固定高,不随键盘让位(弹层内没有输入框;重命名走对话框)
    final h = MediaQuery.sizeOf(context).height;
    final sheetH = math.max(220.0, math.min(h * 0.82, h - kToolbarHeight));
    return SizedBox(
      height: sheetH,
      child: ListenableBuilder(
        listenable: _store,
        builder: (context, _) => Column(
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
      ),
    );
  }
}
