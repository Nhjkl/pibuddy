# PiBuddy

Pi 编码助手(pi-coding-agent)的手机客户端:Flutter App ↔ 本机 Node 服务(HTTP + SSE)↔ Pi SDK。
复用 `~/.pi/agent` 的模型配置、凭据、MCP、会话文件,与 pi CLI 完全互通;一个 token,仅限局域网/ZeroTier。

```
pibuddy/
├── server/   Node 服务端(@earendil-works/pi-coding-agent 之上的最小后端,无框架)
├── app/      Flutter 客户端(Android + web)
├── release.sh  发版:版本校验 → analyze/test/build → 提交 → APK 到 server/dl → 验证
├── README.md           本文:定位、运行、API 表
├── PROJECT_MEMORY.md   机制索引 + 变更日志
└── CLAUDE.md           给 AI 的工作约定
```

## 服务端

```bash
cd server && npm install
./start.sh                                   # 手动起;监听 0.0.0.0:8788
systemctl --user status pibuddy              # 本机常驻方式:systemd 用户单元(token 在单元环境里)
```

环境变量:`PIBUDDY_PORT`(8788)、`PIBUDDY_TOKEN`(空则随机生成并打印)、`PIBUDDY_HOST`、`PIBUDDY_HOME`(新会话默认工作目录)。
`start.sh` 与 `release.sh` 都从 systemd 单元读 token,仓库里不存副本。会话文件在 `~/.pi/agent/sessions/`。

### API(除 `/api/health` 与 `/dl/*` 外均需 `Authorization: Bearer <token>`)

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/api/health` | 健康检查 |
| GET | `/api/version` | 最新 APK 版本(扫 dl 目录文件名推导) |
| GET | `/api/models` | 可用 chat 模型,返回 `{models:[{id:"provider/id",name,provider,cw(contextWindow)}]}` |
| GET | `/api/events` | 全局 SSE:`hello`(含会话忙闲快照;`asks[]` 每项含未决决策卡 `req` 原样,客户端对账后台卡用)+ `busy`/`task_done`/`session_name`/`scripts_changed` 等跨会话事件 |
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
| GET | `/api/scripts?cwd=...` | 项目快捷按钮:扫 `<cwd>` 向上的 `.agents/scripts/` + 全局 `~/.agents/scripts/`(规范见 `~/.agents/skills/project-scripts/SKILL.md`;文件头 `@title/@desc/@param/@confirm/@long/@port/@output/@then/@open`,`.md` = 提示词按钮),返回 `{root, dir, scripts:[{id,file,root,title,desc,group,type:run/send/open,confirm,then,open,prompt,long,port,outputs,params:[{name,required,desc,default,hasDefault,choices}],running:runId\|null}], generatePrompt, regeneratePrompt}`;目录变化经全局 SSE 推 `{t:"scripts_changed", cwd}` |
| POST | `/api/scripts/run?cwd=&id=` `{params:[], confirm?}` | 执行运行类脚本(登录 shell、独立进程组、`## 名称` 输出行 = 步骤);同一脚本在跑返 409 `{error:"running",runId}`,有 `@confirm` 但未带 `confirm:true` 返 400 `{error:"confirm",message}`,缺必填参数 400;成功返 `{runId}` |
| GET | `/api/scripts/runs/:runId` | 运行 SSE:`hello`(run 快照,含末 300 行)→ `step`/`log` → `done`(state/ms/code/outputs/logFile);结束后流关闭,中途断开可重新附着 |
| POST | `/api/scripts/runs/:runId/abort` | 停止运行(SIGTERM 进程组),返 `{ok:true}` |
| GET | `/api/scripts/file?cwd=&path=` | 下载某脚本 `@output` 白名单内的产物(其它路径 404) |
| GET | `/api/sessions?cwd=...` | 列出工作目录的历史会话 |
| GET | `/api/status` | 桌面小组件用的一次性总览(单请求、零磁盘 IO):`{running, sessions:[{id,name,lastUser,cwd,path,startedAt,tool,toolAt,snippet,queued}], recent:[{id,name,lastUser,cwd,path,updatedAt,settledAt,aborted,answer}], asks:[{id,name,cwd,path,req}], ts}`;`sessions` = 内存中正在跑的会话(含临时会话),`lastUser` = 用户最后一条指令(≤40 字,小组件列表行按它显示,`name` 仅兜底),`startedAt` = 本轮起点 ms(忙时追加的 followUp 不重置),`tool` = 正在执行的工具标题(空 = 模型思考中),`toolAt` = 该工具开始时刻,`snippet` = 模型此刻正在写的回复尾段(Markdown 压成单行,超 96 字取尾部并前置「…」;不在写文字时回退为上一条结论),`queued` = 排队中的后续指令条数;`recent` = 内存里已收尾的会话,`answer` = 本轮结论摘要(最后一条助手消息正文开头,压单行,超 120 字截断);`asks[].req` = 未决决策卡原样 |
| POST | `/api/sessions` `{cwd, path?}` | 新建会话;带 `path` 则恢复历史会话 |
| GET | `/api/sessions/:id/messages` | 消息快照 `{messages,lastSeq,running,queued}`;含 `pendingUi[]`(未决决策卡,断线重连恢复用) |
| GET | `/api/sessions/:id/events` | 会话 SSE:首帧 `hello {id,busy,queued,lastSeq}`;事件 `busy/delta/thinking/tool_begin/toolResult/assistant/user/queue/done/error/ui_request/ui_hold/ui_resolve/session_name/model`;每帧带自增 `seq`(重连按 lastSeq 去重重放) |
| POST | `/api/sessions/:id/message` `{text}` | 发消息(幂等入口):会话未加载时按 id 找回会话文件自动加载,客户端无需预先 `POST /api/sessions {path}`;忙时返回 `queued:true` 并排队(当前轮后接着跑);历史里找不到该 id 返 404 |
| POST | `/api/sessions/:id/ui_response` | 应答决策卡:`{id,value}`(选项/自定义,trim 后 1–1000 字符;`auto:true` = 倒计时到期按推荐项自动应答)、`{id,cancelled:true}`、`{id,manual:true}`(撤倒计时改手动);reqId 无未决返 410 |
| POST | `/api/sessions/:id/abort` | 只停当前轮,排队的继续跑 |
| POST | `/api/sessions/:id/rename` `{name}` | 重命名会话;未加载会话带 `?path=` 也可改(文件仍在时) |
| DELETE | `/api/sessions/:id/queue?index=i` | 撤回第 i 条排队消息;剩余原样重排 |
| DELETE | `/api/sessions/:id` | 从内存卸载(文件保留);`?file=1` 连会话文件一起删 |
| GET/POST | `/api/sessions/:id/model` | 查看/切换模型(GET 返 `{id:"provider/id"}`,未加载返 null;POST `{id}` 未知返 400) |
| GET/POST | `/api/sessions/:id/thinking` | 查看/设置思考等级(POST `{level}`,自动钳制到模型支持范围) |
| GET | `/api/workspaces` | 工作区列表(置顶 + 扫 `~/.pi/agent/sessions` 按 cwd 聚合 + 最近),返回 `{home,pins,hidden,workspaces:[{cwd,name,parent,sessionCount,running,modified,pinned,fromRecent}]}` |
| POST | `/api/workspaces/pin` `{cwd,pinned}` | 置顶/取消置顶(存 `~/.pi/agent/pibuddy-workspaces.json`) |
| POST | `/api/workspaces/hide` `{cwd或cwds,hidden}` | 隐藏/恢复条目(不动会话文件,隐藏顺带取消置顶) |
| POST | `/api/workspaces/clear-sessions` `{cwd或cwds}` | 删除工作区全部本地会话文件;在跑的跳过,内存中空闲的先逐出再删;返 `{ok,deleted,skipped}` |

## 客户端

APK:`app/build/app/outputs/flutter-apk/app-release.apk`,或服务端 `/dl/` 里的 `PiBuddy-vX.Y.Z.apk`(App 内「检查更新」也读这里)。
首次打开 → 设置:服务器地址 `http://<电脑IP>:8788`、令牌、工作目录 → 测试连接 → 保存。

功能:

- 工作区:输入栏弹层切换(最近 + 置顶 + 运行中标记),进工作区默认恢复其最近活跃会话;侧滑隐藏,管理态批量操作
- 会话懒创建(首条消息才建),历史恢复/删除,草稿按会话持久化
- 流式回复带思考/工具状态;过程折叠条(生命周期 chips,展开为扁平时间轴),失败工具自动展开
- 忙时发送键变菜单键:⚡ 插话(注入当前轮,不打断)/ ⏳ 排队(当前轮后接上,输入栏上方挂「排队 N」)/ ■ 终止(排队的继续跑)
- 模型与思考等级常驻胶囊;上下文占用指示,点开 Token 用量面板
- 决策卡(`ask_user`):单选卡,推荐项高亮;可撤销类决策默认带倒计时(模型经 `autoDelaySec` 开启,默认 3 秒,服务端计时、按字数自动加长;不可逆/澄清类不带),碰卡即转手动;后台会话提问时标题栏警示点 + Android 系统通知,点通知回跳
- 附件:相册/拍照/文件(单文件 ≤15M);气泡内图片全屏缩放,文件卡片可下载/打开
- 断线重连(指数退避,服务重启后按会话文件恢复);标题栏状态灯(灰无会话/绿在线/青生成中/红断线)
- 设置页:目录浏览器选 cwd、多服务器、错误日志、检查更新
- MCP 工具自动可用(`~/.pi/agent/mcp.json`,与 pi CLI 共用)
- web:canvaskit 本地化,不依赖 gstatic;视觉规范集中在 `app/lib/tokens.dart`

### 桌面小组件(原子组件)

- 原生 Kotlin(`app/android/app/src/main/kotlin/dev/sean/pibuddy_app/`),最小 250×110dp、可横向纵向拉伸到 4×3 / 4×4;高卡 = 焦点卡 + 下方会话列表,矮卡 = 紧凑单卡
- 四种状态:空闲(点「＋」派活)、运行中(任务标题 + `⚡ 工具` 胶囊 + 跳秒计时,无工具时直接显示模型正在写的片段)、待决策(选项纵向排,长选项不截断,倒计时跳秒)、离线(区分未配置 / 鉴权失败 / 服务不可达,附重试)
- 数据源:`GET /api/status`,亮屏 30 秒、灭屏 150 秒轮询,全空闲时降到 15 分钟;App 在前台时经 `pibuddy/widget` 通道即时同步,不必等轮询
- 「＋」派活浮层:内联切工作区、选目标会话或新建、历史指令芯片,发送后卡片立刻进运行态
- 系统通知:决策卡可就地选选项或文字回复;任务完成通知可直接「追问」续聊(上一轮没跑完则排队),都不用进 App
- 调试预览:debug 包的 `WidgetPreviewActivity` 内置 17 组预设,`adb shell am start -n dev.sean.pibuddy_app/.WidgetPreviewActivity --es shoot all` 批量导出各尺寸 PNG

### 外部派活(pibuddy:// 链接 / 分享面板 / 选中文字)

- `pibuddy://run?text=<prompt>&cwd=<工作目录>`(URL 编码):打开 app 即填入并发送(忙时自动排队),带 `cwd` 先切工作区;服务器未配置时文字留在输入框
- 任意 App 分享纯文本 → PiBuddy → 直接发送;选中文字 →「PiBuddy 发送」同效
- 实现:`app/lib/deeplink.dart` + `MainActivity.kt`(`pibuddy/links` 通道)+ AndroidManifest 三个 intent-filter
- 验证:`adb shell am start -a android.intent.action.VIEW -d "pibuddy://run?text=hi"`

## 开发

```bash
cd app
flutter analyze --no-fatal-warnings --no-fatal-infos   # 0 error
flutter test                                           # 全绿
cd ../server && npm test                               # 含源码守卫 + 对运行中服务的契约快照
./release.sh              # 自动 patch +1;./release.sh 1.1.0 "说明" 指定版本
```

代码约定:服务端每域一个 `*.mjs`,`index.mjs` 只是组装根;客户端颜色/圆角/间距只改 `tokens.dart`;注释只写当前约束,不写变更史(变更史在 PROJECT_MEMORY.md)。

## WSL2 局域网暴露(本机已配置)

WSL2 mirrored 模式,服务监听 `0.0.0.0` 后还需**双层防火墙**(管理员 PowerShell,已有规则 `WSL-PiBuddy-8788` + `PiBuddy-8788`):

```powershell
New-NetFirewallHyperVRule -Name 'WSL-PiBuddy-8788' -Direction Inbound `
  -VMCreatorId '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}' -Protocol TCP -LocalPorts 8788 -Action Allow
New-NetFirewallRule -Name 'PiBuddy-8788' -Direction Inbound -Action Allow -Protocol TCP -LocalPort 8788 -Profile Any
```

⚠️ mirrored 模式**不要**用 `netsh portproxy`。手机同一 WiFi 用 `http://192.168.1.100:8788`,ZeroTier 用 `http://192.168.193.99:8788`;Windows 宿主机自测只能用 `http://127.0.0.1:8788`。

## 已知取舍

- HTTP 明文 + 单 token:token 等于整台电脑的编码 agent,不暴露公网
- 工具调用只显示标题状态行,点开看结果文本;不做参数结构化视图(结果里的图片经 `/api/toolimg` 回显)
- 附件只落服务器临时目录,48h 清理,不进工作区;PDF/Office 等由 AI 用 bash(如 pdftotext)处理
- 大文件单请求整体上传,弱网断开需重传,无断点续传
