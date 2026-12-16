# 实施计划:委派统一走 PiBuddy 子代理(弃用 pi-task `task`)

> 2026-12-16 用户拍板「统一走派巴迪的子代理功能」。本文 = 现状盘点 + 能力对照 + 分阶段路线。
> P0 已落地(约定/文档),P1 起是代码改动,逐项派 `coder`,每项过 analyze → test → build web → apk。

## 0. 结论与理由

- 之前两套并存:
  - PiBuddy `subagent`(`server/subagents.mjs`,v1.2.143–146):进程内子会话,`child_begin/update/end` 走父会话 SSE,客户端画「子代理 · 名 · 步数 · 时长」行 + 折叠条 👥 chip + 详情页;轨迹/终稿落在父会话 toolResult 的 `details.pibuddy.runs`,重启后仍可查。
  - pi-task 0.21.0 的 `task`/`agents`(用户包,`~/.pi/agent/settings.json`):worker 在独立 tmux/HerdR 进程跑,父会话只拿回 `<task id=… state="running"/>` 文本与最终结果;客户端只画普通工具行,无过程、无轨迹、无详情页。
- 两者无工具名冲突(pi-task 只注册 `agents` 与 `task`),但 CLAUDE.md 曾规定 coder 走 `task`,于是编码/审查委派在界面上全部不可见——用户在手机上看不到任何「子代理」痕迹。
- 决定:**所有委派改走 `subagent`;pi-task 不再用于委派**(P2 从用户环境移除)。
- 「子项目」按「子任务/子会话」理解(仓库内无此概念);若用户另有所指再补。

## 1. 能力对照(迁移要补的缺口)

| 能力 | pi-task `task` | PiBuddy `subagent` | 处理 |
|---|---|---|---|
| UI 可见(行 / chip / 详情页 / jsonl 轨迹) | ✗ | ✓ | 迁移动机 |
| agent 定义 | `~/.pi/agent/agents/*.md` + 内置 | 同一目录;frontmatter 子集 name/description/tools/model/thinking/enabled/readonly/disallowed_tools;`models:` 列表不认(advisor.md 现被忽略) | P1-d 解析 `models` 取首个 |
| coder 写权限 | ✓ | ✓ coder.md `tools: read, grep, find, ls, bash, write, edit`(只有 `readonly: true` 才锁回只读四件套) | 已验证(本次 review 即走 `subagent`) |
| 上下文文件 / 扩展 / MCP / skill | 子进程完整加载 | `noContextFiles` + `noExtensions`:不读 CLAUDE.md、无 ask_user/MCP;skill 照常加载(SDK `noSkills` 未设) | P1-a frontmatter `context: true` 让实现型 agent 读 CLAUDE.md;之前靠 task 明示「先读 CLAUDE.md」 |
| 并行 | ✓ background | `tasks[]` ≤8,同时 4,同步占轮 | 约定:同轮并行用 `tasks` |
| 后台 / 续跑 / 跨会话 | ✓ background、task_id 续跑 | ✗(占当前轮;父 abort 级联中止子;期间用户消息按 followUp 排队,不中断) | 接受;长任务拆小;P3 视需求 |
| 中止 | — | `POST /children/:runId/abort` + 父会话 abort 级联 | 已有 |
| 简洁模式重开会话 | — | `liteMessages` 滤掉 toolResult → 子代理行消失(`childRunsSummary` 读不到 runs) | P1-b 豁免带 `details.pibuddy.runs` 的 toolResult |
| 工具描述 | — | 仍写「isolated read-only-capable sessions」 | P1-e 改措辞 |

## 2. 阶段

- **P0(本文,已完成)**:CLAUDE.md「子代理委派」改写为统一走 `subagent`;task 自包含模板(目标/路径:行号/验收/非目标/写权限/验证命令;coder 加「先读 CLAUDE.md 与 dart-*、flutter-* skill」);PROJECT_MEMORY 记决策;首次用 `subagent` 跑 `reviewer` 验证链路(子代理行/详情页)。
- **P1 PiBuddy 小改**(各自 ≤ 半天,派 coder;回归门 `server/test/subagents_test.mjs`、`app/test/child_run_test.dart`、`server/test/agent_defs_test.mjs`):
  - a. `server/agent_defs.mjs` / `server/subagents.mjs`:frontmatter 新键 `context: true`(默认 false)→ `runChild` 里 `makeResourceEnv` 不传 `noContextFiles`,让 coder 这类实现型 agent 自动拿到 CLAUDE.md/AGENTS.md;管理页与编辑表单加「读上下文文件」开关。
  - b. `server/messages.mjs` 简洁模式:`liteMessages` / `liteEvent` 对带 `details.pibuddy.runs` 的 toolResult 置顶豁免(可只留 runs 摘要、剥正文),保证重开会话仍有子代理行与详情入口。
  - c. `parseAgentMeta` 支持 `models:` 列表(取首个作为 model),advisor.md 现状被静默忽略。
  - d. 子代理管理页列表显示 tools 数/是否可写/model/上下文开关,一眼看出谁能写代码。
  - e. `subagent` 工具 description/promptGuidelines 去掉「read-only-capable」,补「写权限由 agent 定义决定;给实现型 agent 的 task 必须自包含」。
- **P2 移除 pi-task**(用户操作,确认无其它会话/扩展依赖 `task`/`agents` 后):从 `~/.pi/agent/settings.json` packages 去掉 `npm:@heyhuynhgiabuu/pi-task`;README/PROJECT_MEMORY 同步;CLAUDE.md 保留一句「不用 pi-task」作为历史提醒。
- **P3(可选,待真实需求)**:`subagent` 后台模式——不占轮、完成后经 `notice_ledger` 发提醒;或 `model` 运行时参数覆盖 frontmodel。

## 3. 验证门

- 每个 P1 项:`flutter analyze --fatal-warnings --no-fatal-infos` → `flutter test` → `npm test` → build web → build apk。
- 端到端(手机):派一次 coder → 看到子代理行 + 👥 chip;点进行详情页;杀进程重开 → 行仍在(P1-b 后简洁模式也仍在);中止按钮可用。

## 4. 风险与对策

- 子会话不自动读 CLAUDE.md → coder 漏规范:P1-a 前靠 task 明示「先读 CLAUDE.md」。
- 同步占轮:长审查期间用户只能等或 followUp 排队,与 pi-task 后台体验不同——提前告知;长任务拆小或 P3。
- 子代理模型:frontmatter 优先(coder.md 指 `bigmodel/glm-5.3-flash`),否则继承父;大改动想要更强模型需改 frontmatter 或 P3 加参数。
- 并行 `tasks` 同时只跑 4 个,第 5 个起排队;任务数 ≤8。
