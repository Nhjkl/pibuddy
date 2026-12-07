# 项目快捷按钮(project-scripts)实施路线

> 2026-12-07 · 基线 v1.2.68 · 状态:阶段 0 已交付,阶段 1 已交付(v1.2.69),阶段 2–4 待排期

## 0. 定位

**一句话**:把项目的重复动作从 AI 对话里拿出来,变成项目里的一份声明式配置;AI 只负责按规范写一次,之后 App 直接读文件渲染按钮、点了就跑、结果自己回来——**AI 是作者,不是执行者**。

四条原则,后续所有取舍都回到这里:

| # | 原则 | 含义 | 反例(不做) |
|---|---|---|---|
| 1 | 规范驱动,零魔法 | 约定目录 + `@key` 头注释 = 项目的任务清单;解析规则固定 | 扫描 package.json / Makefile 自动出按钮 |
| 2 | 配置即界面 | 头注释就是 UI 规格,改文件 = 改界面,不发版不重启 | 按钮定义存在 App 或服务端数据库里 |
| 3 | AI 只在"写"上介入 | 空项目一键生成;跑失败"交给 AI";执行路径上没有 AI | 每次发版都让 AI 思考一遍 |
| 4 | 入口在会话里 | 作者是 AI,所以生成 / 改 / 删都是发一条普通消息,可见、记入会话 | 另做一个独立的"脚本管理"页面当主入口 |

## 1. 现状基线(v1.2.68)

### 已有能力

- **规范**:`.agents/scripts/*.{sh,bash,zsh,py,js,mjs,cjs,rb,md}`,头部 `# @key value`(`.md` 可用 front matter 或 `<!-- @key -->`)。字段:title / desc / group / order / icon、`@param`(默认值、`a|b|c` 选项、`!=` 必填)、`@confirm`、`@long` + `@port`、`@cwd` / `@env` / `@shell` / `@timeout`、`@output`、`@then`、`@send`(`.md` → 给 AI 发提示词)、`@open`、`@hidden`。未知 key 忽略。向上查找就近覆盖,全局 `~/.agents/scripts` 优先级最低。
- **服务端** `server/project_scripts.mjs` + `server/index.mjs` 路由:`GET /api/scripts`(扫描 + generatePrompt / regeneratePrompt)、`POST /api/scripts/run`(必填参数 / @confirm 校验,409 防重)、`GET /api/scripts/runs/:id`(SSE:hello / step / log / done)、`POST …/abort`(带运行快照)、`GET /api/scripts/file`(白名单产物)。`## 名称` 行 = 步骤;退出码 = 成败;日志在 `/tmp/pibuddy/runs`。运行环境自动补用户级 PATH(mise shims 等)。`fs.watch` → 全局 SSE `scripts_changed`;`agent_settled` 兜底比对签名。
- **客户端** `app/lib/scripts.dart`(ScriptController:refresh / start / attach / 自动重连 / resync / stop)、`app/lib/widgets/script_button.dart`(底行「+」左侧 ▷ 钮 → 浮动菜单:运行 / 参数表单 / 确认 / 运行卡 / 交给 AI / 管理 / 让 AI 生成 / 补齐)。
- **技能** `~/.agents/skills/project-scripts/`:SKILL.md(AI 看规则写按钮)+ check.mjs(自检:未知 key、危险命令、硬编码路径、`bash -n`)。
- 本仓库自身:`release.sh`(@confirm + 参数 + 产物 APK)、`logs.sh`、`review.md`(@send)。

### 已知短板(按影响排)

| 短板 | 现状 | 归属阶段 |
|---|---|---|
| 运行是模态的 | 运行卡占 78% 屏;关掉只剩钮上小转圈,进度 / 耗时看不到 | 1 |
| 结束没有回执 | 成功什么都不留,失败留 7px 红点;发版等 80 秒不知道好没好 | 1 |
| 菜单是静态快照 | 「运行中」不更新耗时,想停要进卡 | 1 |
| 新项目冷启动靠 AI 自由发挥 | 生成提示词只有规范,没有项目线索,质量看模型 | 2 |
| 按钮健康不可见 | 缺 @desc / 危险命令 / 连续失败无处看 | 2 |
| 只在手机布局验证过 | 平板 / 桌面 web 仍走菜单 | 3 |
| 任意项目脚本可直接执行 | 没有信任门(脚本是任意代码) | 4 |
| 规范只在 README API 表里 | 第三方项目照写缺一份完整规范 | 4 |

## 2. 路线总览

| 阶段 | 目标 | 关键交付 | 发版 | 重启服务 |
|---|---|---|---|---|
| 1 跑得顺手 | 执行体验闭环 | 非模态运行 + 结束回执 + 菜单活状态 + 启动精简 | 是 | 1.1 若要服务端带摘要则要 |
| 2 写得放心 | 任何项目一键配好、配得对 | 项目线索进提示词 + 写完自检 + 维护回路 + 模板库 | 部分 | 是(线索 / 校验接口) |
| 3 任何项目都能用 | 跨栈 / 跨布局 / 多入口 | monorepo 来源提示 + 响应式 + 面板入口 | 是 | 否 |
| 4 加固 | 安全、可观测、规范冻结 | 信任门 + 运行历史 + 规范文档 | 是 | 是 |

顺序建议 1 → 2 → 3 → 4;阶段 2 的大部分是 skill / 提示词工作,可与 1 并行。每阶段独立发版,只有服务端改动才需要重启。

## 3. 分阶段

### 阶段 1 · 跑得顺手(执行体验)

目标:像遥控器——按一下就动,过程和结果自己回来找你,不打断聊天。

| # | 项 | 做什么 | 落点 |
|---|---|---|---|
| 1.1 | 非模态运行 | 运行卡关闭 ≠ 收场:收成消息列表顶部状态小条「发版 · 12s ▸」(复用 `CollapseRunsPill` 的位置和样式),点回卡;`@long` 脚本收成常驻条带端口入口 | `app/lib/widgets/chat_screen.dart`、`script_button.dart` |
| 1.2 | 结束回执 | 结束 toast「「发版」完成 · 84s · 查看」;失败直接给「交给 AI」(预填修复提示词);app 在后台时走 `Notifier.showAsk` 同款本地通知 | `app/lib/scripts.dart`、`app/lib/notify.dart` |
| 1.3 | 菜单活状态 | 菜单订阅 controller 重建:运行中项「· 12s」+「停止」;AI 忙时「让 AI 生成 / 补齐」显示禁用而不是点了才提示 | `script_button.dart`、`radial_menu.dart` |
| 1.4 | 启动精简 | 参数全有默认值 → 跳过表单(长按进表单);记住上次参数(按脚本 id 本地存);确认框正文用 desc「会提交 git、替换 APK」,路径缩小字 | `script_button.dart` |
| 1.5 | 运行卡整理 | 结束时顶部一行摘要(耗时 / 步骤 / 产物);日志按步骤折叠,默认展开最后一步;「复制最后 50 行」 | `script_button.dart`,服务端 `done` 事件带 `summary` |

验收:发版从点 ▷ 到收到完成提示,全程不需要停留在运行卡;聊天中跑日志不打断;各状态有空 / 运行中 / 结束三态截图。

### 阶段 2 · 写得放心(作者侧)

目标:任何一个项目,空态点一下,5 分钟内得到 3–5 个能用、合规的按钮;坏了有回路修。

| # | 项 | 做什么 | 落点 |
|---|---|---|---|
| 2.1 | 项目线索进提示词 | `generatePrompt` 附服务端只读收集的线索:顶层文件 / 目录、package.json scripts / Makefile / justfile / CI 配置 / 发布脚本 / git remote、已有脚本清单。**线索只给 AI 看,App 仍只渲染 AI 写出的文件**(守原则 1) | `server/project_scripts.mjs` `describeScripts` |
| 2.2 | 写完即自检 | 服务端扫描时跑 check.mjs 的纯解析部分(不执行脚本),`GET /api/scripts` 带 `warnings`;管理页显示「2 个按钮缺 @desc · 1 个危险命令未加 @confirm」,点开预填让 AI 修 | `project_scripts.mjs`、`script_button.dart` 管理页 |
| 2.3 | 维护回路 | 「交给 AI」预填带日志尾 + 脚本内容 + desc;AI 改完 `scripts_changed` 到达时若 title / desc / 参数有变化 → toast「按钮「发版」已更新」;管理页按上次运行结果排序(失败优先) | `script_button.dart`、`scripts.dart` |
| 2.4 | 模板库 | skill 内附常见栈模板片段(flutter / node / python / go / rust 的 check · build · release · logs),AI 按线索套用;`~/.agents/scripts` 给两个全局示例(打开项目主页、读 README) | `~/.agents/skills/project-scripts/` |
| 2.5 | 生成后引导 | 首次生成完成 → 菜单首项高亮 / 一次性提示「已生成 N 个按钮」 | `script_button.dart` |

验收:任选 3 个不同栈的真实项目(非本仓库),从空态点「让 AI 生成」,每个 ≤5 分钟得到 3–5 个按钮,check.mjs 0 error;首次运行成功率手工记一轮。2.4 不用发版。

### 阶段 3 · 任何项目都能用(通用化)

| # | 项 | 做什么 |
|---|---|---|
| 3.1 | monorepo / 多级 | 就近覆盖已有;进入子目录项目时提示「上级还有 N 个按钮」;管理页标来源(本项目 / 上级 / 全局) |
| 3.2 | 响应式布局 | 宽度 ≥600(平板 / 桌面 web)▷ 钮展开为输入框上方 chip 条,不进菜单;手机保持菜单 |
| 3.3 | 其它入口 | 工作区切换面板每项显示按钮数;`/` 技能面板里列出按钮(可点) |
| 3.4 | 远程服务端说明 | 脚本在服务端所在机器执行(cwd 是服务端路径),文档写明;不做远程执行协议 |

验收:flutter / node / python 三个项目各配一次,规范不改;平板上不进菜单直接可点。

### 阶段 4 · 加固与运维

| # | 项 | 做什么 |
|---|---|---|
| 4.1 | 信任门 | 未 trust 的项目(对齐 `~/.pi/agent/trust.json`)首次运行脚本前弹「信任此项目的脚本?」——脚本即任意代码执行;服务端可配 `disableScripts` |
| 4.2 | 运行历史 | 管理页「最近运行」列表(脚本 / 耗时 / 状态 / 时间),点看日志;runs 目录索引接口 |
| 4.3 | 安全加固 | check.mjs 危险模式扩展(`curl \| sh`、`chmod 777`、写 `/etc`);默认超时可配;日志脱敏(token 模式) |
| 4.4 | 规范冻结 | 头部可选 `@version`;核心 key 冻结、未知 key 继续忽略;规范独立成 `docs/project-scripts-spec.md`,第三方项目可照写 |
| 4.5 | 可观测 | 服务端日志带 runId;客户端 `ErrorLog` 记脚本失败摘要 |

验收:未信任项目无法一键执行;运行历史可查;规范文档完整到第三方项目照写即过 check.mjs。

## 4. 不做的事

- 定时 / 触发器(git push 自动发版)——按钮是人点的,自动化的边界留到有明确需求
- 流水线 / 依赖编排、容器隔离、云端"按钮市场"
- 跨设备同步脚本——脚本随仓库走,已经是答案
- 服务端存按钮定义——违反原则 2

## 5. 风险

| 风险 | 对策 |
|---|---|
| 后台本地通知需要 Android 通知权限 | 首次启动脚本时请求;拒绝则只走 in-app toast |
| 项目线索收集拖慢 `GET /api/scripts` | 线索只在生成提示词时算(单独接口或 `?hints=1`),扫描走原缓存 |
| 规范膨胀 | 核心 key 冻结(4.4),新需求先过"能否用 .md + @send 让 AI 做" |
| 更新提示变噪音 | 仅当 title / desc / 参数变化才 toast,纯脚本内容改动不提示 |
| AI 生成的脚本质量不稳 | 2.2 自检 + 2.4 模板 + 「交给 AI」带完整上下文;check.mjs 卡 0 error |
