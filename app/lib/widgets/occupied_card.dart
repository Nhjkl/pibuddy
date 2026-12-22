import 'package:flutter/material.dart';

import '../chat_controller.dart';
import '../tokens.dart';
import 'dialogs.dart';

/// 工作区占用卡:switchWorkspace 哨兵命中(persist:true 且目标目录 running>0)
/// 后由 ChatScreen 监听控制器直弹——弹层挂控制器层,工作区树 / cwd_picker 等
/// 任何切换入口都能覆盖。内容「目录名里已有 N 个会话在干活」+ 三动作,直调
/// 控制器入口(pickModel 同款弹层直调,入口不进 extension);repo 为 null 的
/// 占用卡没有「开隔离 worktree」动作。
Future<void> showOccupiedSheet(BuildContext context, ChatController c) async {
  final card = c.wsOccupied;
  if (card == null) return;
  await showSheet<void>(
    context,
    builder: (sheetCtx) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
          child: Text(
            '${card.name} 里已有 ${card.running} 个会话在干活',
            style: TextStyle(
              fontSize: T.fsBody,
              height: 1.4,
              fontWeight: FontWeight.w600,
              color: Theme.of(sheetCtx).colorScheme.onSurface,
            ),
          ),
        ),
        // 新 wt 无会话,切过去即避开占用;新 wt 不在派生列表也可能不弹卡
        if (card.repo != null)
          ListTile(
            leading: const Icon(Icons.call_split_rounded),
            title: const Text('开隔离 worktree 并切过去'),
            onTap: () {
              Navigator.pop(sheetCtx);
              c.occupyToWorktree();
            },
          ),
        ListTile(
          leading: const Icon(Icons.arrow_forward_rounded),
          title: const Text('仍要打开'),
          onTap: () {
            Navigator.pop(sheetCtx);
            c.occupyProceed();
          },
        ),
        ListTile(
          leading: const Icon(Icons.close_rounded),
          title: const Text('取消'),
          onTap: () {
            Navigator.pop(sheetCtx);
            c.occupyCancel();
          },
        ),
      ],
    ),
  );
  // 层关了卡还在 = 遮罩/滑下关闭,视同取消:不清卡则哨兵复位条件
  // (chat_screen._occupiedShown 只看 wsOccupied==null)永不满足,之后占用永久哑火
  if (c.wsOccupied != null) c.occupyCancel();
}
