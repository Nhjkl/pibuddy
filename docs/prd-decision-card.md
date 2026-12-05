# PRD：决策卡片（ask_user）

- 状态：需求定稿，待实现
- 作者：与用户讨论定稿（2026-12-05）
- 关联历史：本功能的 SSE 通路/卡片基建源自已撤销的「远程权限确认」实现（git `4382da56`，v1.2.4，v1.2.5 已全部拆除）。本需求**不恢复审批逻辑**，只复用通路与卡片形态。

## 1. 背景与目标

PiBuddy 主战场是手机：打字慢、看流式输出累。AI 编程过程中频繁出现**需要用户拍板的分叉点**（方案 A/B、参数确认、要不要继续/换个方向），目前只能用自然语言提问，用户得打字回答。

目标：AI 判断到分叉点时，主动弹出一张**选择卡片**，用户**点一下**即完成决策，AI 拿着答案继续干活。把「打一段话」变成「点一下」。

## 2. 需求边界（明确不是什么）

- **不是工具审批**：不拦截 bash/edit/write，不弹「允许/拒绝」，模型一切自主执行（远程确认功能已按用户要求整体移除，且不再回来）。
- **不是表单**：一次只问一个决策点，不做多问问卷。
- **不是记忆**：不做「记住偏好下次不再问」（规则记忆另立需求）。

## 3. 核心交互流程

```
AI 干活 → 遇到分叉点 → 调 ask_user 工具(问题 + 2~4 个选项)
  → 服务端桥接为 SSE ui_request → 手机/网页输入栏上方弹卡片
  → 用户点选项（或点「自定义…」打字提交）
  → 答案作为工具结果回给 AI → AI 继续干活
```

- 卡片弹出时：状态点变橙（等待你决策）+ 轻提示「等待你决策」。
- **后台会话**触发时：走系统通知「〈会话名〉等你决策：〈问题摘要〉」。
- AI 就停在工具调用上等答案，轮次不结束；用户随时可发新消息排队、或终止任务。

## 4. 卡片形态规范

| 元素 | 规格 |
|---|---|
| 位置 | 输入栏上方内嵌（与 skill 面板同缘），`AnimatedSwitcher` 150ms 淡入 |
| 问题标题 | 加粗（w600）+ 求助图标（`gpp_maybe_outlined`，warn 色） |
| 问题补充 | AI 给的说明文字，`fsLabel`，可多行 |
| 选项 | 2~4 个胶囊（高 38px，`StadiumBorder`），**单选**，点选即应答 |
| 自定义兜底 | 选项区下方「自定义…」入口，点开单行输入 + 提交键；AI 没列到想要的答案时用 |
| 取消 | 卡片右上 ✕（或不响应直接发新消息）：应答 `{cancelled:true}`，AI 收到「用户未选择」继续 |

乐观摘卡：点选项立即摘卡并 POST；POST 失败不弹回（服务端兜底）。

## 5. 已拍板的决策（讨论结论）

| 决策 | 结论 | 理由 |
|---|---|---|
| 卡片形态 | 选项 + 自定义输入口兜底 | 成本极低，覆盖 AI 列不全答案的场景 |
| 一卡几问 | 单问单卡 | 决策不该批量；批量显重 |
| 超时 | **永不自动超时**（实现上限 24h，到期按「取消」收敛防内存泄漏） | 与审批不同，不涉安全；AI 等用户回来点即可 |
| 选项数 | 单选，2~4 个 | 先简单；多选等真实需求 |
| 反滥用 | 系统提示写死约束（见 §8） | 防止事事弹卡比打字还烦 |

## 6. 协议设计

沿用已验证的远程确认通路协议（形状一致，kind 换为 `"ask"`）：

```
会话 SSE   {t:"ui_request", req:{id, kind:"ask", title, message, options:string[], allowCustom:true}}
全局 SSE   {t:"ui_request", id, title}                    ← 后台会话提醒（通知用）
会话 SSE   {t:"ui_resolve", id, value? , cancelled?}      ← value=所选项文本或自定义文本
POST /api/sessions/:id/ui_response {id, value} 或 {id, cancelled:true}
           ↳ 无效 reqId → 410 {error:"request expired or already answered"}
GET  /api/sessions/:id/messages → 快照含 pendingUi[]（断线重连恢复卡片）
```

## 7. 服务端设计

1. **恢复 uiContext 桥**（从 git `4382da56` 复活 `makeUiContext`）：`bindExtensions({uiContext, mode:"rpc"})`（必须显式 `mode:"rpc"`，默认 `"print"` 会误判 hasUI）。桥内 `pendingUi Map` + request/settle + 会话卸载前全部按取消收敛。
2. **新增 ask_user 扩展**（进程内 factory，同审批扩展的挂法，不写文件污染 `~/.pi`）：

```js
pi.registerTool({
  name: "ask_user",
  label: "决策卡片",
  description: "遇到需要用户拍板的分叉点时，弹一张选择卡片请用户决策。仅在真正的分叉点使用。",
  promptGuidelines: [ /* §8 反滥用约束，SDK 会自动追加进系统提示 */ ],
  parameters: Type({ question: String(), options: Array(String(), {minItems:2, maxItems:4}), hint: Optional(String()) }),
  execute: async ({question, options, hint}, ctx) => {
    const answer = await ctx.ui.select(question, options, { timeout: 24*60*60*1000 }); // 走桥 → 卡片
    if (answer === undefined) return { output: "用户未选择（卡片被关闭或超时），请按你的最佳判断继续。" };
    return { output: `用户选择：${answer}` };
  },
});
```

- SDK 依据：`ExtensionAPI.registerTool(ToolDefinition)`（`core/extensions/types.d.ts:1279`）；`promptGuidelines` 自动追加系统提示（`ToolDefinition`，:486-488）。
- `execute` 里自定义输入兜底由卡片端实现（先 `select`，卡片上「自定义…」展开输入框，提交的文本直接作为 `value` 走 `ui_response`，桥层无感知）。

## 8. 系统提示约束（promptGuidelines 文案，反滥用）

- 仅在**真正的分叉点**使用：多个合理方案需用户偏好、执行不可逆/高成本操作前、需求本身含糊必须澄清。
- 能按常识自己定的小事（实现细节、命名、格式）**不要**问。
- 一次只问一个决策点；选项写短（每项 ≤ 12 字），必要信息放 `hint`。

## 9. 客户端设计

| 项 | 设计 |
|---|---|
| 数据 | `chat_controller`：`UiRequest{id,kind,title,message,options}` + `pendingUi` 字段 + `respondUi(id,{value|cancelled})`（乐观摘卡） |
| SSE | 会话流加 `ui_request`/`ui_resolve` 分支；全局流 `ui_request` → 后台提醒通知（复用 `Notifier.notifyIfHidden`） |
| 快照 | `useSession` 时读 `pendingUi` 恢复卡片 |
| 卡片 | 新建 `lib/widgets/ask_card.dart`（形态见 §4；可参考 git `4382da56` 的 `ui_request_card.dart` 改造） |
| 状态 | 状态点 warn 色第一优先级；轻提示「等待你决策」 |
| 多端 | 先点先得；后到端 POST 得 410，因乐观摘卡无需处理 |

## 10. 边界情况

| 场景 | 行为 |
|---|---|
| 断线/重开 app | 快照 `pendingUi` 恢复卡片 |
| 应答已过期 id | 服务端 410，前端忽略 |
| 会话被删除 | 桥卸载前所有未决按取消收敛，扩展不吊死 |
| pending 期间用户发新消息 | 照常排队/steer，卡片不消失，AI 拿到决策后一并处理 |
| 用户点 ✕ | `{cancelled:true}` → AI 收「用户未选择」，按最佳判断继续，不阻塞 |
| 旧版客户端（无卡片能力） | 看不到卡片；AI 停在等答案。设置页「检查更新」兜底，不做专门降级 |

## 11. 验收标准

1. **E2E（真服务）**：让 AI 做一个含两个方案的决策 → 卡片弹出、内容含问题与选项 → 点选 → SSE `ui_resolve` → AI 复述所选项并继续。
2. **E2E（自定义）**：点「自定义…」输入文本提交 → AI 收到该文本。
3. **E2E（取消）**：点 ✕ → AI 收「用户未选择」继续。
4. **恢复**：卡片 pending 时杀 app 重开 → 卡片仍在。
5. **多端**：两窗口同看一会话，A 点选后 B 卡片消失（resolve 广播）。
6. **widget test**：卡片渲染/点选应答/自定义输入/✕ 取消；controller 测试覆盖 SSE 分支与快照恢复。
7. 常规门禁：analyze 0 error、test 全绿、web+apk 可构建。

## 12. 不做清单（本期）

多选选项 · 一卡多问 · 超时强收敛（除 24h 兜底）· 偏好记忆/规则 · 卡片历史回看 · 旧客户端降级文案

## 13. 工作量与落点

| 文件 | 改动 | 量级 |
|---|---|---|
| `server/index.mjs` | 复活桥（git 4382da56 摘）+ ask_user 扩展 + ui_response 路由 + 快照字段 | ~140 行 |
| `app/lib/chat_controller.dart` | UiRequest/pendingUi/respondUi/SSE 分支/快照恢复 | ~90 行 |
| `app/lib/widgets/ask_card.dart` | 新建卡片 | ~220 行 |
| `app/lib/widgets/chat_screen.dart` | 插卡片 + 状态点 | ~15 行 |
| `README.md` | API 表补 ui_response / ui_* 事件 | 数行 |
| 测试 | widget + controller + E2E 脚本 | ~150 行 |

## 14. 参考

- Claude Code `AskUserQuestion` 工具：同款模型驱动问询模式
- git `4382da56`（v1.2.4）：桥/卡片/协议已真机验证过（批准/拒绝/410/重连恢复全通过），本 PRD 协议 §6 与其一致
