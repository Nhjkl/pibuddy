# worktree 阶段二设计:并发哨兵 + merge 回主检出

日期: 2026-12-22 · 状态: 已按推荐确认(用户缺席,卡片自动取推荐)
上游: `docs/plans/worktree-orchestration-design.md`(阶段一已交付 v1.2.177)。原「阶段二=落盘任务组(B 形态)」顺延为阶段三;本阶段先把阶段一留的两个口子补上。

## 意图

阶段一给了隔离能力但留了两个口子:①同目录并发无任何提示(两个 agent 挤一个目录依然可能);②成果回主线要手敲 `git merge`。本阶段补齐这两步,形成 Orca「隔离 → 干活 → 合并时刻」闭环的最小可用版。

## 目标

- **哨兵**: 用户主动切到「有会话正在跑 prompt」的工作区时,弹占用卡,可一键转开隔离 worktree。
- **merge**: worktree 成果一键合回主检出;预检 + 冲突回滚;分支永不自动删。

## 非目标 / 反目标

- 不做冲突解决 UI——冲突推给人在终端解决(Orca 同款;反目标)
- 不做硬锁/服务端 prompt 拦截——哨兵是提示不是锁
- 不做 CoW / 延迟命名 / 落盘任务组 / pibuddy.yaml(阶段三候选)
- 启动恢复不触发哨兵(`switchWorkspace(persist:false)` 不查占用)

## 方案取舍

- **哨兵 A(选定)**: 客户端 `switchWorkspace` 漏斗处查占用——数据客户端本来就有(GET /api/workspaces 的 `running` 计数,服务端 30s TTL 缓存),零服务端改动,拦截点正是用户动作位置。竞态窗口(查完到切完之间状态变化)可接受,提示型 UI 不需要强一致。
- 哨兵 B(弃): 服务端 open 拦截加 occupied 标志。更准但要双端改,收益不成比例。
- **merge A(选定)**: 预检(顺序: 存在 → wt clean → main clean → 无占用)→ `git merge <branch>` → 遇冲突 `merge --abort` + 409 带冲突文件清单。默认 merge(允许 ff),分支永不删。
- merge B(弃): ff-only——日常必踩「非快进」墙,摩擦大。

## 契约

### 哨兵(纯客户端)

- 触发: `switchWorkspace(cwd)` 且 `persist:true`(用户主动:树点击/选择器;`chat_commands.dart:204` 启动恢复传 persist:false 不查)。
- 检查: GET /api/workspaces → 找 cwd(trim 归一)相等的 `WorkspaceInfo`,`running > 0` 即占用。
- 占位弹层: 「<name> 里已有 N 个会话在干活」 + 动作:
  - **开隔离 worktree 并切过去**(仅 `item.repo != null` 时出现): POST /api/worktrees {repo}(阶段一真实路由,勿写 /create)→ switchWorkspace(wt.path)。新 wt 无会话,不会二次弹。
  - **仍要打开**: 照常切换。
  - **取消**: 中止。
- 实现落点: `chat_commands.dart` 的 ChatCommands(`switchWorkspace` 在 extension;若弹层需要类本体入口,helper 放类本体、extension 调用,参考 pickModel 模式)。

### POST /api/worktrees/merge {repo, name}

- 200: `{merged:true, branch, upToDate?:true, detail}`(detail = git 输出摘要)
- 404: `{error:'not-found'}`(未知 name;含路径穿越防护——复用 remove 的包含性断言 `worktrees.mjs:181-190` 语义)
- 409: `{error:'worktree-dirty'}` | `{error:'main-dirty'}` | `{error:'occupied', cwds:[...]}`(wt 路径或主检出有 live 会话) | `{error:'merge-conflict', files:[...]}`(解析 `CONFLICT (...): Merge conflict in <path>` 行;abort 后返回;abort 前查 MERGE_HEAD,abort 失败则 409 提示终端处理)
- 分支保留;worktree 目录不动(合并 ≠ 清理,清理走已有 remove)。
- 装配: `index.mjs` 给 `createWorktrees` 增传 `occupiedSession(cwd)`(参考 `workspaces.mjs` 派生 running 的 live 查法),闭包晚绑定同现状。

### 客户端 merge 入口

- worktree 行菜单(现有长按/菜单结构内)加「合并回主检出」→ 确认层(显示 branch → repo,提示预检规则)→ POST → 结果文案映射:
  - worktree-dirty → 「worktree 有未提交改动,先提交」
  - main-dirty → 「主检出有未提交改动,先提交」
  - occupied → 「有会话正在该目录干活,稍后再合」
  - merge-conflict → 列冲突文件,「请到终端解决冲突」
  - 成功 → 「已合并(分支 pibuddy/* 保留)」+ 强制刷新 WorktreeCache 与工作区列表。

## 任务与文件边界(三任务零交集,可并行)

| 任务 | 改 | 测试 |
|---|---|---|
| T1 服务端 merge 路由 | `server/worktrees.mjs`、`server/index.mjs`、`server/README.md`、契约快照 | `server/test/worktrees.test.mjs` 追加 |
| T2 客户端 merge UI | `app/lib/widgets/tree_actions.dart`(+必要时 part 文件) | 新 `app/test/workspace_merge_test.dart` |
| T3 客户端哨兵 | `app/lib/chat_commands.dart` | 新 `app/test/workspace_sentinel_test.dart` |

## 开发方式(dogfooding)

三任务并行派 coder,**每个 coder 带 worktree:true**——各在自己的隔离副本(`<pibuddy>-wt/` 下)开发并 commit 到 `pibuddy/*` 分支(coder 不 merge 不 rebase);主 agent 手动 git merge 回主线(T1→T2→T3,文件零交集无冲突预期)后跑全量验证 + reviewer 复审。worktree 里首次跑测试需先 `npm install` / `flutter pub get`。

## 关键现状锚点

- `chat_commands.dart:542` switchWorkspace(唯一切换漏斗);`:204` 启动恢复 persist:false
- `tree_actions.dart:109-144` 菜单码 switch/pin/newwt/hide;`:188-197` _WorktreeNameSheet 样板
- `tree_rows.dart:88` worktree 行点击
- `models_session.dart:140` WorkspaceInfo(running:int, repo:String?);`:174` WorktreeInfo{name,path,branch,dirty}
- `workspace_tree_store.dart` TreeCache.worktrees: Map<repoTop, List<WorktreeInfo>>
- `server/worktrees.mjs:6` remove 语义注释;`:157` create 返回 {name,path,branch,top,rel};`:181-190` 穿越防护
- `server/test/worktrees.test.mjs` 既有 fake repo fixture;`server/test/contract_shapes_test.mjs` 契约快照(CONTRACT_UPDATE=1 重生成)
