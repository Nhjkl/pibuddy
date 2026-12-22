# PiBuddy

> [!WARNING]
> **个人项目,一直处于开发中**:接口、数据格式、目录结构随时可能重构,不承诺向后兼容,也不保证及时处理 issue。
> 想使用的话建议 **fork 一份代码改成自己的版本**(按自己的机器环境调整路径、脚本与配置),不要直接依赖上游。

用手机遥控自己电脑上的 AI 编程助手 [pi](https://github.com/earendil-works/pi):在外面派活、看进度、回答 AI 的提问,回家接着用终端继续。

| 对话与流式回复 | 过程时间轴 | 决策卡 |
|----|----|----|
| <img src="docs/screenshots/01-chat.jpg" width="230"/> | <img src="docs/screenshots/06-running.jpg" width="230"/> | <img src="docs/screenshots/07-decision.jpg" width="230"/> |

| 模型 / 思考等级 | 设置 |
|----|----|
| <img src="docs/screenshots/03-model.jpg" width="230"/> | <img src="docs/screenshots/04-settings.jpg" width="230"/> |

## 这是什么

PiBuddy = Flutter App(Android + web)+ 跑在自己电脑上的 Node 服务(HTTP + SSE),底下是 Pi SDK:

```mermaid
flowchart LR
  phone["手机<br/>Android App · web · 桌面小组件"] -- "局域网 / ZeroTier 等组网<br/>HTTP + SSE,单 token" --> srv["自己的电脑<br/>Node 服务(server/)"] --> pi["Pi SDK<br/>@earendil-works/pi-coding-agent"] --> conf["~/.pi/agent<br/>模型凭据 · MCP · 会话文件"]
```

- 与 pi CLI 完全互通:同一份 `~/.pi/agent` 配置、凭据、MCP 与会话文件,手机派的活和终端里干的是一回事
- 服务端是 pi-coding-agent 之上的薄壳(无框架,每域一个 `*.mjs`);客户端不引入状态管理框架(ChangeNotifier + 构造直传)
- 一个 token,仅限局域网 / 自建组网使用;不做公网暴露,不做多人

## 功能一览

- **会话**:工作区切换(最近 + 置顶 + 运行中标记 + 从列表移除;移除只藏不删,会话保留,添加工作区可恢复)、懒创建(首条消息才建)、历史恢复;断线重连,服务重启后按会话文件恢复
- **流式回复**:思考/工具过程折叠成一行状态条,点开是扁平时间轴(条钉在原位不跳);失败工具自动展开;条右端的耗时「39m8s ›」是入口,点开底部抽屉全屏看本轮过程,不影响列表
- **忙时插话**:AI 干活时可以插话(⚡ 注入当前轮)、排队(⏳ 当前轮后接上)、终止(■,排队的继续跑)
- **决策卡**(`ask_user`):AI 需要拍板时手机弹单选卡,推荐项高亮,可撤销类决策带倒计时;后台会话提问 → 标题栏警示点 + 系统通知,点通知直达
- **模型与思考等级**:常驻胶囊随时切换;上下文占用一目了然(顶边细条 + 路径条百分比)
- **附件**:相册/拍照/文件(单文件 ≤15M),图片气泡全屏缩放,PDF 等交给 AI 自己用工具读
- **桌面小组件**:Android 原生 4×1 / 4×2 状态条,不打开 App 也能看到在跑什么、卡在哪个问题上;决策卡与任务完成走系统通知
- **外部派活**:任意 App 分享文字给 PiBuddy 直接变成任务;`pibuddy://run?text=…&cwd=…` 链接一键派活
- **Pi 生态**:MCP 工具(`~/.pi/agent/mcp.json`,与 pi CLI 共用)、Skill 启停/详情/使用统计、Pi 包安装/更新/卸载、插件列表,全部与 pi CLI 同源
- **web 版**:同一套 Flutter 代码 build web;CanvasKit 本地化,不依赖 gstatic

## 使用场景

**在家里 / 同一 WiFi**:手机连电脑 IP 即用,躺沙发上改代码。

**在外面 → 家里(推荐玩法)**:给电脑和手机装 [ZeroTier](https://zerotier.com) 或 [Tailscale](https://tailscale.com)(免费档够用),组成虚拟局域网后,手机在任何网络下都能连到家里那台常开的电脑:

1. 地铁上用桌面小组件瞄一眼昨天派的任务跑完没有,结论直接在通知里
2. 给家里电脑发一条「把 X 模块的重试逻辑改掉,跑完测试」→ AI 开跑,思考与工具过程实时推到手机
3. AI 改到一半拿不准方案,弹决策卡问你,点一下推荐项,它接着干
4. 微信里收到一段需求文字 → 分享给 PiBuddy → 直接变成任务

## 快速开始

前置:一台常开的电脑;Node 22+;Flutter stable(开发时用 3.50.x);先在电脑上把 [pi](https://github.com/earendil-works/pi) CLI 跑通——模型凭据在 `~/.pi/agent`,PiBuddy 直接复用。

**1. 跑服务端**

```bash
git clone https://github.com/Nhjkl/pibuddy.git
cd pibuddy/server && npm install
PIBUDDY_TOKEN=换成一串长随机字符 node index.mjs
# 监听 0.0.0.0:8788;不设 PIBUDDY_TOKEN 会随机生成并打印
```

环境变量:`PIBUDDY_PORT`(默认 8788)、`PIBUDDY_TOKEN`、`PIBUDDY_HOST`(默认 0.0.0.0)、`PIBUDDY_HOME`(新会话默认工作目录)。想常驻就注册成 systemd 用户单元 / launchd / 计划任务,仓库不带,按自己的系统配。

> ⚠️ HTTP 明文 + 单 token = 拿到 token 等于拿到整台电脑的编码 agent。只在内网或自建组网里用,**不要**端口转发到公网。

**2. 编译客户端**

```bash
cd app
flutter pub get
flutter build apk --release --target-platform android-arm64
# 产物:app/build/app/outputs/flutter-apk/app-release.apk
```

web 版(可选):`flutter build web`,把 `app/build/web` 交给任意静态服务器托管。

**3. 连接**

装上 APK → 设置:服务器地址 `http://<电脑IP>:8788`、token → 测试连接 → 保存;工作目录选一个要让 AI 干活的目录即可开聊。

## API

<details>
<summary>展开全部端点</summary>

除 `/api/health` 与 `/dl/*` 外均需 `Authorization: Bearer <token>`。

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/api/health` | 健康检查 |
| GET | `/api/version` | 最新 APK 版本(扫 dl 目录文件名推导) |
| GET | `/api/models` | 可用 chat 模型,返回 `{models:[{id:"provider/id",name,provider,cw(contextWindow)}]}` |
| GET | `/api/events` | 全局 SSE:`hello`(含会话忙闲快照;`asks[]` 每项含未决决策卡 `req` 原样,客户端对账后台卡用)+ `busy`/`task_done`/`session_name`/`skills_changed` 等跨会话事件 |
| GET | `/api/overview?cwd=...` | 设置页总览聚合(单请求替代 4 路并行 GET):`{skills:{total,enabled,diagnostics}\|null,packages:{total,failures}\|null,mcp:{count},extensions:{count,errors}\|null}`,各段失败为 null(取数复用各自列表缓存,不联网查更新) |
| GET | `/api/fs?path=...` | 列目录子文件夹(设置页选 cwd 用),返回 `{path,parent,dirs[],error}` |
| GET | `/api/mcp` | MCP 服务器列表(读 `~/.pi/agent/mcp.json`),返回 `{servers:[{name,type,detail}]}` |
| GET | `/api/skills?cwd=...` | Skill 全量列表(含被禁用项;与真实会话同源:`DefaultPackageManager.resolve` 两次解析——合并视图 + 忽略项目设置的全局视图——再逐个 `loadSkillsFromDir` 校验;失败退回 `~/.pi/agent/skills` + `<cwd>/.pi/skills` 两目录扫描并全部视为启用;60s 缓存,toggle / 修改 / 删除后失效;`&fresh=1` 绕过缓存——AI 刚建好的 skill 用它立刻可见),返回 `{skills:[{name,description,path,dir,source,scope:user\|project,origin:top-level\|package,package,enabled,inheritedEnabled,projectState:inherit\|load\|unload,valid,disableModelInvocation}],diagnostics:[{path,message}],trusted,cwd,fallback?}` |
| GET | `/api/skill?cwd=&path=` | 单个 skill 详情(只接受列表内的路径,否则 404):`{...列表项, body(≤20000 字,已剥 frontmatter), truncated, files:[{rel,size}], mtime}` |
| POST | `/api/skills/toggle?cwd=` | 启停,直写 Pi 原生 settings(改前备份 `settings.json.bak-<时间戳>`,只留 10 份;模式串与 `pi config` 同构)。body `{path, scope:"user"\|"project", enabled?}`(user 视图:`skills` 数组写 `-pat`/`+pat`,包内 skill 写 `packages[i].skills`;项目项在 user 视图切 → 400)或 `{path, scope:"project", state:"inherit"\|"load"\|"unload"}`(项目三态:继承自全局的项写绝对路径 + 裸路径,项目项相对 `.pi`,包内 skill 走项目 packages 的 `autoload:false` 增量)。成功后同 cwd 的空闲活会话 `session.reload()`,全局 SSE 推 `{t:"skills_changed",cwd}`,返回 `{ok:true, skills, diagnostics, trusted, cwd}` |
| GET | `/api/skills/usage?cwd=&fresh=1` | skill 使用统计:增量扫 `~/.pi/agent/sessions/**/*.jsonl`(按文件偏移续读,4MB 分块 + 行缓冲,多字节跨块不坏;60s 缓存,`fresh=1` 强制)。命令触发 = 用户消息里的 `<skill …>` 注入块,模型触发 = assistant `read` 过 `SKILL.md`。返回 `{usage:[{key,name,path,command,model,total,last}],files,ms}`,按 total 降序;`key` = SKILL.md 绝对路径,老路径对不上的退化成 `name:<名>`;扫描异常回 `{usage:[],error}`,不拖垮列表 |
| POST | `/api/skills/trust?cwd=` | 信任本项目:写 `~/.pi/agent/trust.json`(与终端 pi 同一份决定,只加不删),同 cwd 活会话翻成已信任并 reload。返回 `{ok, skills, diagnostics, trusted, cwd}`。信任口径与 Pi 一致:`trust.json` 的显式决定(含拒绝)优先,没记过就看目录里有没有 `.pi/{settings.json,mcp.json,extensions,skills,…}` 或 cwd/祖先的 `.agents/skills` |
| POST | `/api/skill/invocation?cwd=` | 「仅命令触发」开关:原子改自有 skill 的 SKILL.md frontmatter `disable-model-invocation`(只动那一行,正文原样,无 frontmatter 且要关时不写文件;写 `.pibuddy-tmp` 再 rename)。body `{path, disable:boolean}`;包内 skill → 400。成功后同 toggle(缓存失效 + reload + 广播),返回 `{ok:true, ...列表全量}` |
| DELETE | `/api/skill?cwd=&path=` | 删除自有 skill:目录型移整个目录(发现根目录拒绝 → 400),裸 `.md` 只移文件;目的地 `~/.pi/agent/skills-trash/<名字>-<本地时间戳>`(可手动移回);包内 skill → 400。成功后同 toggle,返回 `{ok:true, trash, ...列表全量}` |
| GET | `/api/packages?cwd=&updates=1` | Pi 包列表(`DefaultPackageManager.listConfiguredPackages()`;30s 缓存,更新后失效;30s 内 `fresh=1` 可绕过)。按全局/项目合并去重,包内资源数经 `packages[i].skills/extensions` 过滤后计;`updates=1` 时对远程包联网 `checkForAvailableUpdates(npm:~3s 超时)`,每项带 `update:{displayName,type,scope}\|null`。返回 `{packages:[{source,name,scope,filtered,installed,installedPath,version,skills,extensions,update}],failures:[{source,scope,message}],offline,cwd,updatesError?}`,解析失败 `{packages:[],failures:[],offline,cwd,error:"resolve failed"}` |
| POST | `/api/packages/update?cwd=` | 更新包,直接走 SDK `PackageManager.update(sources)`(改前备份 `settings.json.bak-<本地时间戳>`,只留 10 份;`npm install --legacy-peer-deps`,受 `settings.npmCommand` 与 `PI_OFFLINE` 影响)。body `{source?}`:缺省 = 所有可更新的远程包。运行中全局 SSE 逐条推 `{t:"package_progress",cwd,source,action,type:start\|complete\|error,message}`,结束后再推 `skills_changed`。成功返回 `{ok:true,events:[{type,message}],...列表全量(不联网查更新)}`;离线 400 `{error}`;已有更新在跑 409 `{error,active}`;未知包 404;npm 失败 500 `{error,events,...列表全量}` |
| POST | `/api/packages/install?cwd=` | 安装包,走 SDK `PackageManager.installAndPersist(source,{local})`(npm:`npm install <spec> --legacy-peer-deps --no-audit --no-fund` 到 `~/.pi/agent/npm/`;git:clone 到 git 缓存目录;本地目录:只校验存在,不拷贝)。body `{source, scope:"user"|"project"}`;project 即 `--local`(写 `<cwd>/.pi/settings.json`,来源按 `.pi` 相对路径记)。改前备份 settings(`settings.json.bak-<本地时间戳>`,只留 10 份);`PI_OFFLINE` → 400;来源格式不对 → 400(要 `npm:<包名>[@版本]`、`git:<仓库地址>[@ref]` 或本地目录绝对路径);该范围里已配置 → 409;同一 cwd 有更新/安装/卸载在跑 → 409 `{error, active}`。进度经全局 SSE `package_progress` 逐条推,成功 `{ok:true, events, ...列表全量}`,失败 500 `{error, events}` |
| DELETE | `/api/packages?cwd=&source=&scope=` | 卸载/移除包,走 SDK `PackageManager.removeAndPersist(source,{local})`(npm:`npm uninstall`;git:删 git 缓存目录;本地目录:只从 settings 摘掉、不动目录)。未配置 → 404;离线、并发、备份、SSE 同 install;成功 `{ok:true, removed, events, ...列表全量}` |
| GET | `/api/extensions?cwd=...` | 插件(扩展)列表(与真实会话同源:DefaultResourceLoader 加载后枚举,会执行扩展代码;失败退回 `~/.pi/agent/extensions` + `<cwd>/.pi/extensions` 纯扫描,发现规则对齐 SDK 一层深;60s 缓存),返回 `{extensions:[{name,scope,path,tools[],commands[]}],errors:[{path,error}]}` |
| POST | `/api/upload?name=x.pdf` | 上传图片或任意文件到服务器临时目录 `os.tmpdir()/pibuddy/`(≤15M, 48h 自动清理；文件名去路径/控制字符、保留中文与扩展名，落盘为 `<14位id>-<文件名>`)，返回 `{path, size, name}`；消息里每个附件一行 `[附件] <绝对路径>` 发给 AI，read 工具可直接看图、其它文件由 AI 用 bash/read 处理 |
| GET | `/api/file?path=/tmp/pibuddy/x.jpg` | 下载/回显已上传的图片或文件(仅限上传目录且不得越界,带 token；图片 inline，其它 `attachment` 并带 UTF-8 文件名) |
| GET | `/api/toolimg/:sid/:callId/:idx` | 工具结果里的第 idx 张图(按 toolCallId 从内存消息现抽,`Cache-Control: private, max-age=86400`) |
| GET | `/dl/<文件名>` | 下载 APK 等(`server/dl/` 目录,免 token) |
| GET | `/api/sessions?cwd=...` | 列出工作目录的历史会话 |
| GET | `/api/status` | 桌面小组件用的一次性总览(单请求、零磁盘 IO):`{running, sessions:[{id,name,lastUser,cwd,path,startedAt,tool,toolAt,snippet,queued}], recent:[{id,name,lastUser,cwd,path,updatedAt,settledAt,aborted,answer}], asks:[{id,name,cwd,path,req}], ts}`;`sessions` = 内存中正在跑的会话(含临时会话),`lastUser` = 用户最后一条指令(≤40 字,小组件列表行按它显示,`name` 仅兜底),`startedAt` = 本轮起点 ms(忙时追加的 followUp 不重置),`tool` = 正在执行的工具标题(空 = 模型思考中),`toolAt` = 该工具开始时刻,`snippet` = 模型此刻正在写的回复尾段(Markdown 压成单行,超 96 字取尾部并前置「…」;不在写文字时回退为上一条结论),`queued` = 排队中的后续指令条数;`recent` = 内存里已收尾的会话,`answer` = 本轮结论摘要(最后一条助手消息正文开头,压单行,超 120 字截断);`asks[].req` = 未决决策卡原样 |
| POST | `/api/sessions` `{cwd, path?}` | 新建会话;带 `path` 则恢复历史会话 |
| GET | `/api/sessions/:id/messages` | 消息快照 `{messages,lastSeq,running,queued,steering}`;含 `pendingUi[]`(未决决策卡,断线重连恢复用)。`?lite=1` 简洁模式:只剩 user 与带文本的 assistant(无 toolCalls/thinking),toolResult 与只有工具调用的 assistant 不发。user 消息带 `steer:true` 表示是主聊天里交付的插话(供时间轴插话行展示;普通消息无此字段) |
| GET | `/api/sessions/:id/events` | 会话 SSE:首帧 `hello {id,busy,queued,steering,lastSeq}`;事件 `busy/delta/thinking(思考增量)/think_level{level,levels}(思考等级变化)/tool_begin/toolResult/assistant/user/queue{n=排队数,s=待送达插话数}/done/error/ui_request/ui_hold/ui_resolve/session_name/model`;`user` 事件的 message 在插话真正交付时带可选 `steer:true`;每帧带自增 `seq`(重连按 lastSeq 去重重放)。`?lite=1` 简洁模式订阅:不发思考增量/tool_begin/toolResult,assistant 去掉 toolCalls/thinking(只有工具调用的整条不发),`seq` 与普通订阅一致 |
| POST | `/api/sessions/:id/message` `{text}` | 发消息(幂等入口):会话未加载时按 id 找回会话文件自动加载,客户端无需预先 `POST /api/sessions {path}`;忙时返回 `queued:true` 并排队(当前轮后接着跑);历史里找不到该 id 返 404 |
| POST | `/api/sessions/:id/ui_response` | 应答决策卡:`{id,value}`(选项/自定义,trim 后 1–1000 字符;`auto:true` = 倒计时到期按推荐项自动应答)、`{id,cancelled:true}`、`{id,manual:true}`(撤倒计时改手动);reqId 无未决返 410 |
| POST | `/api/sessions/:id/abort` | 只停当前轮,排队的继续跑;在跑的子代理随轮一起中止 |
| GET | `/api/sessions/:id/children/:runId` | 子代理运行详情 `{runId,agent,task,status,steps,elapsedMs,result,events:[...],notes,pending}`,在跑的另带 `curTool/curTitle`(`notes` = 用户插话原文数组,`pending` = 子会话待交付插话数);轨迹行 `tool{name,title,isError,durMs?,preview?,result?}`(preview=参数、result=文本结果,各截 2000 字)/ `think{text}` / `reply{text}`(截 4000 字)/ `user{text}`(插话,截 2000 字),最多 400 行只追加;在跑的查内存注册表(含增量轨迹),历史查父会话 toolResult 的 details.pibuddy.runs;都不存在返 404 |
| POST | `/api/sessions/:id/children/:runId/abort` | 中止一个在跑的子代理(clearQueue→abort 子会话);不存在或已结束返 404 |
| POST | `/api/sessions/:id/children/:runId/steer` | 给在跑的子代理插话(steer 语义:包进插话框架入子会话队列,在当前工具调用结束、下一次模型调用前交付,不中止不重建;原文立即落一条 `user` 轨迹行并广播 `child_update`,多带 `steers` = 已插话条数)。body `{text}`(trim 后非空,≤2000 字);200 `{ok:true,queued}`(queued = 子会话待交付插话数);400 `text required`/`text too long`/SDK 抛错,404 子代理不存在或已结束,409 子代理已结束。不进 cmdLock(不动父队列);中止子代理会清掉未交付的插话 |
| POST | `/api/sessions/:id/rename` `{name}` | 重命名会话;未加载会话带 `?path=` 也可改(文件仍在时) |
| DELETE | `/api/sessions/:id/queue?index=i` | 撤回第 i 条排队消息;剩余原样重排 |
| DELETE | `/api/sessions/:id` | 从内存卸载(文件保留);`?file=1` 连会话文件一起删 |
| GET/POST | `/api/sessions/:id/model` | 查看/切换模型(GET 返 `{id:"provider/id"}`,未加载返 null;POST `{id}` 未知返 400) |
| GET/POST | `/api/sessions/:id/thinking` | 查看/设置思考等级(POST `{level}`,自动钳制到模型支持范围) |
| GET | `/api/workspaces` | 工作区列表(置顶 + 扫 `~/.pi/agent/sessions` 按 cwd 聚合 + 最近;临时目录与 `/tmp` 不算工作区,派生与 `recent` 兜底都排除),返回 `{home,pins,hidden,workspaces:[{cwd,name,parent,sessionCount,running,modified,pinned,fromRecent}]}` |
| POST | `/api/workspaces/pin` `{cwd,pinned}` | 置顶/取消置顶(存 `~/.pi/agent/pibuddy-workspaces.json`) |
| POST | `/api/workspaces/hide` `{cwd,hidden}` | 从列表移除/恢复(hidden:false),只记偏好不删文件;存同一偏好文件 |
| GET | `/api/worktrees?repo=<abs>` | 列出 pibuddy 自管 git worktree(repo 入参归一到 toplevel,只列 `<top>-wt/` 目录下条目,外部手工 worktree 不列出),返回 `{worktrees:[{name,path,branch,dirty,sessionCount,running}]}`(sessionCount/running=该树名下会话数/在跑数,与工作区派生同源共享 30s TTL 缓存,查不到 0);非 git repo 400 |
| POST | `/api/worktrees` `{repo,name?}` | 新建独立 git worktree:目录 `<top>-wt/<name>/`,分支 `pibuddy/<name>`(name 缺省自动 `wt-tmp-<随机>` 待定名,CJK/符号 slug 成 `[a-z0-9-_]`);`.env*` 五件套存在才复制,信任只继承不放大;非 git 400、重名 409。返回 `{name,path,branch,top,rel}`(rel=入参相对 toplevel 路径,子目录镜像用) |
| POST | `/api/worktrees/rename` `{repo,name,newName}` | 重命名 worktree(newName 同 taskSlug 规则:空白折叠为 `-`,CJK 可,≤16):目录 `<top>-wt/<name>` 与分支 `pibuddy/<name>` 一起改(`git worktree move` + `git branch -m`)。200 `{renamed:true,name,branch}`;400 `name-required`/`bad-name`;404 `not-found`(未知/`../` 穿越,先于占用检查);409 `exists`(目标已存在含遗留同名分支)/`occupied`(带 `cwds`)/`attached`(带 `cwds`,附着会话先切走) |
| POST | `/api/worktrees/remove` `{repo,name,force?}` | 移除 worktree:占用检查优先于一切(worktree 内有活会话/进行中 worker 一律 409,`force:true` 不豁免),dirty 需 `force:true`;分支一律保留(成果由用户自行删)。返回 `{ok:true}` |
| POST | `/api/worktrees/merge` `{repo,name}` | 把 worktree 分支 `pibuddy/<name>` 合回主检出:预检(存在→wt/主检出 clean→占用)→ `git merge`;冲突先 `merge --abort` 回滚再报清单。200 `{merged:true,branch,upToDate?,detail}`;404 `not-found`(未知/`../` 穿越 name,先于占用检查);409 `worktree-dirty`/`main-dirty`/`occupied`(带 `cwds`)/`merge-conflict`(带 `files`)/`abort-failed`(交终端处理)。分支与 worktree 目录一律保留 |

</details>

## 开发

```bash
cd app
flutter analyze --no-fatal-warnings --no-fatal-infos   # 0 error
flutter test                                           # 全绿
cd ../server && npm test
```

代码约定:服务端每域一个 `*.mjs`,`index.mjs` 只做组装;客户端颜色/圆角/间距只改 `app/lib/tokens.dart`;无状态管理框架,ChangeNotifier + 构造直传。机制细节与变更史见 `PROJECT_MEMORY.md`;`CLAUDE.md` 是作者给 AI 协作的工作约定(内容偏作者本机环境,仅供参考)。

> 仓库里的 `server/start.sh`、`release.sh`、`device-check.sh` 绑定了作者本机环境(systemd 单元、本机路径),fork 后请按自己的环境改写或重写。

## License

[MIT](LICENSE)。可以自由 fork、修改、自用;不提供任何担保,也不承诺对上游 issue 的响应。

## 设计取舍

- HTTP 明文 + 单 token:token 等于整台电脑的编码 agent,不暴露公网
- 工具调用只显示标题状态行,点开看结果文本;不做参数结构化视图(结果里的图片经 `/api/toolimg` 回显)
- 附件只落服务器临时目录,48h 清理,不进工作区;PDF/Office 等由 AI 用 bash(如 pdftotext)处理
- 大文件单请求整体上传,弱网断开需重传,无断点续传
