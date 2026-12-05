# APP 端 UI/UX 升级 · 实施方案

状态：草案 v1（待确认）· 2026-12-05 · 基线 1.2.33 · 目标 1.2.34 → 1.3.x
来源：2026-12-05 全量 UI/UX 走查（`app/lib` 全部 widget、`tokens.dart`、服务端命名逻辑；390×844 与 1440×900 截图；对比度计算；临时 widget test 探针）
参考：`docs/run-strip.md`（过程是脚注）、`docs/plan-workspace-switcher.md`（工作区语义）

## 1. 背景与目标

PiBuddy 的 token 体系、strip/时间轴、决策卡已经成型，剩下的进化空间集中在三处：**几个每次都会碰到的 bug**、**系统级可达性底座缺失**（本地化、触控、震动、减弱动态、字体缩放）、**阅读与输入的密度**。本方案只做 APP 端（Android 优先，web 顺带受益的部分标注）。

目标（可度量）：

1. 长按用户气泡能弹出「复制 / 编辑重发」；系统菜单全中文。
2. 浅色主题所有信息性文字 ≥ 4.5:1（脚本可验）。
3. 所有可点元素热区 ≥ 44dp（widget test 可验）。
4. 输入卡常驻高度从 ≈165dp 降到 ≈110dp。
5. 回答里的 `##/###` 有可见层级；平板/宽屏一行 ≤ 75 字。
6. 等待时能看到「现在在做什么」一句静态文字。

非目标（本期不做）：桌面双栏布局、键盘快捷键、真正的 regenerate（替换上一条答案）、会话分页。

## 2. 概念

| 术语 | 含义 | 落在哪 |
|---|---|---|
| 批次 A/B/C | 止血与底座 → 阅读体验 → 输入区与会话管理，各自独立可发 | §4 |
| `T.tapMin` | 触控热区下限 44dp（视觉尺寸不变，热区扩到 44） | `app/lib/tokens.dart` |
| `reduceMotion(ctx)` | 读 `MediaQuery.disableAnimationsOf`，动画退化为静态 | `app/lib/util.dart` |
| `Haptics` | 震动封装（可在设置里关） | `app/lib/util.dart` + 设置页 |
| `toast(ctx, text)` | 统一 SnackBar 入口，按输入卡实际行数算 bottom inset | `app/lib/util.dart` |
| 信息性文字 | 时间戳、计数、提示、错误等需要被读到的字；下限 12px、4.5:1 | — |

## 3. 场景

1. 用户长按自己发的一条长消息想「编辑重发」→ 现在弹出的是英文 Copy；改后弹出中文工具栏：复制内容 / 编辑重发 / 全选。
2. 系统字体调到 1.5× → 输入卡、设置页、排队 chip 不裁切。
3. 系统开了「减弱动态效果」→ 打字机直出、呼吸点/光标/状态点静止。
4. 发送一条消息、决策卡到达、长按菜单 → 手指有轻震。
5. 首轮跑了 10 分钟 → 会话列表与 AppBar 显示「新会话 · 进行中」而不是 `<skill name=…`。
6. 回答里有 `## 方案` / `### 细则` → 字号字重与上边距有层级；平板上一行不超过 75 字。
7. 忙碌中 AppBar 标题下方一行「正在 bash · flutter test」，不随 delta 跳动，tool 切换时才变。
8. 输入卡只剩两行：`[📁 pibuddy] [✦ glm-5.4 · 高] … (ctx 环)` / 输入框 + 图片 + 发送；历史会话改从标题点开。

## 4. 动工路线

| 批次 | 版本 | 内容 | 工作量 |
|---|---|---|---|
| A 止血 + 底座 | 1.2.34–1.2.36（每条独立可发） | A1–A11 | ≈ 5.5 天 |
| B 阅读体验 | 1.3.0 | B1–B8 | ≈ 6.5 天 |
| C 输入区 + 会话管理 + 设置 | 1.3.x | C1–C10 | ≈ 10 天 |

顺序建议：A 全部 → B1/B2/B6/B7（便宜、天天见）→ C1 输入卡（最大体感）→ 其余 B → 其余 C。

---

## 5. 详细需求

### 5.1 批次 A · 止血 + 系统底座

**A1 用户气泡长按菜单失效（实测 bug）**
- 现象：`bubbles.dart:114 userActions` 挂在外层 `GestureDetector.onLongPress`，但气泡内 `SelectableText` 的长按识别器赢下手势竞技场，弹出英文系统工具栏（探针：`menu=0 toolbar=1`）。
- 方案：删掉外层长按；用户气泡的 `SelectableText` 传 `contextMenuBuilder`，返回 `AdaptiveTextSelectionToolbar(buttonItems: [...])`：`复制内容`（整条，`copyText`）、`编辑重发（放回输入框）`、`全选`、`复制选中`（`EditableText.getEditableText(context)` 取 selection）。`userActions` 改为被 toolbar 调用的纯函数。
- 验收：长按用户气泡出现中文工具栏且四项可用；`test/message_actions_test.dart` 新增用例。
- 工作量 0.5 天。

**A2 系统文案本地化**
- `main.dart:360 MaterialApp` 加 `localizationsDelegates: GlobalMaterialLocalizations.delegates`、`supportedLocales: [Locale('zh')]`、`locale: Locale('zh')`；`pubspec.yaml` 加 `flutter_localizations: sdk: flutter`（会带入 `intl`）。
- 验收：选词菜单「复制 / 全选」，`Tooltip` 无英文残留；探针 `copyEn` 变 0。
- 0.5 小时。

**A3 浅色主题对比度**
- 计算值（白底）：设置页 hint `#94A3B8` 2.56、输入框 hint 3.59、时间戳/meta α.75 4.01、页脚 3.38、错误字在错误底 4.01、success 3.77、warn 3.19；深色全部 ≥4.5（除 offline 3.44、代码行号 2.67 为装饰性）。
- 方案（`main.dart buildTheme`，深色不动）：
  - `inputDecorationTheme.hintStyle` 用 `inkMuted`（`#475569`，6.77）不透明；聊天框 hint（`input_bar.dart:658`）与 `_micro`（α.75）、页脚（α.7）在浅色下 α=1，深色保持 α。加 `Palette.microInk` 一个 token 统一这三处。
  - 浅色 `success → #047857`、`warn → #B45309`、错误文字用 `#B91C1C`（`Palette.errorText`），错误底保持 12% tint。
- 验收：`tool/contrast_check.dart`（新，纯 Dart 脚本）输出全部配对 ≥4.5；A/B 截图肉眼复核。
- 0.5 天。

**A4 会话标题兜底**
- 服务端 `server/index.mjs:172 sanitizeTitle`：先剥 `<skill[^>]*>[\s\S]*?</skill>` 与其它 `<…>` 标签，再清洗；结果为空 → `'新会话'`。命名完成前列表接口返回该兜底。
- 客户端 `ChatController.sessionName` 同样兜底（老会话已落盘的脏标题）。
- 顺手：会话列表长按 → 「重命名」（服务端新增 `POST /api/session/rename`，复用 `appendSessionInfo` 写 `session_info`，与 autoName 同机制）。
- 验收：首轮运行中列表显示「新会话」；server 单测 `sanitizeTitle` 5 例。
- 1 小时（重命名 0.5 天，可挪到 C3）。

**A5 历史弹层即时打开**
- `sessions_sheet.dart:26-51`：先 `showModalBottomSheet`，sheet 内部 `StatefulWidget` 自己 `Future.wait` 三个请求，等待期显示 6 行骨架；失败显示「加载失败 · 重试」。
- 验收：点击后 100ms 内 sheet 可见（widget test：未 resolve 的 Future 下 `find.text('历史会话')` 已存在）。
- 0.5 天。

**A6 触控热区底线**
- 新增 `T.tapMin = 44`。逐处处理（视觉不变、热区扩大）：
  - `input_bar.dart:20 _Chip`：`ConstrainedBox(minHeight: T.tapMin)` + 内部 pill 用 `Padding` 压回原高；相邻间距从 8 调到 12 避免热区重叠。
  - 排队 chip（`:574/:589 height: 30`）、skill 标签 ✕（`:544`）、待发图片删除钮（`:429` 20×20）、代码块 `_expandBtn/_copyBtn`（`code_block.dart`，`IconButton` 去掉 28 约束改 `padding: EdgeInsets.all(7)` + 默认 padded 热区）、时间轴折叠行（v3 padding → 外层 `ConstrainedBox(minHeight: 44)`）。
  - `FloatingActionButton.small` 与 `IconButton` 默认已 padded 到 48，不动。
- 验收：widget test `tap_targets_test.dart`：对 `_Chip`、排队 chip、删除钮 `getSize` 高 ≥44。
- 1 天。

**A7 震动反馈**
- `util.dart` 新增 `Haptics.send()/impact()/select()`，内部检查 `SharedPreferences 'haptics'`（默认开）；设置页「反馈」卡加开关。
- 触点：发送 `selectionClick`、决策卡到达 `mediumImpact`、长按菜单/底部弹层 `lightImpact`、决策卡倒计时结束 `notification`、删除确认 `mediumImpact`。
- 0.5 天。

**A8 减弱动态**
- `util.dart` `bool reduceMotion(BuildContext) => MediaQuery.disableAnimationsOf(context)`。
- 应用点：`typing.dart Typewriter`（直出全文）、`bubbles.dart _Breath/_Caret/_CompactDots`、`chat_screen.dart _StatusDot`（静止实心点）、`input_bar.dart` 的 `AnimatedSwitcher`（时长 0）。`_MemoMarkdownState` 的 `MarkdownBody` 不动。
- 验收：widget test `reduce_motion_test.dart`：`MediaQuery(disableAnimations: true)` 下 `Typewriter` 首帧即全文，`find.byType(CustomPaint)` 的呼吸动画 controller 不 running。
- 0.5 天。

**A9 字体缩放**
- `chat_screen.dart` 根包 `MediaQuery.withClampedTextScaling(maxScaleFactor: 1.4)`（上限 1.4，避免布局崩）。
- 固定高度改最小高度：排队 chip `SizedBox(height: 30)` → `ConstrainedBox(minHeight: 30)`；待发缩略图 66 → `minHeight`；模型弹层 `maxHeight: 460` 保持但内容可滚。
- 验收：widget test 在 `textScaleFactor = 1.4` 下 `InputBar`、`SettingsScreen`、`ChatScreen` 无 overflow 异常。
- 0.5 天。

**A10 手机端换行**
- `input_bar.dart:640`：`textInputAction: kIsWeb ? TextInputAction.send : TextInputAction.newline`；移动端回车换行，发送靠按钮；web/桌面保持 Enter 发送、Shift+Enter 换行。注释同步改掉。
- 验收：真机 Gboard 回车出换行；`onSubmitted` 在移动端不再触发。
- 0.5 小时 + 真机验证。

**A11 「重新生成」名实**
- `bubbles.dart:89` 标题改「再问一次」，副标题保留提问预览；图标 `replay`。
- 10 分钟。

### 5.2 批次 B · 阅读体验

**B1 Markdown 标题层级 + 行内代码配色**
- `bubbles.dart:730 _answerSheet` 增加：`h1` 22/w700/上 20 下 8，`h2` 19/w600/上 18 下 6，`h3` 16/w600/上 14 下 4，`h4` 14/w700/上 10 下 2，`h5/h6` 13/w700 onSurfaceVariant；`h*Padding` 同步。
- `code`（行内）改 `color: onSurface, background: palette.codeBg, fontFamily mono`，链接保留下划线；去掉行内代码的青色。
- 验收：截图对照；widget test 断言 `MarkdownStyleSheet.h2.fontWeight == w600`。
- 0.5 天。

**B2 阅读宽度上限**
- `bubbles.dart` 5 处 `maxWidth: screen - 24`（`:649/:696/:799/:831/:985`）收成一个 `bubbleMaxWidth(ctx) = min(screen - 24, 720)`；宽度 ≥ 900 时 `ListView` 外层 `Center + ConstrainedBox(maxWidth: 760)`。
- 0.5 小时。

**B3 长消息与 skill 注入折叠**
- `UserMsg` 气泡：`text` 行数 > 8 → 显示前 8 行 + 底部渐隐 + 「展开全部（N 行）」InkWell（热区 44）；状态存气泡 `StatefulWidget`，不进 model。
- 含 `<skill …>…</skill>` 的消息：默认折成一行 chip「技能说明 · ui-ux-pro-max（点击展开）」。
- 决策卡提问（`AskCard`）不受影响。
- 验收：widget test 30 行消息默认显示 8 行 + 展开后全文。
- 1 天。

**B4 代码语法高亮**
- 评估 `re_highlight`（轻）优先、`highlight` 备选；只注册 js/ts/dart/python/bash/json/yaml/html/css/sql/go/rust/java/kotlin/swift/cpp/markdown；包体增量 ≤ 500KB。
- `CodeBlockView` 的 `SelectableText` 改 `SelectableText.rich` + spans；按 `code.hashCode` 缓存 spans（沿用 `_MemoMarkdown` 思路）；> 400 行不高亮。
- 1 天（含 spike）。

**B5 答案选词（spike 后决定）**
- 方案：`bubbles.dart:1462` 的 Transcript 外层包 `SelectionArea(contextMenuBuilder: …)`，菜单项 = 复制选中 / 全选 / 复制全文 / 再问一次。外层长按 sheet 退役。
- 风险：`MarkdownBody(selectable:false)` 与 `CodeBlockView` 里的 `SelectableText` 嵌套注册；spike 0.5 天验证无双重选区后再全量。
- 1 天。

**B6 过程可见性**
- 时间轴工具行（`_timeline` 行标题）：`prettyTool(name)` 后拼 `title`/`preview`（`models.dart:166/168` 已存），一行 `TextOverflow.ellipsis`，如「read · lib/main.dart」「bash · flutter test」。
- AppBar：`c.busy && !compact` 时在标题下显示「正在 {最新 ToolEvent.title}」（复用 `连接断开·重连中…` 那行的槽位），只在 `tool_begin` 变化时 setState，不跟 delta。
- 不改 strip 本身（遵守 `run-strip.md`）。
- 1 天。

**B7 strip 配色与状态语义**
- chip 色相拉开：☁ 请求 primary 青、🧠 思考 violet `#A78BFA`、🔧 工具 warn 琥珀、✕ 失败 danger、💬 回复 inkMuted 中性；深浅色各算一次与底色的 3:1。
- `_StatusDot` 包 `Semantics(label: 运行中/已连接/连接断开/未选择会话)` + `Tooltip`。
- 0.5 天。

**B8 字阶收敛**
- `tokens.dart`：`fsMicro` 11 → 12（信息性文字下限），装饰性（代码行号、徽章）改用 `fsMicroDecor = 10`；`fsLabel` 12.5 → 13；`fsBody` 14、`fsRead` 15 保留。
- 机械替换 + 390/412 宽两套截图回归；AppBar 标题 16 / 设置节标题 11→12。
- 1 天。

### 5.3 批次 C · 输入区、会话管理、设置

**C1 输入卡瘦身（165dp → ≈110dp）**
- 顶行：`[📁 工作区]` `[✦ 模型 · 思考等级]` … `(ctx 环)`；「历史」chip 移除，改为 **AppBar 标题点击**打开历史会话（标题右加 `expand_more` 16px 提示）。底行只留输入框 + 图片 + 发送（发送键内嵌输入行右侧，`RadialSendButton` 不变）。
- 「思」chip 并入模型 chip，弹层仍是现有模型/思考等级 sheet。
- skill 标签 / 排队 / 图片三行保持条件出现。
- 验收：空闲态输入卡 ≤ 112dp（widget test 量 `InputBar` 高度）；`toast` inset 随行数变化。
- 1.5 天。

**C2 发送键禁用态**
- `RadialSendButton.ready` 为 false 时 `onPressed: null` + `Semantics(enabled: false)`，长按菜单仍可用（终止/选项）。
- 0.5 小时。

**C3 会话列表成熟度**
- 搜索框（按标题过滤，客户端）、按日期分组（今天/昨天/本周/更早）、最后一句预览（`GET /api/sessions` 新增 `preview`，读 jsonl 末尾最近一条 message，限 60 字）、置顶（客户端 prefs）、长按菜单：重命名 / 置顶 / 删除（删除保留二次确认）。
- 「正式 / 临时」→「会话 (N) / 临时 · /tmp (N)」。
- 2 天。

**C4 工作区删除语义收敛**
- 三个动作收成两个：「从列表移除」（仅隐藏，可恢复，提供「显示已隐藏」入口）与「删除会话…」（确认框写明目录与会话数）。
- 1 天。

**C5 设置页流程**
- 「保存」改为底部固定条（`Scaffold.bottomNavigationBar`），仅 dirty 时出现；`onPopInvokedWithResult` 拦截未保存。
- 校验改字段 `errorText`（地址非空 + URL 格式；令牌非空），SnackBar 只用于「测试连接」结果。
- `_AssetListPage` 失败态加重试按钮；`ServerEditPage._test` 失败文案「无法连接：检查地址与令牌」+ 可展开原始错误。
- 1.5 天。

**C6 CwdPicker**
- 当前路径显示尾部两段（`…/learn/pibuddy`），完整路径第二行 fsMicro；底部「最近目录」chips（`ServerProfile.recentCwds`）；隐藏目录开关 `IconButton`。
- 1 天。

**C7 toast 统一入口**
- `util.dart toast(ctx, text, {error})`：收口全部 `ScaffoldMessenger.showSnackBar`；bottom inset = 输入卡基础高度 + 条件行 × 行高，替代 `main.dart:255` 写死的 124。
- 0.5 天。

**C8 新消息计数与阅读位置**
- `ChatController.lastSeenIndex`；`!stick && items.length - lastSeen > 0` 时 to-bottom FAB 显示角标「N」。
- 切换会话：记录每个会话最后可见 item 的 strip 锚点（复用 `RunStripAnchor`），回来时若不在底部先定位到锚点。
- 1 天。

**C9 决策卡细节**
- 倒计时只在点选项 / 自定义回答输入框时转手动，滚动不取消（`Listener.onPointerDown` 改到两处 `onTapDown`）。
- 问题文字包 `Semantics(liveRegion: true)`。
- 0.5 天。

**C10 排队 chip 可点 affordance**
- 排队 chip 右侧加 `close` 12px、tooltip「点按撤回到输入框」；文案「排队」→「等待上一条完成后发送」只在长按 tooltip 里解释。
- 0.5 天。

---

## 6. 验收标准（总）

- [ ] 长按用户气泡：中文工具栏，复制内容 / 编辑重发可用
- [ ] 浅色主题信息性文字全部 ≥ 4.5:1（脚本通过）；深色不退化
- [ ] 所有点击热区 ≥ 44dp（widget test 通过）
- [ ] 字体 1.4× 下无 RenderFlex overflow
- [ ] 系统减弱动态：打字机直出、无持续动画
- [ ] 手机软键盘回车换行（真机）
- [ ] 忙碌时 AppBar 显示当前工具一行
- [ ] 输入卡空闲态 ≤ 112dp
- [ ] `##/###` 层级可辨；行内代码不再青色；宽屏一行 ≤ 75 字
- [ ] 首轮运行中标题显示「新会话」，不出现 XML
- [ ] `flutter analyze` 0 error，`flutter test` 全绿，APK 增量 ≤ 600KB

## 7. 测试计划

新增 widget tests（`app/test/`）：

| 文件 | 覆盖 |
|---|---|
| `user_actions_test.dart` | A1 工具栏四项；A2 中文 |
| `tap_targets_test.dart` | A6 `_Chip`/排队 chip/删除钮 ≥44 |
| `reduce_motion_test.dart` | A8 Typewriter 直出、动画静止 |
| `text_scale_test.dart` | A9 1.4× 无 overflow |
| `sessions_sheet_test.dart` | A5 即时打开、骨架、失败重试 |
| `markdown_style_test.dart` | B1 h2 字重、行内 code 配色 |
| `long_message_fold_test.dart` | B3 折叠/展开 |
| `input_bar_layout_test.dart` | C1 高度、C2 禁用态 |

服务端：`server/test/lib.test.mjs` 增 `sanitizeTitle`（skill 标签、空、全符号、24 字截断）；`rename` 接口一例。
真机（`device-check.sh` 之后手动）：Gboard 换行、震动、减弱动态、字体 1.5×、浅色主题截图。

## 8. 后续迭代（本期不做，按价值排）

1. 真正的 regenerate（服务端分支到上一轮重跑，左右对比）。
2. 桌面双栏（左会话列表 + 右对话）与快捷键（Ctrl+K 搜索会话、Ctrl+/ 技能）。
3. 会话分页 / 虚拟化（`PROJECT_MEMORY` 已知未做）。
4. 空状态 prompt 随 cwd 生成（README / package.json 推断）。
5. 代码块折叠 + 语言标签常驻。

## 9. 风险

| 风险 | 应对 |
|---|---|
| `SelectionArea` 与 `CodeBlockView` 内 `SelectableText` 双重注册 | B5 先 spike，不通则只做 A1 的 toolbar 方案 |
| 高亮包体 | 限语言集；> 500KB 换 `re_highlight` 或只做 Dart/JS/Python/Bash |
| 热区扩大后相邻元素重叠 | 间距 ≥ 12，热区用 `Padding` 不改 pill；test 量 `getRect` 不相交 |
| 输入卡改布局影响 skill 面板定位与 toast inset | 同批做 C7；skill 面板已挂在输入卡上方不受影响 |
| 字阶全局替换视觉漂移 | 只动 11→12、12.5→13 两档；两套宽度截图对比 |
| 服务端 rename 写 `session_info` 与 pi CLI 兼容 | 复用 autoName 同一 `appendSessionInfo` 路径，CLI 可读 |
| 字体缩放上限 1.4 牺牲无障碍 | 配合 A6 热区与 B8 字阶，先保不崩；后续按页面放开 |
