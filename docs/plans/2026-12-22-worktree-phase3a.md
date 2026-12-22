# worktree 阶段 3a 实现计划

按 docs/plans/2026-12-22-worktree-phase3a-design.md 执行。契约/规则以设计文档为准,本计划只写任务切分与验收。

## 任务

### W1 · rename 端点 + 自动定名(server;先行)
范围:`server/worktrees.mjs`、`server/subagents.mjs`、`server/test/worktrees.test.mjs`、`server/test/subagents_test.mjs`、`server/test/contract_shapes_test.mjs`(PROBES 加 rename + 快照重生成)。
- worktrees.mjs:新增 `rename({repo,name,newName})`,校验序见设计;实现 = git worktree move + git branch -m;错误带机器码(error 字段,同 merge 风格),handle() 加 `POST /api/worktrees/rename` 路由。
- 新增 `taskSlug(s)`(unicode slug ≤16,规则见设计)与 `maybeAutoRename(wtInfo, hintText)`:wtInfo.name 以 `wt-tmp-` 开头才处理;occupiedSession/liveCwdsUnder 全空才动;返回新名或 null;一切异常吞掉只 console.warn。
- subagents.mjs:runtime 闭包加 `Map<path,{count,hint}>`;runChild(worktree≠null)入口 count++(hint 记首个 task),dispose 后 count--;归零且 run.status==="completed" 时调 `worktrees.maybeAutoRename(wtInfo, hint)`(fire-and-forget)。多子代理共享同树并行跑时归零才触发,不得中途改名。
- create() 空名改 `wt-tmp-<4hex>`;显式名不变。
- 测试:rename 成功/穿越 404/bad-name 400/exists 409/attached 409(造 live 条目)/occupied 409;自动定名:完成触发改名、失败不触发、附着跳过、CJK 任务名、并行共享树归零才触发;契约快照更新。

### W2 · CoW 快路径(server;W1 合并后)
范围:`server/worktrees.mjs`、`server/test/worktrees.test.mjs`。
- createWorktrees 新选项 `reflinkProbe`(默认真实探测:tmp 两文件跑 `cp --reflink=always`);模块内 `ensureTemplate(top)`/`refreshTemplate`/`sweepTemplate`。
- create() 快路径与回退按设计第 4 节;模板构建在建树成功后 fire-and-forget(仅探测通过时);remove() 成功后若无剩余自管 worktree(排除点目录)则清扫模板;list() 过滤点目录。
- 测试:probe=false 走普通路径;probe=true+模板就绪走快路径且 `git status --porcelain` 干净、分支/include 正确、.git 文件未被覆盖;快路径中途失败回退;模板不入 list;清扫触发;HEAD 前进后模板刷新。

### W3 · 客户端(与 W1 并行)
范围:`app/lib/widgets/tree_actions.dart`、`app/lib/widgets/tree_rows.dart`、`app/lib/models_chat.dart`(如需)、`app/test/workspace_tree_worktree_test.dart`(+可加 workspace_tree_sheet_test)。
- 长按 worktree 菜单加「重命名」(码 renamewt,同 mergewt 样板);复用 _WorktreeNameSheet 预填现名,提交调 `POST /api/worktrees/rename`,成功刷新树;错误映射 _mergeErrMsg 风格:exists→同名已存在 / attached→先把会话切走再改名 / occupied→有会话在跑,稍后再试 / bad-name→名字限 16 字内。
- _WorktreeNameSheet 空名 helper 文案改「留空自动建,首次干活后自动定名」。
- tree_rows worktree 行:name 以 `wt-tmp-` 开头时显示 tag「待定名」。
- 测试:菜单流(重命名→请求体/成功刷新)、attached 文案、待定名 tag、空名文案。

## 合并与验证(主 agent)
W1 核对→合并提交 → W2 派发(基于新主线)→核对合并;W3 随时核对合并(与 W1/W2 无文件交集)。全量:cd server && npm test;flutter analyze --fatal-warnings --no-fatal-infos;flutter test;build web+apk。→ reviewer(把验证结果写进 task)→ 必修复 → dart format 提交 → release.sh。

## Review Focus
1. rename 穿越防护与校验顺序(attached 判定必须含子路径与空闲会话)。
2. 快路径 .git 文件还原、update-index 失败不得致命、回退路径清场干净(无残留 worktree 登记)。
3. 自动定名计数器:并行共享树中途不改名;runChild 异常路径也要 count--(finally)。
4. 模板泄漏:建树失败/回退时不得留半建模板;清扫与 prune 成对。
