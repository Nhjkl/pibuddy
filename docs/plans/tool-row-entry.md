# 实施计划:工具行「行即入口」(点行开详情底单,行头带目标 + 输出规模)

状态:已完成(提交 6d1b27a、69590a5;本文档提交见 git log 顶部;发版 v1.2.176 由 owner 跑 release.sh)

目标:主时间轴的工具行不再行内展开命令块/结果块/缩略图,点整行直接开详情底单(tool_detail_sheet);行头稳定显示「工具名 · 目标」,行尾显示输出规模提示。

不做(本期):
- 子代理详情页(ChildDetailPage)里工具行的行内展开不动——那页的目的就是逐行看输出
- 不显示耗时(ToolItem 没记起止时间,要服务端加字段,另开)
- 不发版(release.sh 由 owner 决定)

背景:owner 2026-12-21 看过 v1.2.175 后拍板「方案 A · 行即入口」(对比方案 B 轻展开:两级操作仍在、每行仍有两块内容)。另发现历史记录重新加载的工具行只有「bash」没有摘要——服务端下发 toolCalls 只给 id/name/preview 不给 title(`server/messages.mjs:38` `toolCallInfo`),客户端 `_toolsFromMsg` 也不补(`app/lib/transcript.dart:416`);实时行(`chat_events.dart:111` → `onToolBegin`)是带 title 的。本期一起修。

## 0. 约束(来自 CLAUDE.md)

- lib 内字号/圆角/颜色只用 `T.*` 与 `context.palette`;单文件 ≤1000 行,单 build ≤120 行;注释只写当前约束,不写变更史
- 小改流程:`flutter analyze --fatal-warnings --no-fatal-infos` + 相关测试;不重启 pibuddy 服务
- 服务端改动跑 `cd server && npm test`(node --test)
- Flutter 在 `/home/sean/.local/share/mise/installs/flutter/3.50.1/bin`,先 export PATH

## 1. 现状与复用点

| 已有 | 位置 | 用法 |
|---|---|---|
| `showToolDetailSheet(context, {tool, label, listenable, imageBuilder})` | `app/lib/widgets/tool_detail_sheet.dart:23` | 直接复用,一行不改 |
| `toolHeadText(t, label)` / `toolCommand(t)` | `tool_detail_sheet.dart:14,18` | `toolHeadText` 本期改规则(§3.2);`toolCommand` 不动 |
| `tlToolHead(context, {text, isError, trailing, badge, required open, onTap, chevron, tag})` | `app/lib/widgets/timeline_skeleton.dart:182` | 加 `hint`、`navigate` 两个可选参数(§3.2) |
| `_tlTool(context, t, {tag})` | `app/lib/widgets/bubbles_media.dart:7` | 整个重写为单个行头(§3.3) |
| `toolTitle(tc)` | `server/messages.mjs:175` | 服务端已算好,bash 取命令首行 ≤80、read/write 取 `name: path`、rg 取 `name: pattern` |
| `ToolDetailEntry`「查看详情 ›」 | `tool_detail_sheet.dart:54` | 删(行即入口) |
| `toggleTool(t)` / `ToolItem.open` | `app/lib/chat_commands.dart:736`、`app/lib/models_chat.dart:224` | 删(行内展开没了,`open` 不再有读者) |

## 2. 设计

行形态(主时间轴,含「收起中间过程」展开后的时间轴):

```
[⌨] bash · git diff app/lib/widgets/chat_app_b…     86 行  ✓ ›
[📄] read · lib/pages/login.dart                      3 行  ✓ ›
[📷] screenshot · 截图                                  2 图  ✓ ›
[⌨] bash · npm test                                   出错   ✕ ›     ← 整行红字
[⌨] bash · sleep 30                                          ◌ ›     ← 在跑:转圈,无规模提示
```

- 点整行 → 底单;行内不再有 `CodeBlockView`、缩略图、「查看详情」
- 无命令、无结果、无图、title 也空(理论上只有空壳工具)→ 不可点、无箭头
- 出错:整行红字 + ✕(现有 `_StatusTrailing(failed:)`),**不**自动开底单(一跑里错几个就弹几个);红字输出在底单里看
- 图片徽标 `📷N`:只要 `imgs > 0` 就显(原来收起才显);缩略图只在底单里
- 箭头改 `Icons.chevron_right`(进详情的语义,与「子代理 · coder ›」行一致),不再是展开/收起
- 行头文本规则(`toolHeadText`):
  1. title 非空 → `label · title`;title 以 `label: ` 开头时去掉前缀(`read · lib/a.dart`,不是 `read · read: lib/a.dart`)
  2. title 空 → 退到 preview 首行(trim;preview 以 `{` 开头的 JSON 参数不退,太难读);都没有只显 `label`
- 规模提示(`toolResultHint`,只在 `!running` 时算):结果 ≥2 行显「N 行」(末尾空行不计);单行 >200 字显「N 字」(≥1000 显「x.xk 字」,一位小数);其余不显。样式:`T.fsMicroDecor`、`cs.onSurfaceVariant`,放在状态尾件左侧,与徽标同样隔 6

## 3. 接口

### 3.1 服务端 `server/messages.mjs`(1 行)

```js
function toolCallInfo(tc) {
  return { id: tc.id, name: tc.name, title: toolTitle(tc), preview: toolPreview(tc) };
}
```
`toolTitle` 是文件内 function 声明,提升可用。simplify 缓存按消息对象同一性复用,加键不影响。`server/test/contract_snapshot.json` 没有 toolCalls 形状快照(已核),不用重生成。

### 3.2 `app/lib/widgets/tool_detail_sheet.dart`

- 改 `String toolHeadText(ToolItem t, String label)`:规则见 §2
- 新增 `String toolResultHint(ToolItem t)`:规则见 §2;字数用 `result.runes.length`
- 删 `class ToolDetailEntry`(53–97 行)

### 3.3 `app/lib/widgets/timeline_skeleton.dart` `tlToolHead`

签名改为:`Widget tlToolHead(BuildContext context, {required String text, required bool isError, required Widget trailing, Widget? hint, Widget? badge, bool open = false, VoidCallback? onTap, bool chevron = true, bool navigate = false, Widget? tag})`
- `hint` 放在 `trailing` 左侧,前后各 `SizedBox(width: 6)`;为 null 不占位
- `navigate == true` 时箭头固定 `Icons.chevron_right`(size 16),忽略 `open`;子代理详情页照旧传 `open`,行为不变

### 3.4 `app/lib/widgets/bubbles_media.dart` `_tlTool`(整个替换 7–97 行)

```dart
Widget _tlTool(BuildContext context, ToolItem t, {Widget? tag}) {
  if (t.children.isNotEmpty) return _childRow(context, t, tag: tag);
  final label = prettyTool(t.name.isNotEmpty ? t.name : t.id);
  final hasDetail = t.title.isNotEmpty || t.preview.isNotEmpty || t.result.isNotEmpty || t.imgs > 0;
  final hint = t.running ? '' : toolResultHint(t);
  return tlToolHead(
    context,
    text: toolHeadText(t, label),
    isError: t.isError,
    trailing: _StatusTrailing(running: t.running, failed: t.isError),
    hint: hint.isEmpty ? null : Text(hint, style: TextStyle(fontSize: T.fsMicroDecor, color: Theme.of(context).colorScheme.onSurfaceVariant)),
    badge: t.imgs > 0 ? /* 原 📷N 徽标 Row 原样搬过来 */ null,
    navigate: hasDetail,
    onTap: hasDetail ? () => showToolDetailSheet(
      context, tool: t, label: label, listenable: c,
      imageBuilder: (i) => RemoteImage(c.api, '${c.sessionId}/${t.id}/$i', toolImg: true,
        key: ValueKey('sheet/${t.id}/$i'), onTap: () => _openGallery(context, c, _toolImage(c, t, i))),
    ) : null,
    tag: tag,
  );
}
```
`tlCmdBlock` / `tlResultBlock` 仍被子代理详情页用,别删。

### 3.5 删行内展开状态(5 处)

- `app/lib/models_chat.dart:224` 删 `bool open = false;`
- `app/lib/transcript.dart:459` 删 `..open = m['isError'] == true; // 失败不折叠…` 这一行
- `app/lib/chat_commands.dart:736-739` 删 `toggleTool`
- `app/lib/widgets/bubbles.dart:149` 指纹里删 `t.open,`
- `app/lib/transcript.dart:422` `_toolsFromMsg` 的 `ToolItem(...)` 加 `title: (c['title'] ?? '') as String`

## 4. 测试

### 4.1 服务端 `server/test/lib.test.mjs` 加一条

```js
test("simplifyMessage: toolCalls 带 title(与 toolTitle 同规则),preview 仍完整", () => {
  const out = simplifyMessage({ role: "assistant", content: [
    { type: "toolCall", id: "c1", name: "bash", arguments: { command: "git diff a.py\n| head" } },
    { type: "toolCall", id: "c2", name: "read", arguments: { path: "lib/a.dart" } },
  ] });
  assert.deepStrictEqual(out.toolCalls, [
    { id: "c1", name: "bash", title: "git diff a.py", preview: "git diff a.py\n| head" },
    { id: "c2", name: "read", title: "read: lib/a.dart", preview: JSON.stringify({ path: "lib/a.dart" }) },
  ]);
});
```

### 4.2 新 `app/test/tool_row_test.dart`(替代并删除 `app/test/tool_detail_entry_test.dart`)

照 `run_filter_test.dart` 的 `buildItems` / `pump` 写法(`MaterialApp(home: Scaffold(body: ListenableBuilder(listenable: c, builder: (_, _) => TranscriptView(c))))`),`setUp(initTestEnv)`、`tearDown(resetTestEnv)`;`tapRow(label)` = 点 `find.ancestor(of: find.text(label), matching: find.byType(InkWell)).first`。

1. `行头带目标:title 非空显「bash · <title>」` — `ToolItem(id: 'b1', name: 'bash', title: 'git diff app.dart', preview: 'git diff app.dart')..running = false` → `find.text('bash · git diff app.dart')` findsOneWidget
2. `title 空时退到 preview 首行;JSON preview 不退` — a) title '' preview 'ls -la\n--color' → `find.text('bash · ls -la')`;b) title '' preview '{"path":"a.dart"}' → `find.text('read')` findsOneWidget(只有工具名)
3. `title 以「工具名: 」开头时去重` — name 'read', title 'read: lib/a.dart' → `find.text('read · lib/a.dart')`
4. `点行开底单,行内没有代码块、缩略图和「查看详情」` — 工具 preview 'ls'、result 'a\nb'、imgs 1;pump 后 `find.byType(CodeBlockView)` findsNothing、`find.byType(RemoteImage)` findsNothing、`find.text('查看详情')` findsNothing;`tapRow('bash · ls')` + `pumpAndSettle` → `find.byType(BottomSheet)` findsOneWidget
5. `规模提示:≥2 行显「N 行」` — result 'a\nb\nc\n'(末尾空行) → `find.text('3 行')` findsOneWidget;result 'x' → `find.text('1 行')` findsNothing
6. `规模提示:单行超 200 字显字数,≥1000 显 k` — result 'x' * 1500 → `find.text('1.5k 字')`;result 'y' * 300 → `find.text('300 字')`
7. `在跑:无规模提示,有转圈,点行仍开底单` — running true、preview 'sleep' → `find.textContaining(' 行')` findsNothing;`tapRow('bash · sleep')` → BottomSheet findsOneWidget
8. `出错:整行红字 + ✕,不自动开底单` — isError true、running false、result 'boom' → pump 后 BottomSheet findsNothing;`tester.widget<Text>(find.text('bash · x')).style!.color == Theme.of(ctx).colorScheme.error`(取 `find.ancestor(of: find.text('bash · x'), matching: find.byType(Material)).first` 的 context);`find.byIcon(Icons.close)` findsOneWidget
9. `无 title/preview/result/imgs:不可点、无箭头` — `ToolItem(id: 'e', name: 'bash')..running = false` → `find.byIcon(Icons.chevron_right)` findsNothing;tapRow('bash') 后 BottomSheet findsNothing
10. `图片徽标只要 imgs>0 就显` — imgs 2 → `find.byIcon(Icons.photo_outlined)` findsOneWidget、`find.text('2')` findsOneWidget

### 4.3 改既有用例

- `app/test/run_filter_test.dart` T11「轮次胶囊在状态图标左侧、不占行宽:展开后代码块不被挤窄」:保留 tagRect/checkRect 断言;删掉「点行展开 → b1.open → CodeBlockView 右缘」段,改为 `tapRow('bash · 列目录')` + `pumpAndSettle` → `find.byType(BottomSheet)` findsOneWidget。用例名改「…:点行开底单」
- `app/test/remote_image_test.dart`「…工具行在展开时间轴里」(约 185–211 行):去掉 `..open = true`;期望改为先 `find.byType(RemoteImage)` findsNothing,`tapRow('screenshot · 截图')` + `pumpAndSettle` 后 findsNWidgets(2)、`api.toolCalls == ['s1/t9/0', 's1/t9/1']`
- `app/test/remote_image_test.dart`「图片徽标:工具行收起时行尾显示 📷N,点开变图本身且徽标消失」:改名「图片徽标:行尾显示 📷N,点行开底单缩略图在底单里」;断言改为徽标在开底单前后都在(`photo_outlined` 与 `'1'` 各 findsOneWidget),开底单后 `find.byType(RemoteImage)` findsOneWidget 且 `api.toolCalls == ['s1/t1/0']`
- `app/test/image_gallery_test.dart` `fourImages` 用例:去掉 `..open = true`;`RawImage` 计数与点击改为先 `tapRow('screenshot · 截图')` + `pumpAndSettle` 再数(2 用户图 + 2 工具图 = 4),后续 `RawImage.at(1)` / `.at(2)` 的点击顺序不变
- 删除 `app/test/tool_detail_entry_test.dart`

### 4.4 验证命令

```bash
cd ~/.local/learn/pibuddy/server && npm test
cd ~/.local/learn/pibuddy/app && flutter analyze --fatal-warnings --no-fatal-infos
flutter test test/tool_row_test.dart test/tool_detail_sheet_test.dart test/run_filter_test.dart test/remote_image_test.dart test/image_gallery_test.dart test/child_detail_timeline_test.dart test/code_block_test.dart
```
预期:analyze 0 错 0 警;以上测试全绿。

## 5. 任务拆解(每步可勾)

### 任务 1:服务端 toolCalls 带 title
- [x] 写 §4.1 用例 → `cd server && npm test` → FAIL(title undefined)
- [x] 按 §3.1 改 `toolCallInfo` → `npm test` → PASS
- [x] 提交:`git add server/messages.mjs server/test/lib.test.mjs && git commit -m 'feat(server): 历史消息的 toolCalls 带 title,工具行折叠态就能看到目标'`

### 任务 2:客户端行即入口
- [x] 写 §4.2 十条用例 → `flutter test test/tool_row_test.dart` → FAIL
- [x] 按 §3.2 / §3.3 改 `tool_detail_sheet.dart`、`timeline_skeleton.dart`
- [x] 按 §3.4 重写 `_tlTool`,按 §3.5 删 `open`/`toggleTool`/`ToolDetailEntry`、`_toolsFromMsg` 读 title
- [x] 按 §4.3 改 `run_filter_test` / `remote_image_test` / `image_gallery_test`,删 `tool_detail_entry_test.dart`
- [x] §4.4 两条命令 → 全绿、0 错 0 警
- [x] 提交:`git add app/lib app/test && git commit -m 'feat(app): 工具行即入口:点行开详情底单,行头带目标与输出规模,不再行内展开'`(提交前 `git status` 确认没有别人的文件混入)

### 任务 3:收尾
- [x] `PROJECT_MEMORY.md`:把「工具详情底单(入口 A、…、子代理详情页未接入)」那条改成行即入口的描述(行头规则、规模提示规则、title 来源 = 服务端 toolCallInfo + 客户端 preview 首行回退、子代理详情页仍行内展开)
- [x] `docs/plans/tool-detail-sheet.md` 顶部加一行:「入口 A 已被 tool-row-entry.md 的『行即入口』取代(v1.2.176 起)」;本文件顶部写「状态:已完成 vX.Y.Z(提交见 git log 顶部)」
- [x] 提交:`git add PROJECT_MEMORY.md docs/plans/tool-detail-sheet.md docs/plans/tool-row-entry.md && git commit -m 'docs: 工具行即入口约定记入 PROJECT_MEMORY;计划文档标记完成'`

## 6. 取舍记录

- **A 行即入口 vs B 轻展开**:owner 选 A。A 的代价是不点开看不到任何输出内容,用「N 行 / N 字」规模提示补;换来时间轴里没有嵌套滚动的代码块、每行少两个带语法高亮缓存的 widget、和子代理行同一套「点行进详情」
- **title 从哪来**:服务端 `toolCallInfo` 补 `toolTitle(tc)` 是源头(旧历史也能算,因为 blocks 里存着完整 arguments);客户端再加 preview 首行回退是因为手机端服务端可能还没同步到新版,旧服务端下 bash 行至少有首行可看
- **`read · read: lib/a.dart` 去重**:服务端 title 规则是 `name: path`,和行头的工具名重复,客户端去掉前缀比重写服务端规则稳
- **删 `open` / `toggleTool`**:主时间轴不再读 `open`,子代理详情页用的是自己的 `_open` 集合;留着是死状态,顺带删干净(5 处 + 3 个测试引用)
- **出错不自动开底单**:原来出错自动展开行内红字;改成行即入口后自动弹底单会在一跑里连弹,只保留红行 + ✕ 作为信号
- **规模提示用行数不用字数为主**:owner 截图里的诉求是「简要信息」,行数比字数直观;单行超长(压缩 JSON)才退到字数
- **箭头用 chevron_right**:子代理行同款,表示「进详情」而不是「展开」

## 7. Review Focus(规格没写、但真人用起来最可能踩的)

1. title 恰好等于工具名(`subagent` 等返回 `tc.name`)→ 只显工具名,不显「bash · bash」(§4.2 用例 1 的变体:`title == label` → `find.text('bash')`)→ 并入用例 1
2. 筛选模式(tag 非空)下行头既有「第 1 轮」胶囊又有规模提示,窄屏挤压 → tag 在 Expanded 文本之后、hint 之前,文本先省略;T11 已覆盖 tag 位置
3. 底单开着时工具跑完:listenable 刷新让「复制输出」变可用(上一期已测),行尾提示在关掉底单后正确出现 → `tool_row_test` 用例 7 的续:`onToolResult` 后 pump → `find.text('N 行')` 出现
4. 历史里 `title` 已存在但 `preview` 为空(旧客户端持久化?)→ `hasDetail` 用 `||`,`toolCommand` 退到 title,底单仍有命令可看 → `tool_detail_sheet_test` 已覆盖 toolCommand 退路
5. 结果只有空白行(如 '\n\n')→ 行数按 trim 后非空行计?**决定:按 split 后去掉末尾空行计,中间空行算行**,'\n\n' → 0 行不显提示 → 并入用例 5
