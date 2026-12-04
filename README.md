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
| GET | `/api/fs?path=...` | 列目录子文件夹(设置页选 cwd 用),返回 `{path,parent,dirs[],error}` |
| GET | `/api/mcp` | MCP 服务器列表(读 `~/.pi/agent/mcp.json`),返回 `{servers:[{name,type,detail}]}` |
| GET | `/api/approval` | 工具审批档位，返回 `{mode,modes:[off,safe,always]}`;off=全放行,safe=默认(拦非只读工具远程确认),always=每个工具都确认 |
| POST | `/api/approval` `{mode}` | 切换审批档位(内存态,重启回 safe),全局流广播 `{t:"approval",mode}` |
| GET | `/api/skills?cwd=...` | Skill 列表(输入框 / 联想与设置页共用;全局 `~/.pi/agent/skills` + 项目 `<cwd>/.pi/skills`,项目同名覆盖),返回 `{skills:[{name,description,source,path,disableModelInvocation}]}` |
| POST | `/api/upload?name=x.png` | 上传图片到服务器临时目录(≤15M, 48h 自动清理)，返回 `{path}`；消息里以路径发给 AI，read 工具可直接看图 |
| GET | `/api/file?path=/tmp/pibuddy/x.jpg` | 回显已上传的图片(仅限上传目录,带 token)，App 聊天气泡用它显示图 |
| GET | `/dl/<文件名>` | 下载 APK 等(`server/dl/` 目录,免 token) |
| GET/POST | `/api/sessions/:id/thinking` | 查看/设置思考等级（POST `{level}`，会自动钐制到模型支持范围） |
| GET | `/api/sessions?cwd=...` | 列出工作目录的历史会话 |
| POST | `/api/sessions` `{cwd, path?}` | 新建会话;带 `path` 则恢复历史会话 |
| GET | `/api/sessions/:id/messages` | 消息快照(含 `pendingUi`:等待远程确认的请求，断线恢复用) |
| GET | `/api/sessions/:id/events` | SSE 流(delta/thinking/tool/assistant/done/error/ui_request/ui_resolve/ui_notify) |
| POST | `/api/sessions/:id/ui_response` `{id,confirmed?/value?/cancelled?}` | 应答远程确认卡片;未知 reqId 返 410;5 分钟无应答服务端自动收敛(confirm→拒绝，select/input→取消) |
| POST | `/api/sessions/:id/message` `{text}` | 发消息;忙时返回 `queued:true` 并排队(当前轮后接着跑) |
| POST | `/api/sessions/:id/abort` | 只停当前轮,排队的继续跑 |
| DELETE | `/api/sessions/:id/queue?index=i` | 撤回第 i 条排队消息;不动当前轮,剩余原样重排 |
| DELETE | `/api/sessions/:id` | 从内存卸载(文件保留) |

## 客户端(APK)

`app/build/app/outputs/flutter-apk/app-release.apk`

首次打开 → 设置:服务器地址 `http://<电脑IP>:8788`、令牌、工作目录(服务器上的路径)→ 测试连接 → 保存。

功能:新会话(懒创建,首条消息才建会话,不再产生空会话) / 历史会话恢复与删除(删会话文件,列表显示时间+条数)、流式回复(含思考/工具状态)、排队/插话(忙时发送键变为菜单键:点击沿左上弧线展开三个悬浮按钮,选 ⚡插话=立即注入运行中的轮(不打断,气泡标"已插入当前轮",空闲时自动降级为普通发送)/⏳排队=当前轮结束后接上(排队期间不进消息流,只在输入栏上方挂"排队N"胶囊,轮到才落气泡)/■终止=停当前轮,已排队的继续跑)、过程折叠条(轮数·总耗时·分工具计数·失败数红色常显,思考按段计数,流式时最后一行思考滑动预览;展开为扁平时间轴:思考/工具/文本各行其道,左侧节点+竖线贯穿,不再层层包卡片;滑到看不见折叠条时底部浮出“收起中间过程”胶囊,任意位置一键折叠并滚回);失败工具自动展开红色标出,历史与实时统一显示命令)、模型切换(输入栏常驻胶囊显示当前模型)、思考等级切换、中止运行、断线重连(指数退避+服务重启后按文件恢复会话)、标题栏状态灯(灰=无会话/绿=在线/青=生成中/红=断线)、错误日志(设置页查看)、消息气泡链接跳转、代码块一键复制、长按消息复制/编辑重发、消息时间戳、上下文占用指示(输入栏右侧 used/window + 迷你进度条,点击弹 Token 用量面板:本轮明细+累计统计)、思考等级常驻胶囊(思:高,仅多档模型显示)、拍照/相册上传图片(上传后路径拼进输入框随消息发送,点图全屏查看,捏合缩放)、输入草稿按会话持久化(切会话/重启不丢)、后台任务完成通知(Android,app 切后台时回复完成/出错弹系统通知)、设置页服务器目录浏览器(cwd 可视化选择,不再手敲路径)、MCP 工具自动可用(读 `~/.pi/agent/mcp.json`,与 pi CLI 共用配置;联网搜索/网页读取/zread/图像分析/浏览器自动化/微信开发者工具等,每会话独立连接;figma 需 OAuth 登录)、应用内检查更新(Android 启动静默查 /api/version,dl 目录 APK 文件名自动推导最新版:设置齿轮红点+设置页"下载新版"拉起浏览器)。Android 启动图标为品牌 π 图标。canvaskit 已本地化(web/canvaskit),网页不依赖 gstatic CDN。视觉规范集中在 `app/lib/tokens.dart`(渐变/强调色/圆角等 design token),改主题先改它。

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

- 单 workspace(客户端设置里改 cwd),多目录并行管理未做
- 工具调用只显示标题状态行,点开可看结果文本,不展示参数结构化视图;工具结果里的图片不回显到手机
- 无文件上传(图片已支持:拍照/相册 → 服务器临时目录 → 路径随消息发给 AI)
