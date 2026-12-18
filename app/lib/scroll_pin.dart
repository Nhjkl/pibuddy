import 'package:flutter/material.dart' show GlobalKey;

import 'models.dart';

/// 折叠条锚点:列表坐标系里的位置(列表懒加载,滑远后元素卸载,靠缓存值判断)
class RunStripAnchor {
  final GlobalKey key = GlobalKey();
  final GlobalKey panelKey = GlobalKey(); // 时间轴面板盒:量面板高度用
  double? top; // 折叠条顶部在列表内容中的位置(scroll.pixels 同系)
  double height = 40;
  double? panelH; // 时间轴面板当前高度(帧后量测):收起原位换算与筛选锁高用
  double? lockH; // 筛选期间锁定的面板高度(null=不锁):行数骤减面板不塌陷
}

/// 折叠条滚动状态:锚点表 + 贴底暂停,与聊天命令无关(换会话/快照对齐整组清)
class ScrollPinState {
  /// 折叠条定位:按 UserMsg 缓存锚点,滑远卸载后仍可判断
  final Map<UserMsg, RunStripAnchor> strips = {};

  /// 流式中打开过程面板/筛选 = 暂停贴底,手动回底才恢复。
  /// 不变量:无 strips 即无 hold——清 strips 必须经 [clear] 同步落 hold
  bool stickHold = false;

  /// 取(或建)某轮的锚点。GlobalKey 只在此分配一次:调用点在分块处
  /// (transcript_view 建 _StripBlock 时),气泡 build 只读 strips 不再分配
  RunStripAnchor anchorFor(UserMsg u) => strips[u] ??= RunStripAnchor();

  /// 清空锚点并落 hold(换会话/快照对齐统一走这里)
  void clear() {
    strips.clear();
    stickHold = false;
  }
}
