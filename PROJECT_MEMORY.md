# PiBuddy 项目记忆(供新 session 快速接手)

> 最后更新: 2026-12-03, 当前版本 v1.0.2 (commit 832e9ef4)

## 是什么
Flutter(Android+web)手机客户端 ↔ Node HTTP+SSE 服务 ↔ 本机 Pi SDK 的 AI 编程助手。
- 服务: `systemd --user pibuddy`,端口 8788,token `pibuddy-7f3a9c2e1d`
- Web: 8789 静态托管 `app/build/web`;APK 经 `server/dl/` 发布,客户端 `/api/version` 检测更新
- 构建: `/home/sean/.local/share/mise/installs/flutter/3.50.1/bin/flutter`

## 目录/关键文件
- `server/index.js` (~440行): REST + SSE。要点:
  - 会话: POST `/api/sessions` (cwd+path 建会话), GET `/api/sessions?cwd=`, DELETE `/api/sessions/:id?file=1&cwd=`
  - 消息: POST `/api/message` `{text, images?, steer?}` → 返回 `{queued}`;busy 时非 steer 消息 SDK 自动 followUp 排队
  - 全局事件: `/api/events` (hello/task_done/tool_*/queue_update/busy…), task_done 带 sessionId 供多会话感知
  - 版本: GET `/api/version` 扫 `server/dl/PiBuddy-vX.Y.Z.apk`
  - **终止须 clearQueue→abort→逐条 runPrompt 重排**(abort 会吞 followUp)
- `app/lib/`: `models.dart`(Msg/UserMsg/T 部分在 tokens.dart), `api.dart`, `chat_controller.dart`(ChangeNotifier,SSE 解析/pendingQ/strips), `util.dart`(notify/relTime), `error_log.dart`, `tokens.dart`(T.* 设计令牌), `widgets/`(chat_screen, bubbles, input_bar, radial_send_button, sessions_sheet, settings, cwd_picker, mdl_sheet)
- `app/test/`: 4 个测试(collapse_pill/util/…),全部通过

## 核心机制(易忘)
- **忙时交互**: 发送键=RadialSendButton,忙时点击弧线展开 排队/插话/终止(OverlayEntry,180ms);空闲直接发送
- **排队消息**: 不落气泡,挂 `pendingQ` chips 于输入栏;`queue_update` n 减少时 `_syncQueue` 才把最早一条转成 UserMsg 气泡;steer 立即注入(空闲时降级普通发送)
- **中间过程时间轴**: UserMsg.runOpen 展开扁平时间轴(思考/工具/文本独立行,左节点+竖线);`chat_controller.strips: Map<UserMsg, RunStripAnchor>`(GlobalKey+缓存列表坐标 top/height,因 ListView 懒加载滑远后元素卸载,不能靠 localToGlobal);滑出屏顶后 chat_screen 的 `CollapseRunsPill` 浮出"收起中间过程"
- **滚动几何坑**: 滚动回调里 localToGlobal 是旧几何,须 `addPostFrameCallback` 帧后再算;flutter test 里 debugPrint 会丢行,调试用 `throw StateError('PROBE ...')`

## 发版流程
1. `app/pubspec.yaml` 改 `version: X.Y.Z+N`
2. `flutter analyze`(0 error) → `flutter test` → `flutter build web` → `flutter build apk --release`
3. web 冒烟: reload 127.0.0.1:8789,先 `flt-semantics-placeholder`.click() 开 a11y 再 take_snapshot
4. `cp app/build/.../app-release.apk server/dl/PiBuddy-vX.Y.Z.apk`,git commit
5. 验证 `curl -H 'Authorization: Bearer pibuddy-7f3a9c2e1d' localhost:8788/api/version`

## 浏览器 E2E 技巧
- a11y 快照优先;输入用 uid 点击+Ctrl+A+type_text(mcp fill 会吞 CJK 首字)
- 合成 wheel/pointer/长按事件到不了 Flutter CanvasKit;滚动类交互只能靠 widget test
- ground truth 用会话 jsonl: `ls -t ~/.pi/agent/sessions/<cwd-slug>/*.jsonl | head -1`
- 截图分析(当前模型看不了图)可用 zai MCP `analyze_image` 带明确问题清单

## 近期已交付
v0.19.x 排队/插话/径向菜单/输入卡重做;v1.0.1 版本检测修复(pubspec 原 1.0.0+1 导致永远 1.0.0)+历史入口搬到输入栏;v1.0.2 历史弹层固定高度(屏高72%)+全选。

## 已知未做/可改进
- 临时 tab 全选未实测;浏览器长列表滚动未深测
- MCP/Skill 内页、CwdPicker 仍是旧样式(有意控制范围)
- README.md 的功能清单随版本更新滞后,发版时顺手补
