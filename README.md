# PiBuddy

极简版 "OhMyBuddy":Pi 编码助手的安卓客户端。

```
pibuddy/
├── server/   Node 服务端(基于 Pi SDK @earendil-works/pi-coding-agent)
└── app/      Flutter 安卓客户端
```

手机装 APK ↔ (局域网 HTTP/SSE) ↔ PiBuddy 服务端 ↔ Pi SDK(复用 `~/.pi/agent` 的模型配置、凭据、会话文件)

## 服务端

```bash
cd server
npm install        # 首次
./start.sh         # 监听 0.0.0.0:8788,token 固定在 start.sh 里
```

环境变量:`PIBUDDY_PORT`(默认 8788)、`PIBUDDY_TOKEN`、`PIBUDDY_HOME`(新会话默认工作目录)。
会话持久化在 `~/.pi/agent/sessions/`,与 pi CLI 完全互通。

### API(均需 `Authorization: Bearer <token>`)

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/api/health` | 健康检查 |
| GET | `/api/version` | 最新 APK 版本(扫 dl 目录文件名推导) |
| GET | `/api/models` | 可用 chat 模型,返回 `{models:[{id:"provider/id",name,provider,cw(contextWindow)}]}` |
| GET | `/api/events` | 全局 SSE:`hello`(含会话忙闲快照)+ `busy`/`task_done`/`session_name`/`scripts_changed` 等跨会话事件 |
| GET | `/api/fs?path=...` | 列目录子文件夹(设置页选 cwd 用),返回 `{path,parent,dirs[],error}` |
| GET | `/api/mcp` | MCP 服务器列表(读 `~/.pi/agent/mcp.json`),返回 `{servers:[{name,type,detail}]}` |
| GET | `/api/skills?cwd=...` | Skill 列表(输入框 / 联想与设置页共用;全局 `~/.pi/agent/skills` + 项目 `<cwd>/.pi/skills`,项目同名覆盖),返回 `{skills:[{name,description,source,path,disableModelInvocation}]}` |
| POST | `/api/upload?name=x.pdf` | 上传图片或任意文件到服务器临时目录 `os.tmpdir()/pibuddy/`(≤15M, 48h 自动清理；文件名去路径/控制字符、保留中文与扩展名，落盘为 `<14位id>-<文件名>`)，返回 `{path, size, name}`；消息里每个附件一行 `[附件] <绝对路径>` 发给 AI，read 工具可直接看图、其它文件由 AI 用 bash/read 处理 |
| GET | `/api/file?path=/tmp/pibuddy/x.jpg` | 下载/回显已上传的图片或文件(仅限上传目录且不得越界,带 token；图片 inline，其它 `attachment` 并带 UTF-8 文件名)，App 聊天气泡用它显示图、文件卡片详情面板用它下载/打开 |
| GET | `/dl/<文件名>` | 下载 APK 等(`server/dl/` 目录,免 token) |
| GET | `/api/scripts?cwd=...` | 项目快捷按钮:扫 `<cwd>` 向上的 `.agents/scripts/` + 全局 `~/.agents/scripts/`(规范见 `~/.agents/skills/project-scripts/SKILL.md`;文件头 `@title/@desc/@param/@confirm/@long/@port/@output/@then/@open`,`.md` = 提示词按钮),返回 `{root, dir, scripts:[{id,file,root,title,desc,group,type:run/send/open,confirm,then,open,prompt,long,port,outputs,params:[{name,required,desc,default,hasDefault,choices}],running:runId\|null}], generatePrompt, regeneratePrompt}`;目录变化经全局 SSE `/api/events` 推 `{t:"scripts_changed", cwd}` |
| POST | `/api/scripts/run?cwd=&id=` `{params:[], confirm?}` | 执行运行类脚本(登录 shell、独立进程组、`## 名称` 输出行 = 步骤);同一脚本在跑返 409 `{error:"running",runId}`,有 `@confirm` 但未带 `confirm:true` 返 400 `{error:"confirm",message}`,缺必填参数 400;成功返 `{runId}` |
| GET | `/api/scripts/runs/:runId` | 运行 SSE:`hello`(run 快照,含末 300 行)→ `step`/`log` → `done`(state/ms/code/outputs/logFile);结束后流关闭,中途断开可重新附着 |
| POST | `/api/scripts/runs/:runId/abort` | 停止运行(SIGTERM 进程组),返 `{ok:true}` |
| GET | `/api/scripts/file?cwd=&path=` | 下载某脚本 `@output` 白名单内的产物(其它路径 404),带 token |
| GET/POST | `/api/sessions/:id/model` | 查看/切换模型(GET 返 `{id:"provider/id"}`,未加载返 null;POST `{id}` 未知返 400,成功广播 `model`) |
| GET/POST | `/api/sessions/:id/thinking` | 查看/设置思考等级（POST `{level}`，会自动钳制到模型支持范围） |
| GET | `/api/sessions?cwd=...` | 列出工作目录的历史会话 |
| POST | `/api/sessions` `{cwd, path?}` | 新建会话;带 `path` 则恢复历史会话 |
| GET | `/api/sessions/:id/messages` | 消息快照 `{messages,lastSeq,running,queued}`;含 `pendingUi[]`(未决决策卡 req,断线重连恢复用) |
| GET | `/api/sessions/:id/events` | 会话 SSE:首帧 `hello {id,busy,queued,lastSeq}`,事件 `busy/delta/thinking/tool_begin/toolResult/assistant/user/queue/done/error/ui_request/ui_hold/ui_resolve/session_name/model`;每帧带自增 `seq`(重连按 lastSeq 去重重放) |
| POST | `/api/sessions/:id/message` `{text}` | 发消息;忙时返回 `queued:true` 并排队(当前轮后接着跑) |
| POST | `/api/sessions/:id/ui_response` | 应答决策卡：`{id,value}`(选项/自定义，value trim 1–1000 字符;可带 `auto:true` 表示倒计时到期按推荐项自动应答)、`{id,cancelled:true}` 或 `{id,manual:true}`(撤掉倒计时改为手动);reqId 无未决返 410 |
| POST | `/api/sessions/:id/abort` | 只停当前轮,排队的继续跑 |
| POST | `/api/sessions/:id/rename` `{name}` | 重命名会话;对未加载会话带 `?path=` 也可改(文件仍在时) |
| GET | `/api/toolimg/:sid/:callId/:idx` | 工具结果里的第 idx 张图(按 toolCallId 从内存消息现抽,`Cache-Control: private, max-age=86400`) |
| DELETE | `/api/sessions/:id/queue?index=i` | 撤回第 i 条排队消息;不动当前轮,剩余原样重排 |
| DELETE | `/api/sessions/:id` | 从内存卸载(文件保留);`?file=1` 连会话文件一起删 |
| GET | `/api/workspaces` | 工作区列表(置顶 + 扫 `~/.pi/agent/sessions` 按 cwd 聚合 + 最近),返回 `{home,pins,hidden,workspaces:[{cwd,name,parent,sessionCount,running,modified,pinned,fromRecent}]}` |
| POST | `/api/workspaces/pin` `{cwd,pinned}` | 置顶/取消置顶(存 `~/.pi/agent/pibuddy-workspaces.json`) |
| POST | `/api/workspaces/hide` `{cwd或cwds,hidden}` | 隐藏/恢复条目(不动会话文件,隐藏顺带取消置顶) |
| POST | `/api/workspaces/clear-sessions` `{cwd或cwds}` | 删除工作区全部本地会话文件;在跑的跳过,内存中空闲的先逐出再删;返 `{ok,deleted,skipped}` |

## 客户端(APK)

`app/build/app/outputs/flutter-apk/app-release.apk`

首次打开 → 设置:服务器地址 `http://<电脑IP>:8788`、令牌、工作目录(服务器上的路径)→ 测试连接 → 保存。

功能:工作区切换(输入栏工作区弹层:最近目录+置顶+运行中标记,进入工作区默认恢复其最近活跃会话;行侧滑移除/隐藏、管理态批量操作) / 新会话(懒创建,首条消息才建会话,不再产生空会话) / 历史会话恢复与删除(删会话文件,列表显示时间+条数)、流式回复(含思考/工具状态)、排队/插话(忙时发送键变为菜单键:点击沿左上弧线展开三个悬浮按钮,选 ⚡插话=立即注入运行中的轮(不打断,气泡标"已插入当前轮",空闲时自动降级为普通发送)/⏳排队=当前轮结束后接上(排队期间不进消息流,只在输入栏上方挂"排队N"胶囊,轮到才落气泡)/■终止=停当前轮,已排队的继续跑)、过程折叠条(生命周期 chips 请求/思考/工具/失败/回复贴左单行窄屏等比缩,工作中者图标变实+放大脉冲,失败红色常显,思考按段计数,总耗时贴右;展开为扁平时间轴:思考/工具/文本各行其道,左侧节点+竖线贯穿,不再层层包卡片;滑到看不见折叠条时底部浮出“收起中间过程”胶囊,任意位置一键折叠并滚回);失败工具自动展开红色标出,历史与实时统一显示命令)、模型切换(输入栏常驻胶囊显示当前模型)、思考等级切换、中止运行、断线重连(指数退避+服务重启后按文件恢复会话)、标题栏状态灯(灰=无会话/绿=在线/青=生成中/红=断线)、错误日志(设置页查看)、消息气泡链接跳转、代码块一键复制、长按消息复制/编辑重发、消息时间戳、上下文占用指示(输入栏右侧 used/window + 迷你进度条,点击弹 Token 用量面板:本轮明细+累计统计)、思考等级常驻胶囊(思:高,仅多档模型显示)、附件上传(输入栏「+」键沿弧线弹出 相册/拍照/文件 三个悬浮按钮,与忙时发送键同一套菜单;图片挂缩略图、其它文件挂文件 chip 并显示上传进度,单文件≤15M;发送时每个附件一行 `[附件] 路径` 跟在正文后随消息发给 AI,气泡内图片可点开全屏/捏合缩放、文件显示为文件卡片,点开可复制服务器路径或下载/打开;发送失败附件与正文一起还原到待发区)、输入草稿按会话持久化(切会话/重启不丢)、决策卡(模型经 ask_user 工具在真分叉点提问:输入区上方出单选卡,选项整行竖排自动换行不截断、推荐项高亮带「推荐」标;可撤销类决策带倒计时,到点自动按推荐继续(模型经 autoDelaySec 开启,默认 3 秒,服务端计时,阅读下限按字数自动加长),碰到卡片/点倒计时即改手动、不再自动;选项点选即答/自定义文本回答/✕ 取消,不设倒计时的卡永不业务超时、24h 兜底按取消;后台会话提问时标题栏亮橙色警示点+Android 系统通知,点击回跳该会话回答,应答后通知自动撤除;断线重连按快照 pendingUi 恢复挂起卡)、设置页服务器目录浏览器(cwd 可视化选择,不再手敲路径)、MCP 工具自动可用(读 `~/.pi/agent/mcp.json`,与 pi CLI 共用配置;联网搜索/网页读取/zread/图像分析/浏览器自动化/微信开发者工具等,每会话独立连接;figma 需 OAuth 登录)、应用内检查更新(Android 启动静默查 /api/version,dl 目录 APK 文件名自动推导最新版:设置齿轮红点+设置页"下载新版"拉起浏览器)。Android 启动图标为品牌 π 图标。canvaskit 已本地化(web/canvaskit),网页不依赖 gstatic CDN。视觉规范集中在 `app/lib/tokens.dart`(渐变/强调色/圆角等 design token),改主题先改它。

### 外部派活(pibuddy:// 链接 / 分享面板 / 选中文字)

小V/快捷指令/浏览器/任意 App 都可以把任务派给 PiBuddy:

- `pibuddy://run?text=<prompt>&cwd=<工作目录>`(URL 编码):打开 app 即把 text 填入输入框并直接发送(忙时自动排队),带 `cwd` 先切工作区;服务器未配置时文字留在输入框。
- 分享面板:任意 App 分享纯文本 → PiBuddy → 直接发送;任意 App 选中文字 →「PiBuddy 发送」同效。
- 实现:`app/lib/deeplink.dart`(解析派发)+ `MainActivity.kt`(`pibuddy/links` 通道:冷启动 `initial` / 运行中 `onLink`)+ AndroidManifest 三个 intent-filter(VIEW/SEND/PROCESS_TEXT)。
- 安卓验证:`adb shell am start -a android.intent.action.VIEW -d "pibuddy://run?text=hi"`。vivo 小V 走「快捷指令 → 打开链接 → pibuddy://run?text=…」再语音执行。

## WSL2 局域网暴露(本机已配置)

## WSL2 局域网暴露(本机已配置)

WSL2 mirrored 模式,服务监听 `0.0.0.0` 后还需**双层防火墙**(管理员 PowerShell,已加过规则 `WSL-PiBuddy-8788` + `PiBuddy-8788`):

```powershell
New-NetFirewallHyperVRule -Name 'WSL-PiBuddy-8788' -Direction Inbound `
  -VMCreatorId '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}' -Protocol TCP -LocalPorts 8788 -Action Allow
New-NetFirewallRule -Name 'PiBuddy-8788' -Direction Inbound -Action Allow -Protocol TCP -LocalPort 8788 -Profile Any
```

⚠️ mirrored 模式**不要**用 `netsh portproxy`(会反噬成 WSL 幽灵占用)。手机验证:同一 WiFi 用 `http://192.168.1.100:8788`,ZeroTier 设备用 `http://192.168.193.99:8788`。Windows 宿主机自测只能用 `http://127.0.0.1:8788`。

## 安全提示

HTTP 明文 + Bearer token,仅限家庭局域网/ZeroTier 内使用;token 泄露等于放开电脑上的编码 agent,不要暴露公网。

## 已知取舍(极简版)

- 多工作区已支持(工作区切换器 v1.2.x);多服务器管理已支持(设置页)
- 工具调用只显示标题状态行,点开可看结果文本,不展示参数结构化视图;工具结果里的图片不回显到手机
- 附件只落在服务器临时目录且 48h 清理,不进工作区;PDF/Office 等非图片文件 Pi 的 read 工具不直接解析,由 AI 自行用 bash(如 pdftotext)处理
- 大文件走 HTTP 整体上传(分块流式发送但仍是单请求),弱网断开需重传,无断点续传
