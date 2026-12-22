# worktree 阶段 3a 设计:延迟命名 + CoW 秒开

状态:已批准方向(用户投票三项全选,本设计覆盖前两项;落盘任务组为 3b,另行设计)。
前置:阶段一(建/列/删/派工)+ 阶段二(哨兵/合并)已上线 v1.2.178。

## 一、延迟命名

### 现状与硬约束
- `create({repo,name})` 空名时自动起 `wt-<4hex>`(server/worktrees.mjs:130-133)。
- **Pi SDK 约束**:AgentSession 的 `_cwd` 私有,工具定义在会话构造时绑定 cwd(`createAllToolDefinitions(this._cwd)`),无公开改 cwd API → **附着了会话的 worktree 不能移动目录**,否则该会话所有工具失效。
- 因此:rename 仅允许「无任何活会话附着、无在跑占用」的树;409 attached 语义 = 先把会话切走。

### 决策
1. 空名建树改为 `wt-tmp-<4hex>` 前缀,即「待定名」标记;显式名行为不变。
2. **自动定名**:子代理 worktree 派工(共享/独立树均计)全部跑完(计数器归零)且该路径无活会话附着时,按本组首个任务文本生成名字自动 rename;名字生成失败/重名/附着 → 静默保留 tmp 名(不阻塞、不通知)。
3. **手动重命名**:树内长按 worktree → 「重命名」(同一 rename 端点);附着时报人话文案引导先切走。
4. rename 实现:`git worktree move <old> <new>` + `git branch -m pibuddy/<old> pibuddy/<new>`(同目录树下移动,无跨 FS;分支重命名后 worktree HEAD 自动跟随)。
5. 名字规则 `taskSlug`:`/[\p{L}\p{N}][\p{L}\p{N}_-]{0,15}/u`(允许 CJK,≤16,空白折叠为 `-`,空 → 不定名)。显式名 slugify(≤24)不动。

### 契约
`POST /api/worktrees/rename {repo,name,newName}` →
- 200 `{renamed:true,name,branch}`
- 400 `name-required|bad-name`;404 `not-found`;409 `exists|attached|occupied`
- 校验序:包含性断言(同 remove,防穿越)→ 存在 → newName 合法 → 同名不存在 → 无在跑占用(occupied,force 不豁免)→ 无活会话附着(attached = live 会话 cwd 落在该树含子路径,含空闲;复用 liveCwdsUnder)。

## 二、CoW 秒开

### 决策
1. **探测**:建树时对 `<repo>-wt/` 写一对临时文件跑 `cp --reflink=always` 判定内核/FS 是否支持 reflink(ext4/btrfs/xfs 行为差异全部由探测吸收;不依赖 FS 类型判断)。可注入 `reflinkProbe` 选项供测试。
2. **模板**:`<repo>-wt/.template` = 仓库的 detached HEAD 检出(git worktree 登记)。首次建树成功后后台构建(失败静默);HEAD 前进后下次建树前刷新(`checkout --force`)。list() 排除点目录;最后一个自管 worktree 被移除时清扫模板(省手机空间)。
3. **快路径**:探测通过且模板新鲜 → `worktree add --no-checkout` → `cp -a --reflink=auto template/. wt/` → 还原 wt/.git 文件(cp 会覆盖,内容建树前已存)→ copyIncludes(以主检出为准,防模板 env 陈旧)→ `git update-index --refresh`(内容比对后回填 stat,不动文件)。任一步失败 → 清场回退普通路径。普通路径恒可用。
4. ext4(无 reflink)时快路径自然不启用;模板也不建(reflink 不支持则无意义)。

## 三、非目标(3b 及以外)
落盘任务组/worker 跨会话存活;模板跨仓库共享;pibuddy.yaml hooks;冲突解决 UI;客户端 first-send 触发重命名(server 自动定名已覆盖)。

## 四、交付与流程
- W1(rename+自动定名 server)先行合并 → W2(CoW server)基于其上 → W3(客户端)与 W1 并行(纯客户端文件)。全程 coder 跑在 worktree:true 隔离树里(吃狗粮),coder 不 commit,主 agent 核对后逐个合并提交。
- 全量验证:server npm test 全绿 → analyze 0 err/warn → flutter test 全绿 → build web+apk → reviewer 复审 → 收尾修复 → release.sh(先 dart format)。
