# Worktree 工作区 + 子代理隔离派工 — 集成设计（两阶段方案）

> 来源：Orca（stablyai/orca）源码分析后的借鉴清单第 8、9 项。本文只定阶段 1 的实现，
> 阶段 2 只给方向草图。设计经用户批准前不动任何产品代码。

## 一、背景与动机

PiBuddy 现状的两个缺口：

1. **工作区不是实体**。`server/workspaces.mjs` 只是把「出现过的会话 cwd」派生成列表
   （pin/hide 偏好存 `~/.pi/agent/pibuddy-workspaces.json`），没有任何「创建一个隔离
   工作区」的概念。想在不动主 checkout 的前提下让 AI 并行改代码，现在做不到。
2. **子代理与父会话同 cwd**。`server/subagents.mjs` 的 worker 是进程内 in-memory
   子会话（`SessionManager.inMemory(cwd)`，subagents.mjs:294），cwd 继承父会话——
   并行派两个 worker 改同一个 repo 会互相踩工作区。

Orca 的答案：每个任务一个 git worktree（`git worktree add --no-track -b <branch>
<path> <startPoint>`，startPoint 钉 `^{commit}`），worker 强制落进自己的 worktree。
我们借鉴其思路，但不抄它的 CoW C 模块 / orca.yaml hooks / 独立任务实体（那些是
阶段 2+ 的事，且部分明确不抄）。

**选择的两阶段路线（用户已拍板 C）**：

- **阶段 1（本文主体）**：worktree 基建（服务端域 + 客户端工作区树入口）+
  subagent 工具支持「在新建 worktree 里跑 worker」。worker 仍是现有 in-memory
  子会话形态，手机端复用全部现有 UI（子代理行 / 👥 chip / 详情页插话），验证
  「并行 worker 各自 worktree」是否真有用。
- **阶段 2（草图，见 §六）**：用得多了再升级为 Orca 形态——落盘 worker 会话、
  任务组视图、pibuddy.yaml 配置化。基建完全复用。

## 二、Goals（阶段 1）

1. 新服务端域 `server/worktrees.mjs`：对指定 git repo 创建 / 列表 / 移除 worktree。
2. worktree 出现在客户端工作区树弹层，可新建、可在其中开新会话。
3. `subagent` 工具新增 `worktree` 参数：派 worker 前自动建 worktree，子会话
   cwd 指向它；worktree 路径/分支记入轨迹，客户端详情页可见。
4. 会话绑定 worktree cwd「免费获得」——`openSession({cwd})` 本就接受任意目录，
   派生工作区列表会自然收录 worktree 里的会话。
5. 服务端与客户端测试覆盖新逻辑，存量测试全绿。

## 三、Non-goals（阶段 1 明确不做）

- `pibuddy.yaml`（setup hooks / sharedDirectories / include 配置化）→ 阶段 2。
- node_modules 共享（硬链有 npm 原地截断共享 inode 的风险，symlink 会让并行
  worker 互相污染安装）→ 阶段 2 再定方案；阶段 1 worker 需要依赖就自己在
  worktree 里装。
- CoW 克隆（clonefile/FICLONE）→ 阶段 2 观望，先用普通 `git worktree add`。
- 自动 merge / PR / 分支清理流程。worktree 与分支都留给用户处置。
- 落盘 worker 会话、任务组 UI、跨会话 needs_you 账本 → 阶段 2。
- worktree 自动回收/过期清理。**绝不自动删用户工作区**（anti-goal）。
- 非 git 目录的任何「伪工作区」抽象。

## 四、约束

- 服务端零 npm 依赖新增；git 经 `child_process.execFile` 调用（服务器需装 git）。
- 服务端无框架：新域照 `workspaces.mjs` 的模式——`createXxx({ live, hooks })`
  装配函数 + 路由表，在 `index.mjs` 挂载。
- **不重启 pibuddy 服务**（8788 跑着当前 AI 会话）：验证用
  `PIBUDDY_PORT=8799 PIBUDDY_TOKEN=x node index.mjs` 另起实例，用完按 PID kill。
- 客户端：颜色只走 `app/lib/tokens.dart` 的 `T.*`/`Palette`，不出现 `Color(0x…)`；
  无状态管理框架，保持 ChangeNotifier + 构造直传 + ListenableBuilder；
  单文件 ≤1000 行。
- 目标平台：Linux（PC systemd + 手机 Termux proot）。不承诺 Windows/macOS
  （路径处理用 node path，不主动破坏，但不测）。
- 敏感值不入库；注释只写当前约束，不写变更史。

## 五、阶段 1 设计（已定部分）

### S1 服务端 `server/worktrees.mjs`（新文件）

装配：`createWorktrees({ live, hooks, occupied? })`，路由挂进 `index.mjs` 现有路由表；
`occupied(p)` 由 index.mjs 组合 live 表与 subagent 运行注册表实现，供 remove 的占用检查。

**repo 归一**：入参 `repo` 一律先 `git rev-parse --show-toplevel` 归一成 toplevel
再使用——会话 cwd 可能是 repo 的任意子目录，存放位置、列表过滤、include 复制、
子代理 child cwd 全部锚定 toplevel，保证从任何子目录问同一个 repo 得到同一份
worktree 集合。`GET /api/worktrees` 对非 repo 目录返回 400（与 create 一致）。

**存放位置**：`<toplevel父目录>/<repo名>-wt/<name>/`。放 repo 外同级，主 checkout
的 `git status` 永远看不到它（不放 repo 内 `.worktrees/`，那会污染 status）。

**路由**：

| 方法/路径 | 入参 | 行为 |
|---|---|---|
| `GET /api/worktrees?repo=<abs>` | repo 绝对路径 | 列出该 repo 的 pibuddy worktree |
| `POST /api/worktrees` | `{ repo, name? }` | 创建；name 缺省则自动生成；返回 `{name, path, branch}` |
| `POST /api/worktrees/remove` | `{ repo, name, force? }` | 移除；clean 才允许，dirty 需 `force:true` |

**创建语义**：

- 前置校验：repo 是 git 工作树（`git rev-parse --is-inside-work-tree`），否则 400。
- 命令：`git worktree add --no-track -b pibuddy/<name> <path>`（基于 HEAD）。
  借鉴 Orca 的教训：用 `--no-track`；分支名 `pibuddy/` 前缀划出自有命名空间。
- 命名：`slugify(用户提供名或 "wt")` + 4 位随机后缀（如 `fix-login-3f2a`），
  规则 `[a-z0-9-_]`、≤40 字符；slug 函数在 worktrees.mjs 内自带（`naming.mjs`
  是会话标题命名，别复用）。同名 worktree 已存在 → 409 报错，不静默改名。
- include 复制：固定默认表 `[".env", ".env.local", ".env.development",
  ".env.production", ".env.test"]`，存在即复制进新 worktree（阶段 2 才配置化）。
  只复制普通文件，跳过符号链接。
- 失败回滚：`git worktree add` 失败时清理半建目录（`git worktree prune` + rmdir）。

**列表语义**：

- 权威来源 `git worktree list --porcelain`（解析出 path/branch），过滤只留
  `<repo>-wt/` 目录下的条目（即 pibuddy 自管的），另加每项
  `dirty`（`git -C <path> status --porcelain` 非空）与 `branch`。
- 不做 TTL 缓存（阶段 1 列表调用低频；阶段 2 有任务组再看）。
- 外部手工建的 worktree（不在 `<repo>-wt/` 下）不列出、不管理——阶段 1 只管
  自己创建的，避免误删用户手工资产。

**信任继承**：worktree 是全新路径，Pi 的项目级资源（`.pi/` 下的 settings/mcp/
agents）按 cwd 路径判定信任（`server/trust.mjs`）。规则：创建成功后，**仅当**
源 repo toplevel 已受信（或该 repo 无需 trust 的项目资源）时，对新 worktree 调
`trustProject`——信任只继承、绝不放大；源 repo 本身未受信则 worktree 保持未信
状态（此时用户本就没信任过这个 repo，行为与现有 TUI 一致）。子代理 worker
不受影响（子会话 noExtensions、roster 按父 cwd 解析）。

**移除语义**：

- **占用检查优先于一切**：worktree 内存在活会话（装配注入的 live 表命中，或
  subagent 运行注册表中该路径上有进行中的 worker）时，`remove` 一律 409 拒绝，
  **`force:true` 也不豁免**——force 只放宽 dirty 检查，绝不把目录从运行中的
  AI 会话脚下抽掉。

- `git worktree remove <path>`（clean）；porcelain 非空时拒绝并返回 dirty 文件
  数，除非 `force:true`（`--force`）。
- **分支一律保留**（`pibuddy/<name>` 里的提交是劳动成果），提示用户自行
  `git branch -d`。
- 移除后该 cwd 的历史会话仍留在派生工作区列表里（cwd 目录没了但会话头还在）——
  可接受，不在阶段 1 处理「重名复用串历史」问题（Orca 用 RetiredNameRegistry，
  我们的自动名带随机后缀，碰撞概率已经很低）。

### S2 subagent 工具 worktree 派工（改 `server/subagents.mjs`）

- 工具 schema（registerTool，subagents.mjs:380 起）加可选布尔参数
  `worktree`（默认 false）。
- execute 路径：`worktree === true` 时——
  1. repo = 父会话 cwd（必须是 git 工作树，否则工具返回错误文本让父 agent 知道，
     不抛异常炸流程）；
  2. 调 S1 创建 worktree，name 取 `slugify(task 前 24 字符)`；
  3. `runChild({ ..., cwd: childCwd })`（runChild 签名已收 cwd，subagents.mjs:266）。
     若父会话 cwd 是 repo 子目录，childCwd 镜像到 worktree 内同相对路径
     （`join(wtPath, relative(top, parentCwd))`，tracked 目录必被 checkout，
     路径必存在），避免子代理读写起点静默漂移到 repo 根。
- worktree 创建失败：worker 不启动，工具结果返回带原因的错误文本（父 agent 可
  降级为不带 worktree 重试）。子代理已启动后的失败不属于此路径。
- 轨迹：toolResult `details.pibuddy` 增加 `worktree: { name, path, branch }`；
  child_begin 事件同样带 worktree 字段（客户端据此显示）。
- 并行 workers：每次派工独立建 worktree，互不共享（独立分支独立目录）。
- 生命周期不变：worker 仍是 in-memory 子会话、与父同生共死、可插话；
  worktree 目录与分支在 worker 结束后**保留**（隔离产出要留给用户合并）。

### S3 客户端

- `app/lib/api.dart`：`listWorktrees(repo)` / `createWorktree(repo, name?)` /
  `removeWorktree(repo, name, {force})` 三个方法，照现有 api 方法风格。
- 工作区树弹层（`workspace_tree_sheet.dart` + `tree_rows.dart` / `tree_actions.dart`）：
  - repo 节点的行菜单（tree_actions 现有菜单机制）加「新建 worktree」：弹小
    输入框（名字可空=自动），调 createWorktree 后刷新树。**仅在节点 `repo`
    字段非空时显示**——工作区派生列表每项新增可空字段 `repo`（toplevel 绝对路径
    或 null，在既有 TTL 缓存内随派生顺带计算，git 不可用/非 repo → null），
    客户端 models 对应加可空字段。这是对「工作区列表零改动」的唯一例外。
  - repo 子节点列表追加「worktree」分组：每项显示 worktree 名 + dirty 标记，
    行为=以该路径开新会话（走现有 openSession 流）；行菜单加「移除」
    （dirty 时二次确认）。
  - WorktreeStore 不新建：数据随树刷新拉取（树 store 已有按 apiIdent 的缓存
    机制），避免多一份静态缓存。
- 子代理详情页（`child_detail.dart`）：header 加一行 worktree 标识
  （分支名 + 目录名，来自 child_begin/details.pibuddy），纯展示。
- 会话列表零改动：worktree cwd 的会话经派生逻辑自然出现（工作区列表的
    `repo` 字段新增见上，其余不动）。

### S4 测试

- `server/test/worktrees.test.mjs`：创建（含 include 复制、随机名格式、分支名、
  子目录路径归一到 toplevel）、重名 409、非 git repo 400、列表过滤（只列
  `<repo>-wt/` 下）、remove clean / dirty 拒绝 / force / 占用（live 命中）409、
  信任继承（源已信→worktree 信，源未信→worktree 未信）。用临时目录建真
  git repo（`git init` + 一次 commit）。
- subagents 测试扩展：`worktree:true` 时建了 worktree 且 child cwd 指向它；
  非 git cwd 时返回错误文本且不启动子会话。
- 客户端：workspace_tree_sheet 渲染 worktree 分组 + 新建入口触发 api 调用
  （widget test，沿用 fake api 模式）。
- 全链验证：`flutter analyze --fatal-warnings --no-fatal-infos` → `flutter test`；
  服务端 `node --test`；冒烟用 8799 实例 curl 建/列/删。

## 六、阶段 2 草图（本次不实现，仅为方向）

按使用情况决定是否启动；触发信号=阶段 1 的 worktree 派工被真实使用。

1. `pibuddy.yaml`（repo 级）：`hooks.setup`（创建后跑初始化命令）、
   `include`（复制清单配置化）、`sharedDirectories`（方案待定：硬链 vs
   symlink vs 克隆时排除）。
2. 落盘 worker：runChild 支持可选 on-disk `SessionManager`（真会话、重启不丢、
   可独立插话），配合「任务组」实体与会话列表分组视图。
3. needs_you 跨 worker 账本：复用 NoticeLedger 的 seen/未读思路做跨会话聚合。
4. CoW 机会主义优化：`cp --reflink=auto` 探测（btrfs/xfs 才生效，ext4 自动回
   退普通复制），不做 native 模块。
5. 首条消息延迟命名 worktree（借鉴 Orca pendingFirstAgentMessageRename）。

## 七、留给 builder 的开放点（按重要度排序）

1. worktree 创建在「父 cwd 非 git repo」时的错误文案措辞（要能引导父 agent
   自行降级重试）——builder 定，原则：错误文本是给模型读的。
2. 「新建 worktree」输入框的交互细节（复用哪个现有 sheet 模式）——builder 定。
3. `git worktree list --porcelain` 解析器的健壮性边界（只保证 git ≥2.20 行为）。
4. include 复制遇到同名目录（.env 是目录的病态情况）——跳过并记日志即可。

## 八、验收标准（阶段 1 整体）

- 真实 repo 上：手机新建 worktree → 在其中开会对项目做修改 → 主 checkout
  `git status` 干净 → worktree 列表显示 dirty → 移除 clean worktree 成功、
  dirty 被拒。
- 主聊天说「用独立 worktree 并行修 X 和 Y」→ 两个 worker 各在各自 worktree，
  详情页可见各自分支/目录，互不冲突，结束后 worktree 与分支保留。
- 存量功能零回归：现有 server 测试与 flutter test 全绿。
