# 实施计划:子代理运行中可插话(child steer)

目标:子代理在跑时,用户能在详情页插话——问进度、补信息、改方向。插话走 **steer 语义**(与主聊天 ⚡ 同义):在子代理"当前工具调用结束、下一次模型调用前"进入它的上下文;不中止、不重建子代理、不打断父会话。轨迹与回给父模型的文本都带上插话记录。

不做(本期):
- 主聊天输入框 `@coder …` 直达子代理(同一输入框两种去向、并行同名要消歧)——二期看用量再定
- 图片附件、slash 命令、插话撤回/编辑
- 对**已结束**的子代理追问:子会话结束即 dispose(内存会话无落盘),要支持得先改持久化,另案
- followUp 语义(等子代理整轮做完再进):对"问进度"没意义

## 0. 约束(来自 CLAUDE.md)

- **不要重启 pibuddy 服务**:验证用 `PIBUDDY_PORT=8799 PIBUDDY_TOKEN=x node index.mjs` 另起实例
- 单文件 ≤1000 行、单 build ≤120 行;lib 内只用 `T.*` / `Palette`
- 注释只写当前约束;**锁定决策反转**(v1.2.143「详情页只读不追问」)要记进 PROJECT_MEMORY.md
- 装配级改动配路由级测试;只踩 SDK 稳定面(`steer()` / `pendingMessageCount`)

## 1. 现状与复用点

| 已有 | 位置 | 用法 |
|---|---|---|
| 运行注册表 `runs: Map<runId, run>`,`run.session` 在跑时持有子会话 | `server/subagents.mjs:177-180,205-215` | steer 直接复用:`findRun(sessionId, runId)` → `run.session.steer(text)` |
| 中止路由 `POST /children/:runId/abort` → `abortRun`(clearQueue+abort) | `server/session_routes.mjs:154-163`、`subagents.mjs:439-446` | steer 路由同款:同一 block、同一闸门、同样的 404 语义 |
| 轨迹行 `run.events`(tool/think/reply,`MAX_EVENTS=400`)、`child_update` 广播 | `subagents.mjs:222-250` | 新增 `kind:"user"` 行;steer 后 `sendUpdate(true)` 立即推一次 |
| 终稿汇总 `parentText(rs)`(闭包) | `subagents.mjs:262-278` | 提到模块作用域导出,带 `notes` 时追加「用户中途插话」小节;可单测 |
| `liteRun(r)` 随 toolResult.details.pibuddy 落盘 | `subagents.mjs:400-404` | 加 `notes`(events 里的 user 行已是轨迹,notes 给父摘要/历史用) |
| 主聊天插话链路(参照,不复用) | `sessions.mjs:198-213 runPrompt(id,text,steer)`、`radial_send_button.dart:47-51`、`models.dart:13 steered`、`bubbles_user.dart:510` | 子代理插话是独立 POST,不进父队列,不经 `cmdLock` |
| 详情页 2s 轮询 + `_eventRow` switch + 中止按钮 | `app/lib/widgets/child_detail.dart:40-75,142-146,406-418` | 加底部输入栏 + `user` 行;发送成功后 ` _fetch()` 立刻拉一次 |
| 客户端 HTTP | `app/lib/api.dart:207-212 childDetail/abortChild` | 加 `steerChild(sid, runId, text)` |
| 测试模板 | `server/test/subagents_test.mjs`(`stubRuntime` + `hitRoutes`)、`app/test/child_detail_timeline_test.dart`(`FakeApi` + `snapOf`) | 路由映射用 stubRuntime;框架文本/parentText 用纯函数单测;页面用 FakeApi `routes['POST …/steer']` |

SDK 事实(pi-coding-agent 1.9.0,`dist/core/agent-session.js:1902`、pi-agent-core `dist/agent.js:187-213,263`):
- `session.steer(text)` → `_queueUserInput` → `agent.steer(message)` 入 `steeringQueue`,每个 assistant turn 的工具调用全部结束后、下一次 LLM 调用前 drain;`steeringMode` 默认 **one-at-a-time**(一个边界放一条,多条插话分多个边界进)
- 不要求 `isStreaming`:对空闲 agent 只是入队,下次 prompt 才 drain → **我们自己守 `status === "running"`**,否则 409
- `_throwIfExtensionCommand` 只对已注册扩展命令抛;子会话无扩展 → 不抛;但 `/skill:x` 会被展开 → 文本加前置框架后不以 `/` 开头,自然规避
- `_runInputHandlers`:子会话无扩展,input handler 直通

## 2. 核心风险:问进度把子代理"问停"

用户问"进度如何?" → 模型可能答完就结束(文本无 tool call → `agent_end` → run 完成),把进度汇报当终稿交回父。三层缓解:

1. **框架文本包裹**(服务端 `steerFrame(text)`,导出纯函数):
   ```
   [用户中途插话 · 不是新任务] 下面是用户在你执行任务途中发来的消息。
   若是问题:先用 2–3 句直接回答;若是指示:按指示调整做法。
   然后在同一轮继续执行原任务——不要收尾、不要总结、不要因为这条消息结束,除非用户明确要求停止。
   <用户原文>
   ```
2. 快捷 chip「进度?」「继续」:问进度走同一框架;「继续」是"问停"后的手动兜底(run 还在才能发)
3. 不做自动检测"答完就停"(误判代价高);父模型回报里**写明**"子代理在回答插话后结束,结果可能只是中途汇报",由父决定是否重派

"了解进度"本身页面已覆盖一半(步数/当前工具/最近回复 2s 轮询);真正要模型回答的是"为什么这么久 / 接下来做什么"。

## 3. 服务端

### 3.1 `server/subagents.mjs`

```js
export const STEER_CAP = 2_000;
export function steerFrame(text) { … }                  // 纯函数,上面那段
export function parentText(rs) { … }                    // 从闭包提到模块作用域(只依赖 cap)
//   末尾:有 notes 的 run → `\n\n（用户中途插话 ${n} 条:${notes.map(cap 200).join(" / ")}）`
//   若 run.status==="completed" 且 notes 非空 → 再加一句"子代理在回答插话后结束,结果可能只是中途汇报"

// runChild:run 记录加 notes: [];  child_update 多带 steers: run.notes.length

function steerRun(sessionId, runId, text) {             // 返回 {ok,code?,queued?}
  const r = findRun(sessionId, runId);
  if (!r) return { ok: false, code: 404 };
  if (r.status !== "running" || !r.session) return { ok: false, code: 409 };
  try { await r.session.steer(steerFrame(text)); }
  catch (err) { return { ok: false, code: 400, error: String(err?.message || err) }; }
  r.notes.push(text);
  if (r.events.length < MAX_EVENTS) r.events.push({ kind: "user", text: cap(text, EVENT_TEXT_CAP) });
  r.ping?.();                                           // = runChild 里的 sendUpdate(true),挂在 run 上
  return { ok: true, queued: r.session.pendingMessageCount };
}
// runSnapshot:加 steers、pending(= session?.pendingMessageCount ?? 0)
// liteRun:加 notes
```

- 插话行由服务端在 steer 时**立即**落轨迹(不等 SDK 的 user `message_end`):详情页 2s 轮询立刻可见;SDK 那条是带框架的文本,不适合直接展示,`message_end role=user` 分支继续忽略
- 多条插话同边界交付时,第二条 user 行可能排在前一条的回复之前(one-at-a-time 分边界),接受
- 与父会话 abort 的竞态:`abortBySession` → 子 `clearQueue()+abort()` 会清掉未交付的插话,符合预期

### 3.2 `server/session_routes.mjs`(children block 内,abort 旁)

```
POST /api/sessions/:id/children/:runId/steer  {text}
  400 text required / text too long (max 2000) / SDK 抛错
  404 子代理不存在或已结束(run 不在注册表;会话未加载同此)
  409 子代理已结束(在注册表但非 running)
  200 {ok:true, queued}   queued = 子会话待交付数
```

- 不进 `cmdLock`:插话不动父队列,与父的发送/中止无需串行
- `README.md` API 表加一行(轨迹行类型补 `user{text}`)

## 4. 客户端

### 4.1 `app/lib/api.dart`
`Future<Map<String, dynamic>> steerChild(String sid, String runId, String text) => post('/api/sessions/$sid/children/$runId/steer', {'text': text});`

### 4.2 `app/lib/widgets/child_detail.dart`(597 行 → 约 720;超 750 就把输入栏拆成 `part 'child_detail_input.dart'`)
- 头注释改为"运行中可插话(steer);已结束的只读——子会话已 dispose 无落盘"
- **底部输入栏**(仅 `status == 'running'`,`Scaffold.bottomNavigationBar` + SafeArea):
  - 快捷 chip 行:「进度?」「继续」→ 直接发固定文本
  - `TextField`(maxLines 1–4,hint「插话:问进度或补充指示」,不 autofocus——进页多数是看进度)+ 发送按钮(`_sending` 时禁用)
  - 发送:`steerChild` → 成功:清空、乐观把 `{kind:'user', text}` 追加进 `_snap['events']`(服务端已落轨迹,下轮轮询不会闪掉)、`_fetch()`;409 → SnackBar「子代理已结束,无法插话」;其它失败 → SnackBar「插话发送失败」并保留输入
- **`user` 行**(`_eventRow` 加分支):节点 `Icons.front_hand_outlined`/`cs.primary`,内容 = 淡底(`cs.primary` α .08)圆角容器 + `T.fsLabel` 全文 `SelectableText`(≤2000 字不折叠);`_processSection` 计数自动包含
- reply/think/tool/running 行不动

### 4.3 可选(建议做,约 10 行):主聊天工具行「插话 N」
`models.dart ChildRun.steers`、`transcript.dart child_update` 读 `ev['steers']`、`bubbles_media.dart _childRow` 文案后缀。让主聊天一眼看出"用户已介入"。

## 5. 测试

server `test/subagents_test.mjs`:
- `steerFrame`:含原文、以 `[` 开头(不以 `/`)、原文在末尾
- `parentText`:单/并行 + notes → 含「用户中途插话」;completed+notes → 含"中途汇报"提示;无 notes 文本不变(回归)
- 路由:`stubRuntime.steerRun` 分别回 `{ok:false,code:404/409}`、`{ok:true,queued:1}` → 200/404/409;空文本 400;>2000 400

app `test/child_detail_timeline_test.dart`(+5 例):
- `user` 事件行渲染文本
- running 页有输入栏、completed 页没有
- 输入 + 点发送 → FakeServer 记到 `POST /api/sessions/s1/children/r1/steer` body `{text}`,页面出现 user 行
- 回 409 → SnackBar 文案,输入保留
- chip「进度?」→ 发出固定文本
- (running 用例结束前卸载页面,取消 2s Timer)

验证:analyze → test → build web → build apk(服务端 + 客户端都改,走全链)。

冒烟(另起实例):`PIBUDDY_PORT=8799 PIBUDDY_TOKEN=x node index.mjs`,派一个 explore 子代理读大目录;`curl -X POST …/children/<runId>/steer -d '{"text":"进度?"}'`;断言:详情 events 出现 `user` 行 → `reply` 行 → 继续有 `tool` 行 → `child_end completed`;父 toolResult 文本尾部含「用户中途插话」。

## 6. 取舍记录

- **steer 而非 followUp**:followUp 要等子代理整轮结束(= 任务完成)才进,对"问进度"没意义
- **详情页输入而非主聊天 `@name`**:主聊天忙时发送的既定语义是"排队给父",按 `@` 分流会让同一输入框两种去向,并行同名还要消歧;先做详情页,二期看用量
- **框架文本包裹而非裸转发**:防"问停" + 防 `/` 开头被当命令/模板展开;代价是子模型多看一段固定说明
- **插话行服务端立即落轨迹**(不等 SDK `message_end`):轮询立刻可见;多条同边界时行序可能先于前一条回复,接受
- **不做插话撤回**:子代理 steer 队列 one-at-a-time,窗口很短,撤回 UI 成本 > 收益
- **锁定决策反转**:v1.2.143「详情页只读不追问」→ 运行中可插话;已结束的仍只读(子会话已 dispose,无落盘)
