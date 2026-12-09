part of 'workspace_tree_sheet.dart';

/// 弹层关闭后保留的数据缓存:工作区列表 + 已加载的子会话列表 + 展开状态 + 隐藏记录。
/// 内存级(app 进程内),按 serverUrl 隔离;打开弹层先渲染缓存,再后台静默刷新。
class _TreeCache {
  final String apiIdent;
  String home = '';
  List<WorkspaceInfo> items = [];
  List<String> pins = [];
  List<String> hidden = [];
  final Map<String, List<SessionInfo>> sessions = {};
  final Map<String, String> wsErr = {};
  final Set<String> expanded = {};
  _TreeCache({required this.apiIdent});
}
