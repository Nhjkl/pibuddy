/// 站内轻提示(前台操作反馈,如引用上限/提交失败):由 ChatScreen 消费后置 null。
/// 后台决策卡走 notice_ledger.dart + 顶栏警示铃铛 + 系统通知;任务完成的提醒由
/// 原生桌面小组件轮询发系统通知,客户端不再维护通知托盘
class AppNotice {
  final String text;
  const AppNotice(this.text);
}
