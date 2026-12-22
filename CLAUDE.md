# CLAUDE.md

PiBuddy:Flutter(Android+web)手机客户端 ↔ Node HTTP+SSE 服务 ↔ 本机 Pi SDK 的 AI 编程助手。详细机制见 `PROJECT_MEMORY.md`,API 全表见 `README.md`。

## 环境

- Flutter: `/home/sean/.local/share/mise/installs/flutter/3.50.1/bin/flutter`(须 export PATH)
- 服务: `systemd --user` 单元 `pibuddy`,端口 8788,token 在单元环境(PIBUDDY_TOKEN,仓库不存);web 静态 8789(单元 `pibuddy-web`,serve `app/build/web`,python http.server,开机自起)
- 浏览器调试: `http://127.0.0.1:8789/?v=19`
- UI 布局探讨: 全局 html-proto skill(单文件原型)→ `/tmp/proto/pibuddy/`,桌面 `:8790` 手机 `:18790`(中继);用户说「留着」才拷进 repo `proto/`

## 常用命令

```bash
cd app
flutter analyze --fatal-warnings --no-fatal-infos   # 0 error/warning;info 只剩 material_ui 弃用提示
flutter test                                            # 测试须全绿
flutter build web && flutter build apk --release --target-platform android-arm64   # 只打 arm64,约 9.5MB;release.sh 同样参数
```

改完代码:analyze → test → build web → build apk;小改(几行、单文件、不碰构建/依赖)只 analyze + 相关测试,全链留给非平凡改动与发版(release.sh 会再跑一遍)。

E2E 浏览器测试默认不做,只在用户明确要求时才做。

## 子代理委派

- **所有委派一律走 PiBuddy 自己的 `subagent` 工具**(`{agent, task}` 单发;`tasks: [{agent,task},…]` 并行 ≤8 个、同时跑 4 个),**不用 pi-task 的 `task`**:那是独立进程,客户端只画普通工具行、无过程无轨迹;`subagent` 是进程内子会话,客户端有「子代理」行/折叠条 👥 chip/详情页,轨迹随会话 jsonl 落盘。名册 = `~/.pi/agent/agents/*.md`(coder/reviewer/explore/general/advisor/scout;项目级 `.pi/agents/` 需 trust;管理页 设置 → Pi 扩展 → 子代理),工具白名单取 frontmatter `tools`,只读型 agent 别加写工具
- **写代码一律委派给 `coder`**:新增/修改 `app/`、`server/`、测试、脚本等一切代码都由它动手,主 agent 不自己 edit/write 业务代码。主 agent 的职责是读代码、定位问题、定方案 → 派发 → 核对结果;彼此无依赖的任务用 `tasks` 并行
- task 必须自包含(子会话不共享本会话上下文,也不自动读 CLAUDE.md 等上下文文件、没有扩展/MCP 工具;skill 照常可用):目标、涉及文件 `路径:行号`、验收标准、非目标、写权限范围、要跑的验证命令(按规模给:小改 analyze + 相关测试,其余 analyze → test → build web → build apk)。**流程轻重跟任务规模走,小任务不做大工程**:小改(几行、单文件、意图明确)在 task 开头标「小改」,coder 走轻量路径(只读 CLAUDE.md、只跑相关检查、汇报 2–3 行);给 coder 的 task 只加一句「先读 CLAUDE.md 再动手」,不要求它主动通读 dart-*/flutter-* skill(子会话能看到 skill 清单,按描述被动匹配、用到才查;主动通读太耗时),确有需要再在 task 里点名某个 skill。有歧义先自己定好假设写进 task,不要留给它猜
- `subagent` 同步占住当前轮,没有后台/续跑/跨会话恢复;只拿回最终文本,过程看客户端详情页。长任务拆小;期间用户发消息按 followUp 排队,不会中断子代理
- coder 汇报后主 agent 必须核对:`git diff --stat` + 抽查关键文件,必要时自己复跑 analyze/test;以实际输出为准,汇报不可全信。非平凡改动再派 `reviewer`(只读 read/grep/find/ls,跑不了命令——验证命令由主 agent 先跑好,把结果写进 task)审一遍
- 主 agent 可直接写的只有非代码:CLAUDE.md / README / PROJECT_MEMORY.md / docs/ 与 /tmp 下的原型页

## 发版

```bash
./release.sh              # 自动 patch +1(如 1.0.2 → 1.0.3)
./release.sh 1.1.0 "说明"  # 指定版本+备注
```

脚本自动完成:版本校验(拒绝不比当前新)→ analyze/test/build web+apk → 改 pubspec → git commit → cp APK 到 `server/dl/PiBuddy-vX.Y.Z.apk` → curl 验证 `/api/version`。手动发版仍按同样顺序。

## 代码结构

- `server/index.mjs`:组合根(装配 + 内联少量路由);服务端逻辑按域拆在同目录 `*.mjs`(sessions / session_routes / workspaces / skills / messages / misc_routes / http / upload / naming / concurrency),无框架
- `app/lib/tokens.dart`:design token(`T.*` + `Palette` + `SchemeTones`),改主题/圆角/配色只改这里,lib 内不许出现 `Color(0x…)`
- `app/lib/chat_controller.dart`:ChangeNotifier 门面——会话命令链、决策卡;经构造直传(`widget.c`),widget 用 `ListenableBuilder` 订阅。方法按职责放在两个 `part` 的具名 extension 里:`chat_commands.dart`(ChatCommands:会话/发送/输入/模型/工作区)、`chat_events.dart`(ChatEvents:SSE 事件 17 分支/快照/决策卡应答/收尾);被 test `@override` 或经 `dynamic` 调用的方法(send/useSession/refresh/pickModel/pickThink/unqueue)必须留在类本体,extension 成员不能被 override。SSE 生命周期在 `session_link.dart`(SessionLink:订阅/seq 门/快照对齐/重连),后台决策卡徽标+全局流在 `notice_ledger.dart`(NoticeLedger;任务完成的提醒由原生小组件轮询发系统通知,客户端无通知托盘),把事件变成气泡的规则在 `transcript.dart`(Transcript:items/pendingQ/工具索引,无 Flutter 依赖、不发通知、时钟由调用方传);三者自带状态,变化经门面转发通知
- `app/lib/store.dart`:持久化唯一入口(`Store.instance` + 键名 `K`),`settings.dart`:Settings/ServerProfile;lib 内其它文件不直接碰 SharedPreferences
- `app/lib/widgets/`:chat_screen / bubbles / input_bar / settings 等。千行级 widget 一律用 `part`/`part of` 拆成同 library 的小文件(气泡 bubbles_*.dart、面板 script_*_sheet.dart、工作区树 tree_*.dart、输入栏 input_*.dart);State 太大时把普通方法搬进 `extension on _XxxState` 的 part,extension 里刷 UI 走类内的 `_refresh(setState)` 转发(`setState` 是 @protected),不要用 ignore 压警告。单文件 ≤1000 行、单 build ≤120 行为界
- 无状态管理框架:ChangeNotifier + 构造直传 + ListenableBuilder,保持这个模式
- 注释只写当前约束(为什么这样、不能怎样),不写变更史("不再/原先/review #N");变更史进 PROJECT_MEMORY.md

## 关键约束

- 服务端终止任务必须 clearQueue → abort → 逐条 runPrompt 重排(直接 abort 会吞排队的 followUp)
- 滚动/布局几何判断必须在 `addPostFrameCallback` 里做(回调时 localToGlobal 是旧几何)
- ListView 懒加载:滑出视口的元素会卸载,GlobalKey.currentContext 为 null;跨滚动位置定位用缓存的列表坐标(chat_controller.dart 的 `RunStripAnchor`)
- 服务器 token/端口等敏感值不要写进客户端仓库新文件;token 的来源是 systemd 单元环境
- **不要重启 pibuddy 服务**:AI session 本身就跑在这个进程里,`systemctl restart pibuddy` 会杀掉当前会话;服务端改动用 `PIBUDDY_PORT=8799 PIBUDDY_TOKEN=x node index.mjs` 另起实例验证,下次用户自己重启时生效。另起实例用完**按 PID kill**;禁止 `pkill -f 'node index.mjs'` 这类模式杀——它同样匹配 8788 的服务进程,会触发 systemd 重启并打断当前会话(也杀掉跑脚本的 bash 自己)

## 测试技巧

以下 E2E 手段仅在用户要求时使用;

- 浏览器 E2E:先 JS 执行 `document.querySelector('flt-semantics-placeholder').click()` 开 a11y,再 take_snapshot 用 uid 点击;输入用 点击输入框+Ctrl+A+type_text(mcp fill 吞 CJK 首字)
- 合成 wheel/pointer/长按事件到不了 Flutter CanvasKit;滚动交互只能写 widget test
- 真服务端交互的测试用 `test/support/fake_server.dart`:`initTestEnv()`(装 MemStore + 关 HttpOverrides)、`ctrlFor(server)`、`until(条件)`;`FakeServer.start()` 进程内假服务端,`holdEvents` 拿流推事件,`routes` 兜底特殊语义,`hits/bodies` 断言请求;持久化断言读 `Store.instance as MemStore` 的 `[K.x]`,不要直接碰 SharedPreferences
- `flutter analyze` 默认 `--fatal-infos`,带 60 条 material_ui 弃用 info 时要加 `--no-fatal-infos` 才 exit 0(release.sh 已如此)
- flutter test 里 debugPrint 会丢行;调试打印用 `throw StateError('PROBE ...')` 或 `fail(...)`
- 消息 ground truth 看会话 jsonl: `ls -t ~/.pi/agent/sessions/<cwd-slug>/*.jsonl | head -1`
