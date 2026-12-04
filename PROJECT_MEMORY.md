# PiBuddy 项目记忆(供新 session 快速接手)

> 最后更新: 2026-12-04, 当前版本 v1.2.13 (commit 74180511)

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
- `app/test/`: 19 个文件 74 个测试,全部通过

## 核心机制(易忘)
- **忙时交互**: 发送键=RadialSendButton,忙时点击弧线展开 排队/插话/终止(OverlayEntry,180ms);空闲直接发送
- **排队消息**: 不落气泡,挂 `pendingQ` chips 于输入栏;`queue_update` n 减少时 `_syncQueue` 才把最早一条转成 UserMsg 气泡;steer 立即注入(空闲时降级普通发送)
- **中间过程时间轴**: 设计理念见 `docs/run-strip.md`;UserMsg.runOpen 展开扁平时间轴(思考/工具/文本独立行,左节点+竖线);`chat_controller.strips: Map<UserMsg, RunStripAnchor>`(GlobalKey+缓存列表坐标 top/height,因 ListView 懒加载滑远后元素卸载,不能靠 localToGlobal);滑出屏顶后 chat_screen 的 `CollapseRunsPill` 浮出"收起中间过程"
- **滚动几何坑**: 滚动回调里 localToGlobal 是旧几何,须 `addPostFrameCallback` 帧后再算;flutter test 里 debugPrint 会丢行,调试用 `throw StateError('PROBE ...')`

## 发版流程
用根目录 `./release.sh [X.Y.Z] ["备注"]`:自动 patch+1、校验版本新旧→analyze/test/build web+apk→改 pubspec→commit→cp APK 到 server/dl/→curl 验证 /api/version。手动顺序相同。

## 浏览器 E2E 技巧
- a11y 快照优先;输入用 uid 点击+Ctrl+A+type_text(mcp fill 会吞 CJK 首字)
- 合成 wheel/pointer/长按事件到不了 Flutter CanvasKit;滚动类交互只能靠 widget test
- ground truth 用会话 jsonl: `ls -t ~/.pi/agent/sessions/<cwd-slug>/*.jsonl | head -1`
- 截图分析(当前模型看不了图)可用 zai MCP `analyze_image` 带明确问题清单

## 近期已交付
- v1.2.13: 折叠条布局调整:chips 贴左(FittedBox 加 alignment centerLeft,原为盒内居中),耗时贴右(移出 FittedBox,窄屏时 chips 等比缩、时间不缩),轮次删除(tail=dur,无 lastTs 时不显示;strip_icons_test 四处断言同步改)
- v1.1.x: 多服务器管理;工具命令/结果代码块化(全屏查看/按行截断 8行500字);时间轴文本折叠标签;一批健壮性修复(会话代际防抢写/队列重连/ApiException+GET重试/图片LRU降采样)
- v1.2.0–1.2.2: 工作区切换器(输入栏弹层:服务端派生最近目录+置顶持久化+运行中标记;行侧滑移除/隐藏、管理态批量操作,切换即恢复该目录上次会话)
- v1.2.12: ①工作区进入默认恢复最近活跃会话——load→applySettings(restoreLast:true),lastSession[cwd] 优先→/api/sessions 按修改时间取首条→空/失败落回空态(首条消息懒创建) ②折叠条重做:工作中图标轮廓变实+1.16放大脉冲(_Breath 700ms,FadeTransition>ScaleTransition>实心Icon,Transform 不参与布局零抖动;_filledOf 映射 outlined→filled);chips 紧凑(间距7/6/2)单行不换行(Wrap→FittedBox scaleDown,chevron/尾注同盒整行等比缩,窄屏不折行)

## 已知未做/可改进
- 折叠条 ☁/💬 计数语义用户觉得"不对"但未说明预期(☁=API调用次数=轮数,💬=出过正文轮数;链路已核查无重复计数),等用户澄清
- 浏览器长列表滚动未深测;工具结果里的图片不回显到手机
- MCP/Skill 内页、设置页目录浏览器仍是旧样式(有意控制范围)
- README.md 的功能清单随版本更新滞后,发版时顺手补
