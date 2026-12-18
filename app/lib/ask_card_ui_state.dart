import 'models.dart';

/// 决策卡(ask_user)的 UI 状态:当前会话至多一张挂起卡(服务端 sequential)+ 两个修饰位。
/// 持有者为 ChatController.ask;SSE/快照的归约写入在 ChatEvents,读取方是决策卡与
/// 桌面小组件签名。
class AskCardUiState {
  UiRequest? req; // 当前会话挂起的决策卡

  // true = 这张卡是 SSE 现场收到的:倒计时从满格起;false = 快照恢复的,按服务端 deadline 折算剩余
  bool live = false;

  // true = 服务端已撤掉这张卡的倒计时(本机或另一端碰了卡):所有端一起停表转手动
  bool held = false;

  /// id 是否指向当前这张卡(SSE ui_hold/ui_resolve 按它免疫迟到旧事件)
  bool isCurrent(Object? id) => req != null && req!.id == id;

  /// 清空。两个调用点语义:切会话(_clearTranscript,重进由快照 pendingUi 恢复)与
  /// 快照对齐(先清再按 pendingUi 恢复,此时 live 归 false)。
  void clear() {
    req = null;
    live = false;
    held = false;
  }

  /// SSE ui_request 到达:同 id 重复投递(快照后重放)只覆盖内容,不重置 live/held;
  /// 新卡才从满格起表(live=true)并清手动态。
  void arrive(UiRequest r, {required bool same}) {
    req = r;
    if (same) return;
    live = true;
    held = false;
  }
}
