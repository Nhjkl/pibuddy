# worktree 阶段二(哨兵+merge) Implementation Plan

> **For agentic workers:** 本项目执行方式由 CLAUDE.md 供给——每任务派 `coder` 子代理(带 worktree:true,各自隔离副本,直接 commit 到 pibuddy/* 分支,不 merge)。主 agent 核对后合并回主线跑全量验证。Steps 用 checkbox 跟踪。

**Goal:** 阶段一 worktree 功能补两个口子——切换占用哨兵(客户端)与 merge 回主检出(服务端路由+客户端入口)。

**Architecture:** 哨兵挂在 `switchWorkspace` 唯一漏斗,数据用现成 /api/workspaces 的 running 计数;merge 是 `/api/worktrees` 域新路由,预检→merge→冲突 abort,装配沿用 createWorktrees 闭包晚绑定。三任务文件零交集可并行。

**Tech Stack:** Node 22 无框架服务端(原子写 JSON/express-free 路由)、Flutter ChangeNotifier+构造直传、test + flutter_test、真服务端交互测试用 `test/support/fake_server.dart`。

**Spec:** `docs/plans/2026-12-22-worktree-phase2-design.md`(契约/取舍/锚点都在里面,执行者两份都要读)。

## Global Constraints

- 无状态管理框架:ChangeNotifier + 构造直传 + ListenableBuilder;`app/lib` 内不许出现 `Color(0x…)`(只走 `app/lib/tokens.dart`)。
- 服务端无框架;错误响应统一 JSON `{error:...}`;路由在 `index.mjs` 用 `if (await store.handle(...)) return` 装配,先于 core 路由。
- 客户端真服务端测试:`initTestEnv()` + `ctrlFor(server)` + `until(条件)`;请求断言用 `server.hits`/`server.bodies`;持久化断言读 `Store.instance as MemStore` 的 `[K.x]`,不碰 SharedPreferences。
- 注释只写当前约束,不写变更史;单文件 ≤1000 行、单 build ≤120 行;超了用 part 拆。
- 验收命令:server `npm test` 全绿;app `flutter analyze --fatal-warnings --no-fatal-infos` 0 error/warning(存量 material 弃用 info 是基线)+ 相关 `flutter test` 全绿。
- worktree 环境注意:首次跑测试先 `npm install`(server)/ `flutter pub get`(app);flutter 命令前 `export PATH=/home/sean/.local/share/mise/installs/flutter/3.50.1/bin:$PATH`。
- coder 只 commit 不 merge 不 rebase;commit message 用中文一行说明意图。
- 服务端敏感值(token/端口)不进仓库;不改 `~/.pi/agent` 之外的绝对路径约定。

## Review Focus

1. cwd 归一不严(尾随斜杠/相对路径)→ 哨兵漏报:T3 测试用带尾随 `/` 的目标 cwd 断言仍命中占用弹层。
2. merge 冲突时 `merge --abort` 失败 → 仓库卡冲突态:T1 实现里 abort 前查 MERGE_HEAD、失败兜底 409 `{error:'abort-failed'}`(测试至少覆盖冲突路径断言仓库回到干净)。
3. 主检出正在跑会话时 merge → 必须 409 occupied 而不是静默合:T1 测试覆盖 occupied 分支。
4. 切进「worktree 本身有会话在跑」的路径也要弹哨兵(派生列表含 wt cwd):T3 测试用 wt 路径作目标 cwd 断言弹层出现。
5. merge 成功后 WorktreeCache/工作区列表未失效 → 树上残留旧 dirty 状态:T2 测试断言成功路径触发了刷新请求。

---

### Task 1: POST /api/worktrees/merge(服务端)

**Files:**
- Modify: `server/worktrees.mjs`(路由+预检+merge 执行)、`server/index.mjs`(装配传 `occupiedSession`)、`server/README.md`(API 表加一行)
- Test: `server/test/worktrees.test.mjs`(追加)
- 再生成: `server/test/contract_snapshot.json`(CONTRACT_UPDATE=1)

**Interfaces:**
- Consumes: 既有 `createWorktrees({getLive, occupied})` 工厂与 porcelain/dirty/穿越防护 helper(同文件);`index.mjs` 里 core 闭包晚绑定模式。
- Produces: `POST /api/worktrees/merge {repo, name}` → `200 {merged:true, branch, upToDate?, detail}` / `404 {error:'not-found'}` / `409 {error:'worktree-dirty'|'main-dirty'|'occupied',cwds|'merge-conflict',files|'abort-failed'}`;工厂新可选参 `occupiedSession(cwd) => boolean`(index.mjs 用 core.live 查 cwd 匹配,查法参考 `workspaces.mjs` 派生 running 的实现)。

- [ ] **Step 1: 写失败测试**(追加到 `server/test/worktrees.test.mjs`,复用既有 fake repo fixture):七个用例——①fast-forward 合并成功断言 200+branch+主检出包含 wt 提交;②已有合并(无新提交)断言 `upToDate:true`;③wt 与主检出各改同一文件制造冲突,断言 409 `merge-conflict` 带 files 数组且两边仓库回到干净(无 MERGE_HEAD);④wt 有未提交改动断言 409 `worktree-dirty`;⑤主检出有未提交改动断言 409 `main-dirty`;⑥`occupiedSession` 返回 true 断言 409 `occupied`;⑦未知 name 与 `../` 穿越 name 都 404(穿越在占用检查之前)。
- [ ] **Step 2: 跑测试确认失败** `npm test`(新用例红,旧 155 绿)。
- [ ] **Step 3: 实现**:`worktrees.mjs` 加 merge 分支;预检顺序 存在→穿越防护→wt clean→main clean→occupied→merge;`git -C top merge <branch>`,输出含 `CONFLICT` 则收集冲突文件、查 MERGE_HEAD 后 `merge --abort`(abort 失败→`{error:'abort-failed'}`),输出含 `Already up to date` 则 `upToDate:true`。
- [ ] **Step 4:** `CONTRACT_UPDATE=1 npm test` 重生成快照,再裸跑 `npm test` 全绿(旧+新)。
- [ ] **Step 5:** README API 表加 merge 行(参数/返回/错误码)。
- [ ] **Step 6: Commit**(只 add 本任务文件)。

### Task 2: worktree 行「合并回主检出」入口(客户端)

**Files:**
- Modify: `app/lib/widgets/tree_actions.dart`(worktree 菜单加项+处理器;超行数规范再拆 part)
- Test: Create `app/test/workspace_merge_test.dart`(勿动 `workspace_tree_worktree_test.dart`)

**Interfaces:**
- Consumes: Task 1 的 merge 路由契约(上方原文);客户端 api 调用与确认弹层模式照 `tree_actions.dart` 现有 `_newWorktree`/移除确认的写法;`WorktreeInfo{name,path,branch,dirty}`(`models_session.dart:174`)。
- Produces: worktree 行新动作码 `'mergewt'`;成功/失败文案映射(设计文档「客户端 merge 入口」小节原文);成功后刷新 WorktreeCache 对应 repo 与工作区列表。

- [ ] **Step 1: 写失败测试**(fake_server 模式):①worktree 行菜单出现「合并回主检出」且普通工作区行不出现;②点确认后断言 `server.bodies` 收到 `POST /api/worktrees/merge` 且带 `{repo, name}`;③409 `worktree-dirty`/`merge-conflict` 分别断言文案含「先提交」「请到终端解决」;④200 成功断言后续发出了 worktrees 列表刷新请求(Review Focus 5)。
- [ ] **Step 2: 跑测试确认失败** `flutter test test/workspace_merge_test.dart`。
- [ ] **Step 3: 实现**菜单项+确认层+结果层(文案映射)+成功刷新。
- [ ] **Step 4:** `flutter analyze --fatal-warnings --no-fatal-infos` 0 err/warn + `flutter test test/workspace_merge_test.dart` 全绿。
- [ ] **Step 5: Commit**。

### Task 3: 切换占用哨兵(客户端)

**Files:**
- Modify: `app/lib/chat_commands.dart`(`switchWorkspace` 前置检查+helper;helper 若需类本体入口则放类本体,extension 调用)
- Test: Create `app/test/workspace_sentinel_test.dart`

**Interfaces:**
- Consumes: GET /api/workspaces → `WorkspaceInfo{cwd,name,running:int,repo:String?}`(`models_session.dart:140`);POST /api/worktrees {repo}(阶段一已有,真实路由无 /create 后缀;弹层「开隔离 worktree」动作复用其返回 `{path}` 后切 `switchWorkspace(wtPath)`;FakeServer 路由键必须与服务端真实路由表一致,防自说自话)。
- Produces: `switchWorkspace` 行为契约——`persist:true` 且目标 cwd `running>0` 时先弹占用卡(文案「<name> 里已有 N 个会话在干活」,动作:开隔离 worktree 并切过去/仍要打开/取消);`persist:false` 永不弹;`running==0` 直接切。

- [ ] **Step 1: 写失败测试**:①目标 cwd 造一条 running>0 的工作区(fake server 返回),切过去断言弹层出现且默认不切换;②「仍要打开」后切换完成(openSession 发出);③「开隔离 worktree」断言 create 请求命中且最终切到返回的 wt.path;④目标 cwd `running==0` 时无弹层直接切;⑤`persist:false`(模拟启动恢复路径)无弹层;⑥目标 cwd 带尾随 `/` 仍命中弹层(Review Focus 1);⑦目标为 worktree 路径(派生列表里 cwd=wt path)同样弹(Review Focus 4)。
- [ ] **Step 2: 跑测试确认失败** `flutter test test/workspace_sentinel_test.dart`。
- [ ] **Step 3: 实现**:cwd trim 归一比较;弹层入口参考 `pickModel` 的类本体弹层模式。
- [ ] **Step 4:** analyze 0 err/warn + `flutter test test/workspace_sentinel_test.dart` 全绿。
- [ ] **Step 5: Commit**。

### Task 4(主 agent,不派 coder): 合并与全量验证

- [ ] 逐个核对三个 worktree 的 commit 与 diff(`git -C <wt> log --oneline` + 抽查);
- [ ] 按序 merge 回主线:T1 → T2 → T3(文件零交集,预期无冲突;冲突则手动裁决并说明);
- [ ] 全量:`server npm test` 全绿;`flutter analyze --fatal-warnings --no-fatal-infos` 0 err/warn;`flutter test` 全量绿;`flutter build web` + `flutter build apk --release --target-platform android-arm64`;
- [ ] 非平凡改动 → 派 `reviewer` 复审整段 diff(把验证结果写进 task);
- [ ] 移除三个 worktree(remove;分支保留)。
