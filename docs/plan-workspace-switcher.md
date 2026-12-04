# 工作区快速切换 · 需求与动工计划

状态：草案 v1（待确认）· 2026-12-04 · 目标版本 1.2.0
参考：OhMyBuddy 1.12.0m 的项目列表机制（`server/pi-session-store.js:155 listProjects`、`public/pi-chat.js:1161 loadProjects`、`workspace-preferences-service.js:206 setProjectPinned`）

## 1. 背景与目标

现在换一个工作目录要点 6 次（设置 → 服务器 → 编辑 → 选目录 → 使用 → 保存 → 保存），而且「上次在哪个目录、打开了哪个会话」没有任何记录。

目标：**在聊天页一键打开工作区列表，点一下切过去，并自动回到那个目录上次打开的会话。**

非目标（本期不做）：工作区改名/别名、隐藏工作区、搜索、跨服务器统一列表、在弹层里删除会话。

## 2. 概念

| 术语 | 含义 | 存在哪 |
|---|---|---|
| 工作区 workspace | 服务器上的一个目录（cwd），会话按它隔离 | — |
| 派生列表 | 扫 `~/.pi/agent/sessions/*/` 全部会话头部的 `cwd` 聚合出的工作区，带会话数、最近时间 | 服务端实时算，不落盘 |
| 置顶 pins | 用户钉住的工作区，排最前 | 服务端 `~/.pi/agent/pibuddy-workspaces.json` |
| 最近 recent | 客户端切过、但可能还没会话的目录（兜底） | 客户端 `ServerProfile.recentCwds`（≤12） |
| 上次会话 lastSession | 每个工作区最近一次打开的会话文件 | 客户端 `ServerProfile.lastSession`（cwd → sessionFile） |

## 3. 场景

1. 手机上聊到一半想换项目：点输入栏的工作区 chip → 列表 → 点 `hynix-toktok` → 弹层关闭，chip 变成 `hynix-toktok`，自动打开 toktok 上次的会话（含运行中状态）。
2. 第一次用：打开列表就有 30 多个从 CLI/TUI 用过的目录，按最近使用排好，不需要先「收藏」。
3. 切到一个从没在 PiBuddy 打开过的目录（CLI 用过）：点 → 没有上次会话记录 → 新会话。
4. 切到全新的空目录：选择目录 → 浏览 → 使用此目录 → 切换；它进入「最近」并显示「还没有会话」。
5. 常用目录固定在顶部：点行尾图钉 → 跳到「置顶」段第一位；再点取消。
6. 正在跑任务的会话切走：任务在服务端继续，完成时照常收到全局通知；切回来时恢复运行中状态。
7. 目录被删了：下次打开列表自动消失（置顶记录保留，目录再出现时仍是置顶）。

## 4. 动工路线

| 阶段 | 内容 | 文件 | 预估 |
|---|---|---|---|
| 0 服务端 | `GET /api/workspaces`（派生 + 30 s 缓存 + recent 合并）、`POST /api/workspaces/pin`（偏好文件原子写） | `server/index.mjs` | ~90 行 |
| 1 数据层 | `ServerProfile` 加 `recentCwds` / `lastSession`；控制器保留 servers 列表，提供读-改-写的 `_persistProfile()` | `app/lib/models.dart`、`app/lib/chat_controller.dart` | ~60 行 |
| 2 切换逻辑 | `orderWorkspaces()` 纯函数、`switchWorkspace()`、`useSession(path:)` 记录上次会话、`applySettings` 修 cwd 变更隐患、懒创建路径记录 | `app/lib/chat_controller.dart`、`app/lib/models.dart` | ~90 行 |
| 3 弹层 UI | 新建 `workspace_sheet.dart`；工作区 chip 改入口；复用 `CwdPicker` | `app/lib/widgets/workspace_sheet.dart`（新）、`app/lib/widgets/input_bar.dart:487` | ~260 行 |
| 4 测试 | 排序纯函数单测；弹层 widget 测试；切换流程 widget 测试（stub `HttpServer`） | `app/test/workspace_*_test.dart` | ~200 行 |
| 5 收尾 | analyze → test → build web/apk → 浏览器 `http://127.0.0.1:8789/?v=20` 看深浅两套 → `./release.sh 1.2.0 "工作区快速切换"` | — | — |

阶段 0–2 做完即可用 curl 验证数据链路；3 做完功能可用；每阶段独立可跑。

## 5. 详细需求

### 5.1 服务端（`server/index.mjs`）

**R-S1 `GET /api/workspaces?recent=<JSON数组>`**

请求：`recent` 可选，客户端最近切过的目录（≤16 项，超出截断）。

响应：

```json
{
  "home": "/home/sean",
  "pins": ["/home/sean/.local/learn/pibuddy"],
  "workspaces": [
    {
      "cwd": "/mnt/d/work/hynix-toktok",
      "name": "hynix-toktok",
      "parent": "/mnt/d/work",
      "sessionCount": 5,
      "running": 1,
      "modified": 1733590000000,
      "pinned": true,
      "fromRecent": false
    }
  ]
}
```

规则：
- 扫 `path.join(getAgentDir(), "sessions")` 下每个目录，`await SessionManager.listAll(dir)`（此版本返回 Promise），按会话 `cwd` 聚合：`sessionCount`、`modified = max(会话 modified)`、`running = live 中 isStreaming 且 cwd 相同的数量`。
- 排除 `TEMP_CWD`（`/tmp/pibuddy-scratch`）和 `/tmp`（旧临时会话落点）。
- 每个 cwd 过 `fs.realpath` + `fs.access(R_OK | X_OK)`；不存在 / 不可进的直接不返回（置顶记录留在文件里）。realpath 后相同的合并为一条，`cwd` 用 realpath 结果。
- `recent` 里的目录同样校验；不在派生结果里的追加为 `sessionCount: 0, modified: null, fromRecent: true`，保持传入顺序。派生部分按 `modified` 倒序。
- `pins` 原样返回文件内容；`pinned` = 在 pins 里。最终排序由客户端决定（R-C3），服务端不排。
- 缓存：派生部分（不含 recent 合并）缓存 30 s；`openSession()` 与 `DELETE /api/sessions/:id?file=1` 时清缓存。实测全量扫描 39 目录 / 142 会话 ≈ 0.4 s，缓存后 < 10 ms。

**R-S2 `POST /api/workspaces/pin`** body `{cwd, pinned}` → `{ok: true, pins: [...]}`

- 文件 `~/.pi/agent/pibuddy-workspaces.json`：`{"version": 1, "pins": [...]}`；读不到 / 损坏视为空。
- `pinned: true` → `pins = [realpath(cwd), ...pins.filter(p => p !== cwd)]`（最近置顶在前，上限 50）；`false` → 过滤。
- 写入：临时文件 + `rename`，mode `0o600`。
- 不校验目录是否存在（允许先钉后建），但 `cwd` 必须是绝对路径。

**R-S3 鉴权**：两个接口都走现有 `authorized()`。用 `POST` 而非 `PATCH`，因为客户端 `Api` 只有 get / post / delete（`app/lib/api.dart:54-94`）。

### 5.2 客户端数据

**R-C1 `ServerProfile` 新字段**（`app/lib/models.dart`）
- `List<String> recentCwds`（json `recentCwds`，缺省 `[]`）：最近切换过的目录，最新在前，去重，上限 12。
- `Map<String, String> lastSession`（json `lastSession`，缺省 `{}`）：cwd → sessionFile。
- `fromJson` 容忍缺字段（老安装的 JSON 没有这两项）。
- 方法：`touchCwd(cwd)`、`rememberSession(cwd, path)`、`forgetSession(cwd)`。

**R-C2 控制器持久化**（`app/lib/chat_controller.dart`）
- `load()` 保留 `_servers` 与 `_activeId`（现在读完即丢，`chat_controller.dart:117-138`）。
- `Future<void> _persistProfile()`：读-改-写 —— 从 SharedPreferences 重新 `ServerProfile.load`，找到 active，把 `settings.cwd`、`recentCwds`、`lastSession` 写回，`ServerProfile.save`。
- 调用时机：`switchWorkspace` 成功、`useSession` 记录上次会话、懒创建会话后。

### 5.3 切换逻辑

**R-C3 `orderWorkspaces()` 纯函数**（`app/lib/models.dart`，可单测）
输入：服务端 `workspaces`、`pins`、客户端 `recentCwds`。
输出：置顶（按 pins 顺序）→ `fromRecent` 条目（按 recentCwds 顺序）→ 其余按 `modified` 倒序；同 cwd 只保留一条。

**R-C4 `Future<void> switchWorkspace(String cwd, {bool persist = true})`**
1. `cwd == settings.cwd && openCwd == null && !temp` → 直接返回（不重置会话）。
2. 让在途的 `useSession` 失效：`_sessGen++; sseSub?.cancel(); cancelSse?.call(); rTimer?.cancel()`。**不 abort** 正在跑的任务（服务端继续，全局通知照常；与「切服务器时 abort」不同，那里是因为旧服务器不可达）。
3. `settings.cwd = cwd; temp = false; openCwd = null;`；`touchCwd(cwd)`；`persist` 为真时 `_persistProfile()`。
4. 恢复上次会话：`lastSession[cwd]` 有值 → `GET /api/sessions?cwd=` 找 `path` 相等项 → 找到：`POST /api/sessions {cwd, path}` → `useSession(id, name, running, cwd: cwd, path: path)`；找不到（已删除）：`forgetSession(cwd)` → `newSession()`。无记录 → `newSession()`。
5. 任何一步异常 → `error('切换工作区失败: $e')`，保持空态，不让用户卡在旧目录。
6. 成功后 `_notify()`，chip 标签变为新目录名。

**R-C5 `useSession` 增加 `String? path` 参数**：非临时且 `path != null` 时 `rememberSession(_cwd, path)` + `_persistProfile()`。三处调用传 `path`：历史弹层（`s.path`，`sessions_sheet.dart:395`）、`switchWorkspace` 恢复、懒创建（`POST /api/sessions` 返回的 `sessionFile`，`chat_controller.dart:851`）。

**R-C6 `applySettings()` 修正**（`chat_controller.dart:160`）：记录 `_appliedCwd`；`ident` 变了照旧 `newSession()`；仅 `settings.cwd` 变了（设置页改了目录）→ `switchWorkspace(settings.cwd, persist: false)`（设置页已保存）。顺手修掉「当前会话属旧目录、历史列表按新目录查」的隐患。

**R-C7 预热**：`applySettings()` 末尾 `unawaited(api!.get('/api/workspaces'))`，首次打开弹层不用等扫描。

**R-C8 草稿**：`draft.new` 仍是全局键（现有行为），切换后 `restoreDraft()` 会显示同一份未发送草稿；本期不改，记入后续。

### 5.4 工作区弹层 UI

**动手前六行**

1. **用户与任务**：Sean，Android 手机竖屏（主视口 390×844 dp），web 同构；正在聊天，想切到另一个常用目录并回到上次现场。
2. **主角与主动作**：主角 = 当前行（主色淡底 +「当前」）和「置顶」段第一行；主动作 = 点一行切换。降级：置顶 = 行尾 18 dp 图钉按钮；选择目录 = 标题行右侧文字按钮。
3. **基线与偏离**：基线 = 本项目历史弹层（标题行 + 列表 + 底部弹层 0.72 高）和 OMB 侧栏项目行（图标 / 名称 / 路径 / 计数）。偏离一处：分「置顶 / 最近」两段，用留白 + 小标题分开，不画分隔线；不放搜索框（工作区 ≤ 40 个）。
4. **方向**：一眼看清「现在在哪、常去哪」。整页只有列表，没有首屏说明。
5. **字体、色彩、主视觉**：行标题 14 / w500（当前 w600），副文本 `T.fsMicro` 11 `onSurfaceVariant`；行底 `palette.fillSubtle`，当前行 `cs.primary @ 10%`，「当前」胶囊 `primary @ 14%` + primary 文字；已钉图钉 `cs.primary`，未钉 `onSurfaceVariant`；分段标题 `T.fsLabel` 12.5 / w600 `onSurfaceVariant`。无图，图标用 Material（`folder_outlined` / `push_pin_outlined` / `push_pin_rounded`）。深浅两套全走 token，不写死颜色。
6. **动效与状态**：行按下 → `T.durFast` 水波；切换成功 → 弹层关闭，chip 标签 `AnimatedSwitcher` `T.durBase` 淡入；置顶切换 → 行立即换段，`T.durFast` 淡入，不做位移动画（第一期）。状态：加载中（打开前等待，`LayerGuard('workspaces')` 防重）、空、正常、出错（`c.error` 提示条，弹层不开）、切换失败（提示条 + 空态）。

**结构**（`showWorkspaceSheet(BuildContext, ChatController)`，新文件 `app/lib/widgets/workspace_sheet.dart`，样式对齐 `sessions_sheet.dart`）

```
showModalBottomSheet(showDragHandle, isScrollControlled, 高 0.72)
└ SafeArea > Column
  ├ 标题行 Padding(20,6,8,2) Row[ Expanded('工作区 (N)' 15/w700), TextButton('选择目录') ]
  ├ Expanded ListView.builder padding(16,0,16,8)
  │   ├ 「置顶」段标题（pins 非空时）Padding(4,12,4,6)
  │   ├ 置顶行 × n
  │   ├ 「最近」段标题（有非置顶项时）
  │   ├ 最近行 × m
  │   └ 空态：居中 '还没有工作区'(fsBody) + '选一个目录开始'(fsLabel) + FilledButton.icon(folder_open, '选择目录')
  └ 无底部按钮
```

**行**（行间距 6，与历史弹层一致）

| 位置 | 内容 |
|---|---|
| 容器 | `Material(color: cur ? primary@.10 : fillSubtle, radius T.rBubble 16)` + `ListTile(contentPadding h14 v4)` |
| leading | `CircleAvatar(radius 17, bg stroke)`；图标：已钉 `push_pin_rounded`(primary)，否则 `folder_outlined`(onSurfaceVariant)；当前行图标 primary |
| title | `name`，14，当前 w600 / 其余 w500，单行省略 |
| subtitle | `parent`（`home` 前缀换 `~`，末尾加 `/`）· 有会话：`relTime(modified) · N 个会话`；`running > 0` 前置 `▶ 运行中 ·`（primary）；`fromRecent`：`还没有会话` |
| trailing | 当前：「当前」胶囊（同历史弹层）；否则 `IconButton(size 18, push_pin_outlined / push_pin_rounded, tooltip '置顶' / '取消置顶')` |

**交互**
- 点行 → `Navigator.pop` → `c.switchWorkspace(cwd)`。
- 点图钉 → 弹层内乐观更新（立刻换段）→ `POST /api/workspaces/pin`；失败回滚并 `c.error('置顶失败: $e')`。
- 「选择目录」/ 空态按钮 → 关弹层 → `Navigator.push(CwdPicker(settings: c.settings, initial: c.settings.cwd))`（`settings_screen.dart:1045`，已 `Navigator.pop(context, cur)` 返回 `String`）→ 结果非空 → `c.switchWorkspace(dir)`。
- 每次打开重新拉 `GET /api/workspaces?recent=<recentCwds>`（服务端 30 s 缓存，开销小）。

**入口变更**（`app/lib/widgets/input_bar.dart:487`）
- 工作区 chip `onTap` → `showWorkspaceSheet`；tooltip `'工作区：$cwd（点击切换）'`；临时会话时 chip 仍显示 `bolt` + 「临时」，点击同样打开工作区弹层（作为切回去的入口）。
- 「历史」chip 不变，消除两个 chip 同功能的问题。

### 5.5 `CwdPicker` 复用
- 不改接口直接复用；它只依赖 `Settings` 读服务器地址。
- 可选：挪到 `widgets/cwd_picker.dart` 减少弹层对设置页的依赖。默认不挪，减少无关改动。

## 6. 验收标准

1. 打开弹层 ≤ 300 ms 出现（缓存后）；当前目录在列表中且带「当前」。
2. 列表包含所有本机有会话且目录存在的 cwd（当前机器 34 个），不含 `/tmp/pibuddy-scratch`。
3. 点任一行：弹层关闭，chip 标签变为该目录名，会话切到该目录上次打开的会话（有则恢复消息与运行状态，无则空态「新会话」）；历史弹层显示该目录的会话。
4. 该目录若有正在运行的会话，恢复后显示运行中并继续接收流。
5. 置顶后立即出现在置顶段首位；重开 app 仍置顶；网页端打开同一服务器也置顶。
6. 选择一个从未用过的目录并切换：列表出现该目录、副标题「还没有会话」、会话为空态；发一条消息后副标题变为 `刚刚 · 1 个会话`。
7. 在设置页改 cwd 回到聊天页：会话切到新目录（不再停留在旧目录的会话里）。
8. 断网 / 服务器 500：弹层不开或切换失败时有提示条，不崩溃、不卡死。
9. `flutter analyze` 0 error，`flutter test` 全绿，新增测试 ≥ 3 个。

## 7. 测试计划

- `app/test/workspace_order_test.dart`：`orderWorkspaces` 置顶优先 / recent 顺序 / modified 倒序 / 去重。
- `app/test/workspace_sheet_test.dart`（stub `HttpServer`，沿用 `app/test/first_send_test.dart` 的 `HttpOverrides.global = null` 写法）：渲染标题与两段；当前行有「当前」胶囊；点行调用 `POST /api/sessions` + `GET /messages` 并关闭；点图钉调用 `POST /api/workspaces/pin` 且行换段；空态按钮存在。
- `app/test/workspace_switch_test.dart`：`switchWorkspace` 有上次会话 → 恢复；记录被删 → 新会话；`recentCwds` / `lastSession` / `cwd` 写回 SharedPreferences；`applySettings` 仅改 cwd 时触发切换。
- 服务端手测：`curl /api/workspaces`、`curl -X POST /api/workspaces/pin`；`systemctl --user restart pibuddy` 后置顶保留、缓存失效。

## 8. 后续迭代（本期不做，按价值排）

1. 历史弹层标题行显示当前工作区名 + 「切换」入口。
2. 隐藏工作区（左滑 → 服务端 `hidden`，有会话也可隐藏）。
3. 工作区别名。
4. 草稿按工作区分键（`draft.new.<cwd>`）。
5. 弹层内搜索（工作区 > 50 时）。
6. 置顶 / 取消的位移动画（`AnimatedList`）。

## 9. 风险

- `SessionManager.listAll` 全量扫描成本随会话数线性增长（现 142 个 ≈ 0.4 s）；30 s 缓存 + 预热可覆盖；将来过慢改为只读每个 jsonl 首行。
- `ServerProfile` 读-改-写与设置页同时写：UI 单线程、设置页 pop 后才回聊天页，实际不并发；若出现覆盖再加版本号校验。
- `recent` 里的目录在服务器上被删：服务端不返回，客户端保留在 `recentCwds`（最多 12 条，无害）。
