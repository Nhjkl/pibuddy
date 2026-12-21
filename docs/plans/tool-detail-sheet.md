# 实施计划:工具行「查看详情」底单(命令 + 输出 + 一键复制)

状态:已完成 v1.2.174(功能提交 d57361f、b6e9adf;本文档提交见 git log 顶部)

> 入口 A 已被 tool-row-entry.md 的『行即入口』取代(v1.2.176 起)

目标:主聊天里一条命令跑完后,手机上能一眼看全**命令全文**和**输出全文**,并一键复制命令或输出(参考 Orca 手机端的命令详情底单,皮肤按 PiBuddy 自己的 token/组件来)。

现状:工具行点开是原地展开,命令块只露 3 行/200 字、结果块 8 行/500 字,各自全屏各看各的,没有"看全 + 复制整段"的入口。

拍板(2026-12-21,owner):入口用 **A**——点行仍是原地展开,展开区末尾加一行「查看详情 ›」打开底单。

不做(本期):
- 不改点行语义(点行直接弹底单的 B 方案否决:原地展开参与 `RunAnchor`/`stickHold`/折叠条筛选那套滚动锚定,v1.2.162–163 刚修稳;出错自动展开、结果缩略图也都在原地展开里)
- 不改服务端(命令 `toolPreview` 与结果 `text` 本来就不截断下发,`server/messages.mjs`;图片字节走 `/api/toolimg`)
- 子代理详情页(`child_detail.dart`)本期不接入底单(它复用同一套 `tlCmdBlock/tlResultBlock`,以后要接只是加一个入口)
- 不发版:`release.sh` 由 owner 跑

## 0. 约束(来自 CLAUDE.md)

- **不要重启 pibuddy 服务**;本计划纯客户端,验证只跑 analyze + 测试
- 单文件 ≤1000 行、单 build ≤120 行;lib 内字号/圆角/颜色只用 `T.*` 与 `context.palette`(`Palette`),不写 `Color(0x…)`、不写裸圆角
- 注释只写当前约束,不写变更史;变更史进 `PROJECT_MEMORY.md`
- 不新增依赖;状态用 `ChangeNotifier` + `ListenableBuilder`
- 小改验证口径:`flutter analyze --fatal-warnings --no-fatal-infos` 0 错 0 警 + 相关测试全绿
- **工作树当前有别人未提交的改动**(`app/lib/widgets/chat_app_bar.dart`、`app/lib/widgets/chat_screen.dart`、`app/test/quick_server_switch_test.dart`),提交时只 `git add` 本计划列出的文件,不要 `git add -A`
- Flutter:`export PATH=/home/sean/.local/share/mise/installs/flutter/3.50.1/bin:$PATH`

## 1. 现状与复用点

| 已有 | 位置 | 本计划怎么用 |
|---|---|---|
| 工具行渲染 `_tlTool`:`cmd = preview.isNotEmpty ? preview : title`;行头文本 `'$label · ${t.title}'`(title 空或等于 label 时只显 label);`if (t.open)` → 缩略图 Wrap → `tlCmdBlock` → `tlResultBlock` | `app/lib/widgets/bubbles_media.dart:7-87` | 展开区末尾加入口行;行头文本与 cmd 抽成两个 helper 两处共用 |
| `tlCmdBlock` / `tlResultBlock` = `CodeBlockView`(横滚 + 自带复制/全屏小图标) | `app/lib/widgets/timeline_skeleton.dart` | 不动;底单里**不用**它(要自动换行看全、且不要重复的复制小图标) |
| `showSheet(context, maxH:, builder:)`:可滚动 + 拖把 + `T.barrier` 遮罩 + 限高 | `app/lib/widgets/dialogs.dart:14` | 底单外壳,`maxH: 0.85` |
| skill 详情底单:头行(标题 `fsBody` w700 + 小字副行 + `close_rounded 20` 关闭钮)、`_caption` 小标题(`fsMicro` w600 letterSpacing 0.8 `onSurfaceVariant`)、代码底盒(`palette.codeBg` + `T.rInner` + 等宽 `SelectableText`) | `app/lib/widgets/skill_detail_sheet.dart` | 底单视觉照它 |
| 代码块复制反馈:图标 `content_copy_rounded` → 勾 `check_rounded`(`palette.success`),`AnimatedSwitcher(T.durFast)`,1200ms 计时复位,不弹 toast | `app/lib/widgets/code_block.dart` `_copyBtn` / `_copy` | 底部两个复制按钮同一套反馈 |
| `_DurEntry` 入口行样式:Tooltip + Semantics(button) + `InkWell(T.rTiny)` + 最小热区 44×32 + 文字 + `chevron_right 16 onSurfaceVariant` | `app/lib/widgets/run_sheet.dart:546` | 「查看详情 ›」入口行照它 |
| `RemoteImage(c.api, '${c.sessionId}/${t.id}/$i', toolImg: true, onTap: () => _openGallery(...))`;`_openGallery`/`_toolImage` 是 bubbles 库私有 | `app/lib/widgets/bubbles_media.dart:56-64` | 缩略图由调用方构建,底单只收一个 `imageBuilder` |
| `ToolItem { title, name, preview, result, imgs, isError, running, open }` | `app/lib/models_chat.dart` | 底单直接吃 `ToolItem` |
| 技能详情字数上限 `DETAIL_MAX_CHARS = 20_000` | `server/skills.mjs:20` | 底单显示截断阈值对齐它 |
| 测试模板:`initTestEnv()`/`resetTestEnv`;`TranscriptView(c)` 挂载;点行头 `find.text('bash · 列目录')` | `app/test/run_filter_test.dart`、`app/test/support/fake_server.dart` | 入口行测试照它 |
| 代码块测试:`find.byTooltip('复制')`、`find.byIcon(Icons.check_rounded)` | `app/test/code_block_test.dart` | 复制反馈断言照它 |

## 2. 设计

```
──────────── 拖把(showSheet) ────────────
bash · 列目录                              ✕   ← 标题 = 行头文本;关闭钮 tooltip「关闭」
完成                                          ← 完成 / 出错(cs.error) / 运行中…
命令                                          ← 小标题
┌ codeBg · rInner · 等宽 · 自动换行 · 可选中 ┐
│ ls -la --color=always \                   │
│   | head -50                              │
└───────────────────────────────────────────┘
输出
┌ 同上;出错时正文 cs.error ┐
│ total 128 …                               │   ← 有结果图时先排列缩略图
└───────────────────────────────────────────┘
只显示前 20000 字 · 复制输出为全文              ← 仅超长时出现
───────────────────────────────────────────
[⧉ 复制命令]              [⧉ 复制输出]        ← 底部固定;点后图标变勾 1.2s;复制的是全文
```

- **入口**:仅当 `t.open && (cmd.isNotEmpty || t.result.isNotEmpty || t.imgs > 0)` 时,在展开区最后一个块下 2px 处显示「查看详情 ›」
- **数据是活的**:底单传 `ChatController` 做 `ListenableBuilder`,工具还在跑时打开,输出到了自动出现、「复制输出」从置灰变可用
- **显示截断、复制全文**:命令/输出各按 20 000 字(字素簇)截断显示,脚注写明;两个复制按钮永远写完整原文
- **空输出**:`output.trim().isEmpty` 时输出盒位置显示提示——运行中「运行中,暂无输出」,否则「无输出」;「复制输出」置灰。命令为空同理:不显示「命令」段,「复制命令」置灰
- **图片**:`tool.imgs` 张缩略图排在输出盒上方,与原地展开同款 `RemoteImage`,点开走原地展开同一个 `_openGallery`

## 3. 接口

### 3.1 新文件 `app/lib/widgets/tool_detail_sheet.dart`

```dart
/// 命令/输出显示截断阈值(字素簇),对齐 server DETAIL_MAX_CHARS;复制不受它影响
const int kToolDetailMaxChars = 20_000;

/// 工具行行头文本:title 空或等于工具名时只显工具名。bubbles_media 的 tlToolHead 与底单标题共用
String toolHeadText(ToolItem t, String label) =>
    (t.title.isNotEmpty && t.title != label) ? '$label · ${t.title}' : label;

/// 工具的完整命令/参数:preview 优先,退到单行 title;都没有 = ''
String toolCommand(ToolItem t) => t.preview.isNotEmpty ? t.preview : t.title;

/// 打开工具详情底单。
/// [listenable] 传 ChatController:工具仍在跑时输出到了自动刷新(传 null = 快照)。
/// [imageBuilder] 按下标构建结果图缩略图(onTap 由调用方接到 _openGallery);null = 无图。
Future<void> showToolDetailSheet(
  BuildContext context, {
  required ToolItem tool,
  required String label,
  Listenable? listenable,
  Widget Function(int i)? imageBuilder,
});

/// 展开区末尾的入口行「查看详情 ›」,样式同 run_sheet 的 _DurEntry(最小热区 44×32)
class ToolDetailEntry extends StatelessWidget {
  const ToolDetailEntry({super.key, required this.onTap});
  final VoidCallback onTap;
}
```

内部(私有,同文件):
- `_ToolDetailSheet extends StatefulWidget`:`tool` / `label` / `imageBuilder`;`showSheet(context, maxH: 0.85, builder: (_) => ListenableBuilder(listenable: listenable, builder: (_, _) => _ToolDetailSheet(...)))`。结构 = `Padding(bottom: viewInsets.bottom)` → `ConstrainedBox(maxHeight: 屏高×0.85)` → `Column(min)`[`Flexible(ListView(padding: LTRB(20, 0, 20, 16)))`,`Divider(height: 1)`,`SafeArea(top: false, Row[Expanded(_CopyBtn 复制命令), Expanded(_CopyBtn 复制输出)])`]。build 超 120 行就拆 `_header / _section / _actions`。
  - 头行:`toolHeadText(tool, label)`(`T.fsBody` w700)+ 状态副行(`T.fsMicro` `onSurfaceVariant`;`running ? '运行中…'` : `isError ? '出错'`(cs.error): `'完成'`)+ `IconButton(tooltip: '关闭', Icons.close_rounded, 20)`
  - 「命令」段:`toolCommand(tool).isEmpty` 则整段不显示;否则 `_caption('命令')` + `_CodeBox(text, copyLabel: '命令')`
  - 「输出」段:`_caption('输出')`;有图先 `Wrap(spacing 6, runSpacing 6)` 排 `[for i < tool.imgs imageBuilder!(i)]`;`tool.result.trim().isEmpty` → 提示行(`T.fsMicro` `onSurfaceVariant`),否则 `_CodeBox(tool.result, color: isError ? cs.error : null, copyLabel: '输出')`
- `_CodeBox(StatelessWidget {text, color, copyLabel})`:`Container(width: ∞, padding: 12, color: context.palette.codeBg, radius: T.rInner)`,内为 `SelectableText(显示文本, style: fsMicro h1.5 'monospace' color ?? cs.onSurface)`;`text.characters.length > kToolDetailMaxChars` 时只显示 `text.characters.take(kToolDetailMaxChars)` 并在盒下加脚注行 `'只显示前 $kToolDetailMaxChars 字 · 复制$copyLabel为全文'`(`T.fsMicro` `onSurfaceVariant`)
- `_CopyBtn(StatefulWidget {key, text, label, enabled})`:`TextButton.icon`,图标 `AnimatedSwitcher(T.durFast)` 里 `_copied ? Icons.check_rounded(palette.success) : Icons.content_copy_rounded`,`onPressed: enabled ? _copy : null`;`_copy` = `Clipboard.setData(text)` → `setState(_copied = true)` → `Timer(1200ms)` 复位;`dispose` 取消计时器。按钮 key:`Key('copy-cmd')` / `Key('copy-out')`

### 3.2 改 `app/lib/widgets/bubbles.dart`(只加一行 import)

`import 'tool_detail_sheet.dart';`(parts 不能自带 import)

### 3.3 改 `app/lib/widgets/bubbles_media.dart` `_tlTool`(现 7–87 行)

- `final cmd = toolCommand(t);`;行头 `text: toolHeadText(t, label)`
- `if (t.open) ...[ ...现有三块..., ]` 末尾追加:
  ```dart
  if (cmd.isNotEmpty || t.result.isNotEmpty || t.imgs > 0)
    Padding(
      padding: const EdgeInsets.only(top: 2),
      child: ToolDetailEntry(
        onTap: () => showToolDetailSheet(
          context,
          tool: t,
          label: label,
          listenable: c,
          imageBuilder: (i) => RemoteImage(
            c.api, '${c.sessionId}/${t.id}/$i',
            toolImg: true,
            onTap: () => _openGallery(context, c, _toolImage(c, t, i)),
          ),
        ),
      ),
    ),
  ```

## 4. 测试

剪贴板桩(两个测试文件共用写法,放在各文件顶部 helper):
```dart
final clips = <String>[];
tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
  if (call.method == 'Clipboard.setData') clips.add((call.arguments as Map)['text'] as String);
  return null;
});
addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
```

### 4.1 新 `app/test/tool_detail_sheet_test.dart`(`setUp(initTestEnv)`,每条用例结束前 `pump(Duration(milliseconds: 1300))` 让勾号计时器走完再卸载)

| 用例名 | 断言 |
|---|---|
| 底单显示命令 / 输出全文,复制命令、复制输出写全文到剪贴板 | `command = 'echo ' + 'x' * 300 + ' --tail-end'`,`output = 'line1\nline2 --out-end'`;点开后在 `find.byType(BottomSheet)` 下:`find.text('bash · 列目录')`、`find.text('完成')`、`find.text('命令')`、`find.text('输出')`、`find.textContaining('--tail-end')`、`find.textContaining('--out-end')` 各 1;`images: [SizedBox(key: Key('img0'))]` → `find.byKey(Key('img0'))` 1;点 `Key('copy-cmd')` → `clips.last == command` 且 `find.byIcon(Icons.check_rounded)` 1;点 `Key('copy-out')` → `clips.last == output` 且勾 2 |
| 工具还在跑:输出到了自动出现,复制输出由置灰变可用 | `ToolItem..running = true`,listenable 传 `ChatController()`;开底单 → `find.text('运行中…')`、`find.text('运行中,暂无输出')`,`tester.widget<ButtonStyleButton>(find.byKey(Key('copy-out'))).onPressed == null`;`tool..result = 'done'..running = false; c.notifyListeners();` → `pump()` → `find.textContaining('done')` 1、`find.text('完成')` 1、`onPressed != null` |
| 出错:状态「出错」,输出正文用 cs.error 色 | `isError = true` → `find.text('出错')` 1;输出盒 `SelectableText.style.color == Theme.of(ctx).colorScheme.error`(在 BottomSheet 下按 `w is SelectableText && (w.data ?? '').contains(...)` 取) |
| 命令为空、只有输出:不显示「命令」段,复制命令置灰 | `preview = ''`, `title = ''`,`result = 'r'` → `find.text('命令')` 0;`copy-cmd` 的 `onPressed == null`;`copy-out` 可用 |
| 超长命令 / 输出:只显示前 20000 字并提示,复制的是全文 | `command = 'a' * 25_000`,`output = 'b' * 25_000` → `find.text('只显示前 20000 字 · 复制命令为全文')` 1、`find.text('只显示前 20000 字 · 复制输出为全文')` 1;点两个按钮 → `clips` 最后两条长度都是 25 000 |
| 空白输出当空处理 | `result = '  \n'`,`running = false` → `find.text('无输出')` 1,`copy-out` 置灰 |
| 关闭底单后勾号计时器不泄漏 | 点 `Key('copy-cmd')` 后立刻 `find.byTooltip('关闭')` 点掉 → `pump(Duration(milliseconds: 1300))` 无 "Timer still pending" |

### 4.2 新 `app/test/tool_detail_entry_test.dart`(照 `run_filter_test.dart` 的 `buildItems` / `pump` 写法:`MaterialApp(home: Scaffold(body: ListenableBuilder(listenable: c, builder: (_, _) => TranscriptView(c))))`,`setUp(initTestEnv)`)

| 用例名 | 断言 |
|---|---|
| 工具行展开后出现「查看详情」,点开底单显示命令与输出 | `ToolItem(id: 'b1', name: 'bash', title: '列目录')..running = false..preview = 'ls -la'..result = 'ok'`,收起态 `find.text('查看详情')` 0;点 `find.text('bash · 列目录')` → `find.text('查看详情')` 1;点它 → `pumpAndSettle` → BottomSheet 下 `find.text('命令')` 1、`find.text('输出')` 1、`find.textContaining('ls -la')` 1 |
| 无命令无结果无图:展开后不出现入口 | `ToolItem(id: 'e1', name: '', title: '')..running = false`,点行头(文本 = `prettyTool('e1')`)→ `find.text('查看详情')` 0 |
| 出错工具自动展开时入口也在 | `ToolItem(id: 'f1', name: 'rg', title: '搜')..running = false..isError = true..result = 'boom'`,手动 `..open = true` → `find.text('查看详情')` 1 |

### 4.3 验证命令

```bash
cd ~/.local/learn/pibuddy/app
export PATH=/home/sean/.local/share/mise/installs/flutter/3.50.1/bin:$PATH
flutter analyze --fatal-warnings --no-fatal-infos          # 期望 0 error 0 warning
flutter test test/tool_detail_sheet_test.dart test/tool_detail_entry_test.dart \
             test/run_filter_test.dart test/code_block_test.dart test/child_detail_timeline_test.dart
```

**done 的口径**:analyze 0 错 0 警;上面 5 个测试文件全绿;`git log` 有下面 3 个提交;`git status` 里那 3 个别人的文件仍是未提交状态。

## 5. 任务拆解(每步可勾)

### 任务 1:底单组件 `tool_detail_sheet.dart`

**Files:** Create `app/lib/widgets/tool_detail_sheet.dart`;Test `app/test/tool_detail_sheet_test.dart`
**Produces:** §3.1 的全部公开符号(签名照抄)

- [x] 写 §4.1 七条用例(先只写用例名 + 断言,文件顶部放剪贴板桩 helper)
- [x] `flutter test test/tool_detail_sheet_test.dart` → 全部 FAIL(符号不存在)
- [x] 按 §3.1 实现:常量、两个 helper、`showToolDetailSheet`、`ToolDetailEntry`、`_ToolDetailSheet`、`_CodeBox`、`_CopyBtn`;lib 内只用 `T.*` / `context.palette`;注释只写当前约束
- [x] `flutter test test/tool_detail_sheet_test.dart` → PASS;`flutter analyze` 0 错 0 警
- [x] 提交:`git add app/lib/widgets/tool_detail_sheet.dart app/test/tool_detail_sheet_test.dart && git commit -m 'feat(app): 工具详情底单 tool_detail_sheet:命令/输出全文、复制命令/复制输出、运行中跟随刷新'`

### 任务 2:入口行接线 `bubbles.dart` + `bubbles_media.dart`

**Files:** Modify `app/lib/widgets/bubbles.dart`(import)、`app/lib/widgets/bubbles_media.dart`(§3.3);Test `app/test/tool_detail_entry_test.dart`
**Consumes:** 任务 1 的 `showToolDetailSheet` / `ToolDetailEntry` / `toolHeadText` / `toolCommand`

- [x] 写 §4.2 三条用例
- [x] `flutter test test/tool_detail_entry_test.dart` → FAIL
- [x] 按 §3.2 / §3.3 改两处:`_tlTool` 的 `cmd` 与行头 `text` 改用 helper,展开区末尾加 `ToolDetailEntry`;原地展开的三块(缩略图、命令块、结果块)一行不动
- [x] `flutter test test/tool_detail_entry_test.dart test/run_filter_test.dart test/child_detail_timeline_test.dart test/code_block_test.dart` → PASS;`flutter analyze` 0 错 0 警
- [x] 提交:`git add app/lib/widgets/bubbles.dart app/lib/widgets/bubbles_media.dart app/test/tool_detail_entry_test.dart && git commit -m 'feat(app): 工具行展开区加「查看详情」入口,打开详情底单'`

### 任务 3:收尾

- [x] `PROJECT_MEMORY.md`「核心机制」加一条:工具详情底单(入口 A、显示 20000 字截断/复制全文、listenable 跟随刷新、子代理详情页未接入)
- [x] 本文件顶部加一行「状态:已完成 vX.Y.Z(提交 <hash>)」
- [x] 提交:`git add PROJECT_MEMORY.md docs/plans/tool-detail-sheet.md && git commit -m 'docs: PROJECT_MEMORY 记工具详情底单约定;计划文档标记完成'`
- [x] 在 Orca item 上回报:提交 hash、测试结果一行、有没有偏离计划的地方

## 6. 取舍记录

- **A vs B vs C**:A 不碰滚动锚定逻辑、保留出错自动展开和行内缩略图,改动最小;B 最像参考但要重做原地展开的全部行为;C(把代码块的 ⤢ 改成开底单)改了已有按钮含义且入口更隐蔽
- **标题用行头文本,不用「运行了 …」**:非 bash 工具(read/write/web)接「运行了」读起来别扭;与行头一致也更好对应"我点的是哪条"。这点与 Home Chat 里最初说的略有出入,汇报时已说明
- **底单用换行 `SelectableText` 而非 `CodeBlockView`**:要一眼看全(横滚看不到行尾)、不要每段再放一个复制小图标(底部已有按钮)
- **复制反馈只变勾不弹 toast**:与代码块复制一致,避免双重反馈
- **20 000 字显示截断**:对齐 `DETAIL_MAX_CHARS`;超出部分复制仍是全文,所以不丢信息
- **活数据(`listenable`)**:多 10 行换"工具还在跑时打开底单,输出到了自动出现";否则用户会报"底单不刷新"

## 7. Review Focus(规格没写、但真人用起来最可能踩的)

1. 超长命令(多行脚本 >20000 字)——命令盒与输出盒同一套截断 + 脚注(§4.1 用例 5)
2. 工具还在跑时打开——输出到了自动出现、按钮解锁(§4.1 用例 2)
3. 没有命令只有结果 / 只有空白——命令段隐藏、输出当空处理、对应按钮置灰(§4.1 用例 4、6)
4. 关底单后勾号计时器——dispose 取消,不留 pending timer(§4.1 用例 7)
5. 入口出现的条件——无命令无结果无图不出现;出错自动展开时也出现(§4.2 用例 2、3)
