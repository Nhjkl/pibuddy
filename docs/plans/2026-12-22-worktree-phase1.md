# Worktree 工作区 阶段 1 — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.
> **PiBuddy 执行口径**：每个 Task 派给 `coder` 子代理（自包含 task），非平凡 Task 完成后 `reviewer` 复核；主 agent 负责核对 diff 与复跑验证。

**Goal:** 给 PiBuddy 加 git worktree 工作区基建（建/列/删 + 客户端树入口），并让 subagent 工具能把 worker 派进独立 worktree。

**Architecture:** 服务端新域 `worktrees.mjs`（照 `workspaces.mjs` 的 `{ handle }` 路由模式）+ `subagents.mjs` 注入 worktree 依赖 + 客户端工作区树弹层加 worktree 分组。worker 仍是 in-memory 子会话，只是 cwd 换成 worktree。

**Tech Stack:** Node（无框架，git 经 `execFile`）、Flutter/Dart（ChangeNotifier + ListenableBuilder）、node:test、flutter test。

**Spec:** `docs/plans/worktree-orchestration-design.md`（设计裁决全在这里：repo 归一 toplevel、信任继承、remove 占用检查优先、分支保留等，实现前先读）。

## Global Constraints

- 服务端零 npm 依赖新增；git 一律 `child_process.execFile` 调用。
- 域文件自带头注释（职责 + 约束），注释只写当前约束不写变更史。
- 客户端颜色只走 `T.*`/`Palette`（`tokens.dart`），不许出现 `Color(0x…)`；单文件 ≤1000 行。
- **不重启 8788 的 pibuddy 服务**（当前 AI 会话跑在里面）；冒烟/契约一律 `PIBUDDY_PORT=8799 PIBUDDY_TOKEN=x node index.mjs` 另起实例，用完**按 PID kill**，禁止 `pkill -f 'node index.mjs'`。
- server 测试：`npm test`（glob `*.test.mjs`/`*_test.mjs`）；契约快照独立跑 `node --test test/contract_shapes.mjs`（需 8799 实例存活，不可达则 SKIP）。
- app 验证：`flutter analyze --fatal-warnings --no-fatal-infos` 0 error/warning → `flutter test` 全绿。
- API 形状变化必须同步两处：`README.md` API 全表 + 契约快照（`CONTRACT_UPDATE=1` 对 8799 实例重生成）。
- 测试里的 agentDir 用 `PI_CODING_AGENT_DIR` 密封到临时目录（`test/helpers.mjs` 的 `tmpDir`），绝不碰真实 `~/.pi/agent`。

## Review Focus

1. **repo 入参是子目录**：从 repo 子目录发起的创建/列表必须与从 toplevel 发起完全一致（归一后锚 toplevel）。→ Task 1「create: 子目录入参归一」测试钉住。
2. **git 缺失/非 git 目录**：`GET /api/worktrees` 与 create 对非 repo 返回 400 且不抛未处理异常；git 不在 PATH 时列表报错文案可读。→ Task 1「非 git repo 400」测试。
3. **remove 撞活会话**：worktree 内有活会话（live 表或运行中 worker）时 remove 409，`force:true` 也不豁免。→ Task 1「occupied」测试。
4. **非 git cwd 的 subagent worktree 派工**：工具返回错误文本让父 agent 降级，不抛异常炸会话。→ Task 3「planWorktree: 非 git cwd」测试。
5. **CJK/空任务名的 worktree 命名**：slug 只留 `[a-z0-9-_]`，空串兜底 `wt`，随机后缀防撞。→ Task 1「slugify」测试。

---

### Task 1: 服务端 worktree 域 `server/worktrees.mjs`

**Files:**
- Create: `server/worktrees.mjs`
- Create: `server/test/worktrees.test.mjs`

**Interfaces:**
- Consumes: `send/readBody`（`http.mjs`）、`isProjectTrusted/trustProject`（`trust.mjs`，签名 `trustProject(cwd, agentDir)`）、`getAgentDir`（SDK）、`tmpDir`（`test/helpers.mjs`）。
- Produces（后续 Task 依赖，签名逐字）:
  - `createWorktrees({ getLive, occupied })` → `{ handle(req, res, url): Promise<boolean>, create({ repo, name? }): Promise<{ name, path, branch, top, rel }>, list(repo): Promise<Array<{ name, path, branch, dirty }>>, remove(repo, name, force?): Promise<{ ok: true }> }`
  - `slugify(s: string): string`（导出，Task 3 复用）
  - `create` 的 `rel` = `path.relative(top, 归一前入参目录)`（Task 3 的 child cwd 镜像用）
- 路由：`GET /api/worktrees?repo=<abs>`、`POST /api/worktrees`（body `{repo, name?}`）、`POST /api/worktrees/remove`（body `{repo, name, force?}`）。语义全按 spec §五 S1：toplevel 归一、存 `<top父>/<top名>-wt/<name>/`、`git worktree add --no-track -b pibuddy/<name>`、include 复制表 `[".env",".env.local",".env.development",".env.production",".env.test"]`（存在才复制，跳过软链）、重名 409、非 git 400、列表只列 `-wt/` 目录下条目（解析 `git worktree list --porcelain`）、remove 占用检查优先于 force、dirty 需 force、分支一律保留、失败回滚（`git worktree prune` + 清半建目录）、信任继承（源 top 已信或无需信才 `trustProject(wt)`）。

- [ ] **Step 1: 写失败测试** `server/test/worktrees.test.mjs`。测试用例名与关键断言：
  - `slugify: 中文/符号/空串` — `slugify("修 复-Login!登录")` 只含 `[a-z0-9-_]` 且非空；`slugify("")` === `"wt"`。
  - `create: 建 worktree+分支+include+信任继承` — 临时真 git repo（`git init` + `git -c user.email=t@t -c user.name=t commit --allow-empty -m init`），写入 `.env`，先 `trustProject(top, agentDir)`，`create({repo: top})` → 断言目录在 `<top>-wt/<name>/`、分支 `pibuddy/<name>`、`.env` 已复制、`isProjectTrusted(wtPath, agentDir)===true`、返回值含 `top`/`rel===''`。
  - `create: 源未信不继承` — 不 trust 源 repo，断言 `isProjectTrusted(wtPath)===false`。
  - `create: 子目录入参归一` — repo 入参传 `<top>/sub`（建子目录），断言 worktree 建在 `<top>-wt/` 下且 `rel==='sub'`。
  - `create: 非 git repo 400`（走 `handle`，`mockReq/mockRes` 模式照 `workspaces.test.mjs`）— 断言 `res.code===400`。
  - `create: 重名 409` — 同 `name` 二次 create，断言 `res.code===409`。
  - `list: 只列 -wt 下,含 dirty/branch` — 建 1 个 worktree + 在里面 `git` 写一个未跟踪文件，断言 list 恰 1 项、`dirty===true`、`branch` 前缀 `pibuddy/`；再建一个外部手工 worktree（`git worktree add` 到别的路径），断言不被列出。
  - `remove: clean 成功/dirty 拒绝/force 放行` — 分别断言成功、409、force 后目录消失且分支仍在（`git branch --list pibuddy/<name>` 非空）。
  - `remove: occupied 409 即便 force` — `occupied: () => true` 注入，断言 409 且目录仍在。
- [ ] **Step 2: 跑测试确认失败** — `cd server && node --test test/worktrees.test.mjs` → FAIL（模块不存在）。
- [ ] **Step 3: 实现 `server/worktrees.mjs`** — 常规实现无歧义，不写方法体；两个实现要点：porcelain 解析按 `worktree <path>`/`branch <ref>`/`detached` 成对扫描；include 复制用 `fs.copyFile`（`COPYFILE_EXCL` 语义：目标已存在则跳过）。
- [ ] **Step 4: 跑测试确认通过** — 同 Step 2 命令 → 全 PASS。
- [ ] **Step 5: Commit** — `git add server/worktrees.mjs server/test/worktrees.test.mjs && git commit -m "server: worktree 域(建/列/删+信任继承+占用检查)"`

### Task 2: 工作区派生列表加 `repo` 字段

**Files:**
- Modify: `server/workspaces.mjs`
- Modify: `server/test/workspaces.test.mjs`

**Interfaces:**
- Consumes: Task 1 无依赖（本 Task 自包含）；`execFile`。
- Produces: 派生项与 GET 回包的 workspaces[] 每项多 `repo: string|null`（toplevel 绝对路径或 null）；导出纯函数 `resolveRepoTop(cwd: string): Promise<string|null>`（`git rev-parse --show-toplevel`，任何失败 → null）。`fromRecent` 兜底项固定 `repo: null`。

- [ ] **Step 1: 写失败测试**（追加到 `workspaces.test.mjs`）：
  - `resolveRepoTop: git 目录回 toplevel/非 git 回 null/目录不存在回 null` — 对临时 git repo 断言 `await resolveRepoTop(top) === realpath(top)`、对非 git 临时目录断言 null、对不存在路径断言 null。
  - `GET /api/workspaces: 派生项带 repo,fromRecent 项 repo null` — 沿用现有 recent 驱动模式断言字段存在。
- [ ] **Step 2: 跑测试确认失败** — `cd server && node --test test/workspaces.test.mjs` → FAIL。
- [ ] **Step 3: 实现** — `deriveWorkspaces` 内 items 组装后 `item.repo = await resolveRepoTop(item.cwd)`（在 `wsCache` TTL 缓存内，天然限频）；GET 的 fromRecent 分支补 `repo: null`。
- [ ] **Step 4: 跑测试确认通过** → 全 PASS（现有用例不回归）。
- [ ] **Step 5: Commit** — `git commit -am "server: 工作区派生项加 repo(toplevel) 字段"`

### Task 3: subagent 工具 `worktree` 参数

**Files:**
- Modify: `server/subagents.mjs`
- Modify: `server/test/subagents_test.mjs`

**Interfaces:**
- Consumes: Task 1 的 `createWorktrees(...).create({repo, name?}) → {name, path, branch, top, rel}` 与 `slugify(s)`。
- Produces:
  - `createSubagentRuntime({ getModelRuntime, worktrees? })` — `worktrees` 可选注入（Task 4 接线）。
  - `runtime.isPathBusy(p: string): boolean` — 任一 `status==="running"` 的 run 的 `cwd === p` 或在其前缀下。
  - run 记录新增 `cwd`（原记录没有）与 `worktree: {name, path, branch} | null`；`child_begin` 帧新增 `worktree` 字段（有才带）；`liteRun(r)` 输出含 `worktree`（进 toolResult `details.pibuddy.runs` 轨迹）。
  - 工具 schema：`parameters` 增加 `worktree: Type.Optional(Type.Boolean({ description: "在新建的独立 git worktree 里运行本子代理（并行 tasks 时每个任务各自一个 worktree）。需要父会话 cwd 是 git 仓库。" }))`。
  - 导出纯函数 `planWorktree({ worktrees, enabled, task, cwd }): Promise<{ wt?, childCwd, error? }>` — enabled=false 时 `{childCwd: cwd}`；enabled=true 时调 `worktrees.create({repo: cwd, name: slugify(task)})`，`childCwd = wt.rel ? path.join(wt.path, wt.rel) : wt.path`；create 抛错/未注入 → `{error: "subagent: worktree 创建失败：<原因>。可去掉 worktree 参数重试。"}`。execute 里单任务与 tasks 并行两条路径都先过 `planWorktree`，有 `error` 直接返回错误文本 toolResult（不启动该 worker，不影响其余 job——并行模式逐 job 判定）。

- [ ] **Step 1: 写失败测试**（追加到 `subagents_test.mjs`）：
  - `planWorktree: 未启用直通` — enabled:false → `childCwd===cwd` 且不调 fake create。
  - `planWorktree: 启用时建 worktree 并镜像子目录` — fake `worktrees.create` 返回 `{path:"/wt", rel:"sub"}` → `childCwd==="/wt/sub"`；fake 记录收到的 `repo`/`name`（name===slugify(task)）。
  - `planWorktree: 非 git cwd → error 文本` — fake create 抛 `Error("not a git repo")` → `result.error` 含「worktree 创建失败」与「去掉 worktree 参数」。
  - `isPathBusy: 运行中命中/已完成不命中/子路径命中` — 直接对纯逻辑断言（runs 用假记录数组；若实现走导出纯函数则以该函数为准）。
- [ ] **Step 2: 跑测试确认失败** — `cd server && node --test test/subagents_test.mjs` → FAIL。
- [ ] **Step 3: 实现** — `createSubagentRuntime` 收 `worktrees`；execute 内在 `broadcast child_begin` 之前 `planWorktree`（child_begin 帧按有无 wt 补 `worktree` 字段）；`runChild` 的 opts.cwd 与 run 记录用 `childCwd`，run.worktree 记 wt；schema 加参数。
- [ ] **Step 4: 跑测试确认通过** → 全 PASS。
- [ ] **Step 5: Commit** — `git commit -am "server: subagent 支持 worktree 隔离派工"`

### Task 4: index.mjs 装配 + README + 契约快照

**Files:**
- Modify: `server/index.mjs`
- Modify: `README.md`（API 全表）
- Regenerate: `server/test/contract_snapshot.json`

**Interfaces:**
- Consumes: Task 1 `createWorktrees`、Task 3 `createSubagentRuntime({..., worktrees})`。
- Produces: 运行中的三条 `/api/worktrees*` 路由。

- [ ] **Step 1: 装配** — `index.mjs` 里在 `const core = createSessionCore(...)` 之前建 `const worktrees = createWorktrees({ getLive: () => core.live, occupied: (p) => core.subagents.isPathBusy(p) });`（闭包晚绑定，core 初始化后才被调用），`createSubagentRuntime({ getModelRuntime: () => modelRuntime, worktrees })`；`route()` 里 `wsStore.handle` 之后加 `if (await worktrees.handle(req, res, url)) return;`。
- [ ] **Step 2: 冒烟** — 起 `PIBUDDY_PORT=8799 PIBUDDY_TOKEN=x node index.mjs`（记 PID）：对临时 git repo 依次 `curl` create → list → remove，三连全成功；`kill <PID>`。
- [ ] **Step 3: README API 表** — 三条路由各一行（方法/路径/入参/行为），风格照现有表。
- [ ] **Step 4: 契约快照重生成** — 8799 实例存活时 `cd server && CONTRACT_UPDATE=1 node --test test/contract_shapes.mjs`，然后不带 CONTRACT_UPDATE 复跑确认 PASS（无实例时会 SKIP，属正常）。
- [ ] **Step 5: 全量 server 测试** — `npm test` 全绿。
- [ ] **Step 6: Commit** — `git commit -am "server: 挂载 /api/worktrees 路由 + README/契约快照"`

### Task 5: 客户端 — 工作区树 worktree 分组与新建/移除

**Files:**
- Modify: `app/lib/models_session.dart`（`WorkspaceInfo` + 新 `WorktreeInfo`）
- Modify: `app/lib/workspace_tree_store.dart`
- Modify: `app/lib/widgets/tree_actions.dart`、`app/lib/widgets/tree_rows.dart`
- Create: `app/test/workspace_tree_worktree_test.dart`

**Interfaces:**
- Consumes: Task 2 的 `repo` 字段、Task 4 的三条路由。
- Produces:
  - `class WorktreeInfo { final String name, path, branch; final bool dirty; factory WorktreeInfo.fromJson(Map<String,dynamic>) }`（`models_session.dart`，紧挨 `WorkspaceInfo`）。
  - `WorkspaceInfo` 增加 `final String? repo;`（构造可选参数默认 null，fromJson 读 `j['repo']`，非 String 视为 null）。
  - store 新增：`Map<String, List<WorktreeInfo>> worktrees`（key=repoTop）、`Map<String, String> wtErr`、`Future<void> loadWorktrees(String repoTop)`（`GET /api/worktrees?repo=…`，失败写 wtErr）。
  - 动作（tree_actions.dart）：`_wsActions` 里 `w.repo != null` 时追加 ListTile「新建 worktree」（返回码 `'newwt'`）→ 输入弹层（TextField 可空=自动，提交 `POST /api/worktrees` `{repo: w.repo, name?}`）→ 成功后 `store.loadWorktrees(w.repo!)` + 展开该工作区；`_removeWorktree(WorktreeInfo wt, String repoTop)` — dirty 时 `confirmDialog`，`POST /api/worktrees/remove` `{repo, name, force}`，409 时 toast 服务端 error 文案。
  - 行（tree_rows.dart）：展开的 repo 工作区节点在会话行之后追加 worktree 区块 —— 小节头「worktree」+ `_wtRow(WorktreeInfo)`：`Icons.call_split_rounded`、名字+分支、dirty 圆点；tap = `Navigator.pop` + `c.switchWorkspace(wt.path)`；long-press = `_removeWorktree`。图标/颜色只走 `T.*`/`Palette`。

- [ ] **Step 1: 写失败 widget 测试** `app/test/workspace_tree_worktree_test.dart` — 用 `test/support/fake_server.dart`（`initTestEnv()` + `ctrlFor(server)`）：`routes` 兜底加 `/api/worktrees`（返回 1 条假 worktree）与 `/api/workspaces`（workspaces[] 带 `repo`），断言：展开 repo 节点后 worktree 行可见（find 文本=分支名）；长按 worktree 行触发 remove 且 `server.hits` 含 `/api/worktrees/remove`；repo 行菜单含「新建 worktree」（`w.repo != null` 才有）。
- [ ] **Step 2: 跑测试确认失败** — `cd app && flutter test test/workspace_tree_worktree_test.dart` → FAIL。
- [ ] **Step 3: 实现** — 按 Interfaces 逐个落；`loadWorktrees` 挂进 `_toggleWs` 展开路径（`w.repo != null` 时随 `loadSessions` 一起拉）。
- [ ] **Step 4: 跑测试确认通过** → PASS；`flutter analyze --fatal-warnings --no-fatal-infos` 0 error/warning。
- [ ] **Step 5: Commit** — `git commit -am "app: 工作区树 worktree 分组+新建/移除"`

### Task 6: 客户端 — 子代理详情页 worktree 标识

**Files:**
- Modify: `app/lib/transcript.dart`（`ChildRun` + `child_begin` 解析）
- Modify: `app/lib/widgets/child_detail.dart`
- Modify: `app/test/child_run_test.dart`（或 child_detail_timeline_test.dart，择近者）

**Interfaces:**
- Consumes: Task 3 的 `child_begin.worktree` 帧（`{name, path, branch}`，缺省无该 key）。
- Produces: `ChildRun` 增加 `final Map<String, String>? worktree;`（构造可选、整条替换时保留）；child_detail header 在非 null 时加一行 `branch` 文本（`T.fsMicro` + `onSurfaceVariant`，图标 `Icons.call_split_rounded`）。

- [ ] **Step 1: 写失败测试** — child_begin 帧带 `worktree:{name,path,branch}` 时 ChildRun 解析出该字段；child_detail 渲染出分支名。帧无 worktree 时行为与现在一致。
- [ ] **Step 2: 跑测试确认失败** — `flutter test test/child_run_test.dart` → FAIL。
- [ ] **Step 3: 实现** — transcript.dart 的 `_applyChild`（child_begin 分支，transcript.dart:84 附近）读 `ev.raw['worktree']`；child_detail.dart header 加行。
- [ ] **Step 4: 跑测试确认通过** → PASS；analyze 0 error/warning。
- [ ] **Step 5: Commit** — `git commit -am "app: 子代理详情页显示 worktree"`

### Task 7: 全链验证收尾

**Files:** 无新改动（只验证 + 补漏）。

- [ ] **Step 1: server** — `cd server && npm test` 全绿；`node --test test/contract_shapes.mjs`（8799 实例存活时）PASS。
- [ ] **Step 2: app** — `flutter analyze --fatal-warnings --no-fatal-infos` 0 error/warning → `flutter test` 全绿。
- [ ] **Step 3: 构建** — `flutter build web && flutter build apk --release --target-platform android-arm64`。
- [ ] **Step 4: 真机口径冒烟（可选，不阻塞）** — 8799 实例上用临时 git repo 走一遍：建 worktree → `openSession` 绑 wt 路径 → GET workspaces 里该项 `repo` 正确。
- [ ] **Step 5: Commit（如有补漏）** 并汇报。

## Self-Review 结论

- 覆盖：spec §五 S1→Task 1/2/4，S2→Task 3，S3→Task 5/6，S4 测试→各 Task 测试步 + Task 7；spec §七开放点中 1/2 由 Task 3 错误文本与 Task 5 弹层落地，3/4 已在 Task 1 实现要点钉死。
- 类型一致：`create` 返回 `{name, path, branch, top, rel}` 在 Task 1/3 一致；`repo` 字段语义在 Task 2/5 一致。
- Review Focus 五项均有归属测试（Task 1×3、Task 3×1、Task 1 slugify×1）。
