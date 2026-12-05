# 决策卡片（`ask_user`）实施路线

> 版本：v1.0  
> 配套文档：[`docs/prd-decision-card.md`](./prd-decision-card.md)、[`docs/prd-decision-card-detailed.md`](./prd-decision-card-detailed.md)  
> 目标：把需求拆成可独立验证、可审查、可回退的实施阶段，避免服务端 Promise、SSE 状态和 Flutter UI 同时大改后难以定位问题。

---

## 1. 实施原则

1. **先协议，后界面**：先让真实 `ask_user` 工具能通过 curl / SSE 完成问答，再接 Flutter。
2. **先状态，后样式**：Controller 的快照、seq、多端竞争测试通过后，才接卡片动画。
3. **每阶段一个出口**：每阶段都有明确测试和可提交结果，不积累到最终一次性联调。
4. **只复活基建，不复活审批**：历史提交 `4382da56` 只通过 `git show` 摘取通用实现，不整文件覆盖当前代码。
5. **不重构无关模块**：会话加载、队列、消息渲染等只改决策卡需要的接入点。
6. **不增加生产测试后门**：单元测试直接调用桥接逻辑；真服务 E2E 通过真实模型调用工具，不新增“强制弹卡”的公开 HTTP 接口。
7. **服务端与客户端同窗口发布**：旧客户端不承诺降级，不让新版服务端长期向旧客户端发无法回答的提问。

---

## 2. 阶段总览

| 阶段 | 目标 | 主要产出 | 复杂度 | 依赖 |
| --- | --- | --- | --- | --- |
| M0 | 冻结契约、建立测试缝和基线 | 字段清单、测试清单、现有质量基线 | S | 无 |
| M1 | 打通真实工具到 HTTP/SSE 的最小闭环 | `ask_user`、UI 桥、应答接口、快照 | L | M0 |
| M2 | 补齐超时、停止、TTL、删除和退出生命周期 | 唯一 settle、无悬挂 Promise | M | M1 |
| M3 | 打通 Flutter 状态机与恢复 | UiRequest、Controller、410、seq、快照 | L | M1 协议；可与 M2 并行 |
| M4 | 完成会话内卡片和输入区 UX | AskCard、AppBar、键盘与滚动适配 | L | M3 |
| M5 | 完成 Android 后台通知和通知回跳 | 通知、撤回、权限降级、定位会话 | M | M1、M3；可在 M4 后整合 |
| M6 | 做真服务、多端和异常竞态验收 | 三场景 E2E、恢复、双端、停止回归 | L | M2、M4、M5 |
| M7 | 文档同步、质量门和发布 | 全量测试、Web/APK、API 文档、发布检查 | M | 全部 |

推荐单执行者顺序：**M0 → M1 → M2 → M3 → M4 → M5 → M6 → M7**。

可并行时仅推荐：

- M2 服务端生命周期与 M3 Flutter 状态机并行。
- M5 的通知平台调研 / 依赖准备与 M4 的独立 `ask_card.dart` 并行。
- 不让两个执行者同时修改 `chat_controller.dart`、`input_bar.dart` 或 `chat_screen.dart`。

---

## 3. 文件改动地图

| 文件 | 改动阶段 | 责任 |
| --- | --- | --- |
| `server/index.mjs` | M1、M2 | UI 桥、工具注册、协议、生命周期 |
| `server/lib.mjs` | M0、M1，可选 | 提取纯参数校验 / once-settle 以便 `node:test`；不做大重构 |
| `server/test/decision_card_test.mjs` | M1、M2 | 协议、竞争、24h、dispose 测试 |
| `server/package.json` | M0，可选 | 增加 `node --test` 脚本，不引入测试框架 |
| `app/lib/models.dart` | M3 | UiRequest 模型与防御解析 |
| `app/lib/chat_controller.dart` | M3、M5 | 状态、SSE、快照、乐观应答、全局提醒 |
| `app/lib/widgets/ask_card.dart` | M4 | 新卡片和自定义编辑状态 |
| `app/lib/widgets/input_bar.dart` | M4 | 输入区插入位置与交互接线 |
| `app/lib/widgets/chat_screen.dart` | M4、M5 | AppBar、贴底、通知点击后的会话展示 |
| `app/lib/notify.dart` | M5 | Android 通知封装与降级 |
| `app/pubspec.yaml` / 锁文件 | M5 | 恢复兼容的通知依赖；版本号留到正式发版再改 |
| Android 通知配置 | M5 | 权限、渠道和点击 payload |
| `app/test/` | M3、M4、M6 | controller、widget、既有回归测试 |
| `README.md` | M7 | 新接口、事件和快照字段 |
| `PROJECT_MEMORY.md` | M7 | 工具桥、唯一 settle、生命周期机制 |

`app/lib/tokens.dart` 原则上不改；确实缺少语义 token 时先补 token，不在卡片 widget 中新增写死颜色。`app/lib/api.dart` 已有通用 GET / POST 和 `ApiException`，优先复用，不新增一套请求通道。

---

## 4. M0：冻结契约与建立基线

### 4.1 工作项

- [ ] 对照详细 PRD，建立一页协议核对清单：reqId / sessionId、字段长度、400 / 404 / 410、24h、全局通知事件。
- [ ] 记录当前 `flutter analyze`、`flutter test` 基线；已有失败先标记，不夹带无关修复。
- [ ] 确定服务端测试方式：优先 Node 内置 `node:test`，可增加 `npm test` → `node --test`，不引入新框架。
- [ ] 确认纯函数测试缝：参数校验、请求体校验、once-settle 可脱离 HTTP 服务测试。
- [ ] 用 `git show 4382da56:...` 只读取历史 `makeUiContext`、快照恢复、410 和通知代码，禁止 checkout 旧文件覆盖当前实现。
- [ ] 确认所有文档和实现均不包含服务 token 等敏感值。

### 4.2 通知定位的契约补充

现有会话加载依赖 `cwd + path`，只有 sessionId 无法保证冷启动后准确回跳。为不新增一套会话查询接口，全局 `ui_request` 实施时附加：

```json
{
  "t": "ui_request",
  "id": "sessionId",
  "reqId": "req-uuid",
  "title": "问题标题",
  "cwd": "/absolute/workdir",
  "path": "/absolute/session.jsonl"
}
```

- `cwd` / `path` 只用于现有 `POST /api/sessions` 加载流程，旧客户端可忽略新增字段。
- 全局 `ui_resolve` 仍只需 `id + reqId`，用于撤回通知。
- M0 将这一补充同步到详细 PRD 的协议节，避免路线与协议文档分叉。

### 4.3 出口条件

- 协议字段无 TBD，通知回跳不依赖猜测 cwd。
- 测试命令可运行，现有失败有清单。
- 明确本阶段不改业务行为。

建议提交：**独立文档提交，不和功能代码混合。**

---

## 5. M1：服务端最小问答闭环

### 5.1 UI 桥与 pending 状态

在 `server/index.mjs` 完成：

- [ ] live entry 增加 `pendingUi: Map<reqId, {req, settle, timer}>`。
- [ ] 增加固定 `UI_TIMEOUT_MS = 24 * 60 * 60 * 1000`。
- [ ] 复活并收窄 `makeUiContext(entry, sessionId)`：只把 `select` 映射为 `kind: "ask"`。
- [ ] 将 PiBuddy 私有 `opts.hint` 映射为 SSE `req.message`；当前 SDK runner 会原样转发 opts。
- [ ] settle 统一完成：幂等检查 → Map 删除 → 清 timer → resolve 原 Promise → 会话 SSE → 全局通知撤回。
- [ ] 会话事件继续统一经过 `sseSend` 生成 seq。
- [ ] GET messages 在同状态视图返回 `pendingUi` 和 `lastSeq`。

### 5.2 `ask_user` 工具

- [ ] 通过 `DefaultResourceLoader` 的进程内扩展 / `registerTool` 注册，不写 `~/.pi` 扩展文件。
- [ ] `bindExtensions({uiContext, mode: "rpc"})`，不能依赖默认 print。
- [ ] 工具设置 `executionMode: "sequential"`。
- [ ] 按当前 SDK 使用 `execute(toolCallId, params, signal, onUpdate, ctx)`。
- [ ] 返回 `{content: [{type: "text", text}], details}`，不照搬旧稿的 `{output}`。
- [ ] 校验 question / options / hint；空白、重复选项、数量或长度非法时不创建 pending。
- [ ] `promptSnippet` 和每条 `promptGuidelines` 显式写出 `ask_user`，覆盖真正分叉、反滥用、非审批和取消后不重复。

### 5.3 HTTP 与 SSE

- [ ] 新增 `POST /api/sessions/:id/ui_response`。
- [ ] 严格区分 value、cancelled、空值和二者同时出现。
- [ ] 自定义 value 不强制属于 options。
- [ ] 成功 `{ok: true}`；未知或已解决 reqId 返回既定 410。
- [ ] 应答路径不获取跨整轮任务的 `cmdLock`，不启动新 prompt。
- [ ] 广播会话 `ui_request/ui_resolve` 和全局提醒事件。

### 5.4 测试与手工验证

服务端自动测试：

- 参数边界和请求体 400 / 410。
- value 与 cancelled 竞争只生效一次。
- select 的返回值 / undefined 映射正确。
- 快照只含未决请求，resolve 后移除。
- 会话 seq 单调，全局事件不伪装会话 seq。

真服务手工闭环：

1. 创建真实会话并要求模型调用 `ask_user`。
2. 用 SSE 客户端确认收到一张合法 ask。
3. 用 curl POST 一个选项。
4. 确认同一真实工具 Promise 返回，AI 继续；再次 POST 得 410。

### 5.5 出口条件

**不接 Flutter，也能用真实模型 + SSE + curl 完成选项、自定义和取消。** 做不到这一点，不进入客户端阶段。

建议提交：`feat(server): add ask_user decision request bridge`。

---

## 6. M2：服务端生命周期与竞争收敛

### 6.1 工作项

- [ ] 增加统一 `settleAllPendingUi(entry, reason)`。
- [ ] 停止任务严格按：`clearQueue → settleAllPendingUi → await abort → 逐条重排 followUp`。
- [ ] settle 与 abort 之间不插入其他 await。
- [ ] DELETE、TTL / 工作区清理、SIGTERM 等所有 dispose 路径先 settle。
- [ ] TTL 显式跳过 `pendingUi.size > 0`，不只检查 `isStreaming`。
- [ ] `dispose()` 兼容同步返回值，禁止直接 `dispose().catch(...)`。
- [ ] 回答、取消、24h timer、dispose 竞争均只允许一个终态。
- [ ] 保持服务重启不恢复旧内存 Promise 的既定边界。

### 6.2 测试

- 使用注入时钟 / fake timer 验证 23:59:59 仍 pending、24:00:00 自动取消；不缩短生产常量。
- 回答 vs 取消、回答 vs timeout、回答 vs dispose 各运行竞争测试。
- 所有 dispose 路径后 Map 为空、timer 清理、Promise 已解决。
- 扩展 `app/test/stop_test.dart` 或对应服务端测试，确认停止不吞排队 followUp。
- 验证 pending 会话不被 TTL 回收，答完后才恢复普通 TTL 规则。

### 6.3 出口条件

详细 PRD 的 AC-06 服务端部分全部通过，且既有停止 / 排队测试不回归。

建议提交：`fix(server): settle pending decisions on every lifecycle path`。

---

## 7. M3：Flutter 状态机、应答与恢复

### 7.1 模型与状态

- [ ] 在 `models.dart` 增加 UiRequest，防御解析 id / kind / title / message / options / allowCustom。
- [ ] Controller 内部用列表保存 pending，当前卡取首条；不在 UI 同时铺多张卡。
- [ ] 以 reqId 为身份，不用标题或数组下标。
- [ ] `_clearTranscript`、useSession 会话代际和服务切换同时清理旧卡与本地应答标记。
- [ ] `_syncSnapshot` 恢复 pendingUi，并继续遵循现有 lastSeq / buffer / drain 顺序。

### 7.2 事件与乐观应答

- [ ] 在 `_handleEvent` 的 seq 门内处理 `ui_request` / `ui_resolve`，不建立旁路。
- [ ] 重复 request 去重，未知 resolve 静默忽略。
- [ ] `respondUi` 同步摘卡后再 POST；快速连点只发一次。
- [ ] 捕获 `ApiException`：410 静默，其他错误写 ErrorLog，不立即弹回卡片。
- [ ] 用 reqId 保护异步完成回调，旧请求不能删除新卡。
- [ ] 防止旧快照立即回插已乐观解决的 reqId；传输失败后允许后续快照恢复。
- [ ] 普通发送不调用 respondUi，也不取消卡片。

### 7.3 测试

新增 `decision_card_controller_test.dart`，并按需扩展：

- `reconcile_seq_test.dart`：快照与 request / resolve 重放。
- `snapshot_retry_test.dart`：失败后恢复、已成功请求不复活。
- `stop_test.dart`：普通停止与 pending 的交互。
- `send_order_test.dart`：普通消息和 UI 应答不互相伪造成新 prompt。

必须覆盖：410、网络失败、双端不同答案、迟到旧事件、旧 POST 完成、新会话隔离、重复 reqId。

### 7.4 出口条件

无 UI 的 controller 测试已能证明：**同一服务端状态下，客户端最终只有正确的一张卡或没有卡。**

建议提交：`feat(app): add decision request state and snapshot recovery`。

---

## 8. M4：卡片 UI 与会话内 UX

### 8.1 新组件

- [ ] 新建 Stateful `AskCard`，组件只发 intent，网络和 pending 真相留在 Controller。
- [ ] 用 `ValueKey(reqId)` 固定卡片身份，避免 AnimatedSwitcher / 自定义草稿串卡。
- [ ] 完成默认、custom_editing、optimistic_resolved 三态。
- [ ] 自定义空白禁用、trim、1000 字符、返回选项保留草稿。
- [ ] 所有操作无二次确认，单击选项即提交。
- [ ] 所有颜色、圆角、字体、间距引用现有 tokens / ColorScheme。

### 8.2 输入区和会话页

- [ ] 在 InputBar 的 SafeArea 内按“决策卡 → 技能联想 → 主输入卡”排列。
- [ ] 不用 Stack / dialog 遮挡 transcript 或输入框。
- [ ] 普通草稿、图片、pendingQ、发送、停止和技能联想不回归。
- [ ] AppBar `_lastSig` 加入当前 reqId；pending 时 warn 点稳定，busy 不再呼吸。
- [ ] 连接副标题保留断线信息，在线 pending 显示“等待你决策”。
- [ ] 卡片高度变化只做 post-frame 几何判断；原本贴底才保持贴底，上翻用户不被抢滚动。
- [ ] 处理窄屏、1.3 倍文字、键盘、长内容内部滚动和减少动态效果。

### 8.3 测试与视觉检查

新增 `ask_card_test.dart`，并扩展必要的 `scroll_fix_test.dart` / `skill_panel_test.dart`：

- 2 / 3 / 4 个选项、单击一次、取消、自定义完整流程。
- 360 dp、390 dp、长问题、长 hint、4 个长选项无 overflow。
- 键盘弹起、自定义往返、主题重建保留正确草稿。
- 语义按钮、tooltip、44 dp 热区。
- 卡片出现 / 消失不破坏贴底，技能联想不重叠。

实现阶段按详细 PRD 对代表性深色 / 浅色视口截图自查；若进行整页视觉评审，只评审，不在评审环节夹带业务重构。

### 8.4 出口条件

AC-01、AC-02、AC-03、AC-07、AC-08、AC-09 的应用内部分通过。

建议提交：`feat(app): add inline decision card to composer`。

---

## 9. M5：Android 通知与准确回跳

### 9.1 通知封装

- [ ] 恢复与当前 Flutter / Android 兼容的 `flutter_local_notifications` 依赖和平台配置。
- [ ] 封装初始化、权限、显示、取消和点击回调；失败只降级，不影响聊天。
- [ ] 以 reqId 生成稳定通知身份并处理可能的整数 ID 映射，禁止所有通知共用固定 id。
- [ ] payload 带 sessionId、reqId、cwd、path。
- [ ] 当前会话前台可见时不通知；非当前会话或后台时通知。
- [ ] 全局 `ui_resolve` 撤回对应通知；重复 request 不重复提醒。

### 9.2 点击通知后的加载顺序

1. App 回到前台并读取 payload。
2. 若目标 sessionId 已是当前已加载会话，直接刷新快照。
3. 否则用 payload 的 `cwd + path` 调现有 `POST /api/sessions`。
4. 用返回的会话信息调用 `useSession`，再恢复 pendingUi。
5. 若文件已删除、服务已重启且信息失效或会话不存在，进入合理会话列表 / 当前页并提示会话不可用；不得伪造一张 pending 卡。

### 9.3 权限与平台降级

- Android 13+ 按平台要求申请权限，拒绝后不反复弹窗。
- 权限拒绝、插件初始化失败和 Web 不支持时，会话内卡片仍完整可用。
- 通知正文只放问题标题，不带服务 token 或应答内容。

### 9.4 测试

- Dart 侧测试全局事件 → 通知 intent、reqId 去重和 resolve 撤回。
- Android 真机验证后台通知、冷启动点击、目标非当前会话、权限拒绝。
- Web 构建与运行不因通知平台代码报错。

### 9.5 出口条件

AC-13 通过；通知点击落到正确会话，且通知失败不阻塞 AC-01 至 AC-05。

建议提交：`feat(android): notify and reopen pending decision requests`。

---

## 10. M6：联调、竞态与真服务验收

### 10.1 必跑场景矩阵

| 场景 | 操作 | 必须观察到的结果 |
| --- | --- | --- |
| 选项 | 真模型提问后单击 | 原工具继续，非新 prompt |
| 自定义 | 输入自由文本 | trim 后文本进入原工具 |
| 取消 | 默认 / 编辑状态点 ✕ | select 返回 undefined，不重复追问 |
| 杀 App | pending 时杀进程重进 | 同一 reqId 恢复一张卡 |
| SSE 断线 | 回答前后分别断线 | 最终以快照一致，不双卡 |
| 双客户端 | 同题不同答案 | 先到生效，后者 410，全部摘卡 |
| 快速连点 | 同端双击 / 多击 | 最多一次有效应答 |
| 停止 | pending + 排队 followUp | 先 settle 再 abort，followUp 不丢 |
| 24h | fake timer | 仅到点取消，无业务倒计时 |
| TTL / 删除 | pending 时触发 | 不提前 TTL；删除按取消解决 |
| 服务重启 | pending 时重启 | 不恢复旧假卡，客户端以新快照为准 |
| 旧会话回调 | A 请求未回时切到 B | 不修改 B 的卡片 |
| 通知 | 后台、冷启动、权限拒绝 | 正确定位或无损降级 |

### 10.2 真服务 E2E 约束

- 使用真实 `ask_user` 工具，不用客户端伪造事件代替。
- 断言 AI 后续内容确实使用所选值。
- 自定义与选项都只 resolve 原 Promise，没有额外用户气泡 / 新 prompt。
- 多端用两个独立客户端连接同一会话，而不是在同一 Controller 内模拟两次点击。
- E2E 失败时以会话 jsonl、服务端 SSE 和客户端状态三方对照定位，不只看截图。

### 10.3 反滥用观察

用至少三类提示验证工具使用边界：

- 真正方案分叉：应该调用。
- 文件命名 / 格式等普通细节：不应该调用。
- bash / edit / write 执行：不得转成审批问题。

若模型过度提问，优先调整 description / promptGuidelines，不在客户端增加“总是自动回答”的绕过逻辑。

### 10.4 出口条件

详细 PRD AC-01 至 AC-13 全部有对应测试或真机记录，无未解释的 flaky。

建议提交：`test: cover decision card recovery and multi-client races`。

---

## 11. M7：文档、质量门与发布

### 11.1 文档同步

- [ ] `README.md` 增加 ui_response、会话 / 全局事件和 pendingUi 快照字段。
- [ ] `PROJECT_MEMORY.md` 记录 rpc 绑定、唯一 settle、seq 恢复和停止顺序。
- [ ] 将 M0 的通知 cwd / path 补充及实施中任何协议调整回写详细 PRD。
- [ ] 不写 token、固定敏感路径之外的凭据或本机秘密。

### 11.2 质量门

```bash
cd app
flutter analyze --no-fatal-warnings --no-fatal-infos
flutter test
flutter build web
flutter build apk --release --target-platform android-arm64
```

同时运行服务端 `node --test`（若 M0 增加脚本则运行对应 npm test）。要求：

- analyze 0 error。
- Flutter 与服务端测试全绿。
- Web、Android arm64 构建成功。
- 新功能没有引入第二个状态管理框架、UI 组件库或通知实现。

### 11.3 发布顺序

1. 确认新版 Web / APK 和服务端包含同一协议版本。
2. 在同一发布窗口更新客户端和服务端，避免新版服务端长期面对旧客户端。
3. 发布后先跑选项、自定义、多端三个烟囱场景，再开放正常使用。
4. 正式执行 `release.sh`、版本 bump、APK 复制和发布提交需用户另行确认；本路线不自动发版。

---

## 12. 提交切片建议

| 提交 | 内容 | 不应混入 |
| --- | --- | --- |
| docs | PRD、详细规格、实施路线 | 业务代码 |
| feat(server) | M1 工具桥和协议 | Flutter UI |
| fix(server) | M2 生命周期 | 无关会话重构 |
| feat(app) | M3 状态机 | 卡片样式 |
| feat(app) | M4 卡片与输入区 | 通知依赖 |
| feat(android) | M5 通知 | 服务端重构 |
| test | M6 联调回归补强 | 新功能范围扩张 |
| chore/docs | M7 文档与质量门 | 未经确认的版本发布 |

每个提交前只暂存本阶段文件，避免 `git add -A` 将其他未提交工作或本地产物混入。

---

## 13. 主要风险与预防措施

| 风险 | 最早发现阶段 | 预防 / 处理 |
| --- | --- | --- |
| 工具调用被静默吞掉 | M1 | 显式 rpc，真实模型 + curl 闭环先行 |
| 照搬旧 SDK 返回结构导致无结果 | M1 | 使用真实 execute 签名和 AgentToolResult |
| 并行工具产生多卡 | M1 | `executionMode: "sequential"`，协议仍保留数组防御 |
| abort 吞排队 followUp | M2 | 固定 clearQueue / settle / abort / 重排顺序并回归 stop 测试 |
| pending 被 TTL 回收 | M2 | 显式 Map 非空保护，不只依赖 isStreaming |
| 快照回插已答卡 | M3 | reqId 乐观标记 + lastSeq 门 + 后续快照校正 |
| 旧 POST 清掉新卡 | M3 | 所有异步回调核对 session 代际和 reqId |
| 410 被当成网络错误弹回 | M3 | 单独捕获 ApiException 410 |
| 键盘 / 长选项遮挡输入区 | M4 | 正常布局、最大高度、内部滚动和窄屏 widget 测试 |
| 通知只能打开 App，找不到会话 | M0、M5 | 全局事件带 cwd / path，走现有加载流程 |
| 通知权限失败阻塞聊天 | M5 | 通知只是提醒增强，所有失败降级到应用内 |
| 模型事事都问 | M6 | 调整 promptGuidelines，不做客户端自动应答 |
| 新版服务端遇到旧客户端 | M7 | 同窗口发布，发布后立刻烟囱验收 |

---

## 14. 回滚策略

### 14.1 服务端问题

- 优先回退服务端工具注册 / UI 桥提交，并在停止旧服务前执行新版 SIGTERM settle，避免遗留悬挂 Promise。
- 回滚后新客户端收不到 pendingUi 时应保持无卡，普通聊天不受影响。
- 服务端回滚不能只删 Map 而不解决 pending；必须先走生命周期清理。

### 14.2 客户端问题

- 可单独回退 M4 卡片 UI，但不建议在服务端仍开启 `ask_user` 时长期回退 M3 状态机，否则用户无法可靠回答。
- 若必须撤回客户端能力，先撤回 / 停用服务端工具，再回退客户端。
- 通知 M5 可独立回退，不影响应用内卡片。

### 14.3 协议兼容

- 新增字段对旧实现保持可忽略。
- 410、seq、pendingUi 的语义不得为应急回滚改成另一套含义。
- 不用客户端本地持久化伪造服务端已经丢失的 pending。

---

## 15. 最终完成检查

实施完成不只看“卡片能显示”，必须同时满足：

- [ ] M1 的真实模型 + curl 闭环曾独立验证。
- [ ] M2 所有生命周期路径无悬挂 Promise。
- [ ] M3 快照、seq、410 和旧请求竞态测试通过。
- [ ] M4 输入、排队、图片、技能联想、滚动和键盘无回归。
- [ ] M5 通知准确回跳，拒绝权限不影响功能。
- [ ] M6 AC-01 至 AC-13 全部有证据。
- [ ] M7 文档、analyze、test、Web、APK 全部通过。
- [ ] 全仓没有新增工具审批入口、允许 / 拒绝 UI 或相关 Prompt。
- [ ] 正式发布和版本提交经过用户确认。
