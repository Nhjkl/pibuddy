# 实施计划:子代理管理(轻量)

目标:设置页里能看、能建、能删、能启停子代理定义(`agents/*.md`),分全局 / 本项目两级。
不做:源码模式直接编辑 frontmatter、模板克隆、排序、导入导出、`/agent` 输入联想。

## 0. 约束(来自 CLAUDE.md)

- **不要重启 pibuddy 服务**:服务端验证用 `PIBUDDY_PORT=8799 PIBUDDY_TOKEN=x node index.mjs` 另起实例
- 单文件 ≤1000 行、单 build ≤120 行;lib 内不许 `Color(0x…)`,只用 `T.*` / `Palette`
- 注释只写当前约束,变更史进 PROJECT_MEMORY.md
- 装配级改动必须配路由级测试(v1.2.143 教训:`/children` 漏透传冒烟测不出)

## 1. 现状与复用点

| 已有 | 位置 | 用法 |
|---|---|---|
| frontmatter 解析 `parseAgentMeta(raw, source)` | `server/subagents.mjs:33` | 原样复用;写回的文件也要能被它读回 |
| 发现 `listAgents(cwd, agentDir)`(过滤禁用 + 5s TTL 缓存) | `server/subagents.mjs:94` | 抽出不过滤的 `listAgentDefs`,`listAgents` 改为在其上过滤 |
| 工具 roster 每次调用现查 | `server/subagents.mjs:308,321` | 写文件后只需 `resetAgentCache()`,**活会话不用 reload** |
| 原子写 tmp+rename / `moveToTrash` / `safeReal` / `localStamp` | `server/skills.mjs:164,380`、`server/fsutil.mjs` | `moveToTrash` 目前是 skills.mjs 私有函数 → 搬到 `fsutil.mjs` 导出,两处共用 |
| 信任判定与写入 | `server/trust.mjs` `isProjectTrusted/trustProject`;路由 `POST /api/skills/trust` | 项目未信任时复用该路由,不另开 |
| 管理页模板 | `app/lib/widgets/skill_manage_page.dart`(636 行) | 结构、分组、行样式、`_busy`/`_trusting` 状态机照搬 |
| 底单模板 | `app/lib/widgets/skill_detail_sheet.dart` `showSkillDetailSheet` | `showModalBottomSheet(isScrollControlled, useSafeArea, showDragHandle)` |
| Markdown 渲染 | `MarkdownBody`(`child_detail.dart:222` 用法) | 详情底单正文用它 |
| 设置页入口 | `settings_sections.dart:385` `_ExtensionsCard` + `settings_screen.dart:502 _openSkills` | 加一行 + 一个 `_openAgents` |
| 设置页摘要 | `settings_summary.dart _ExtSummary`;`server/misc_routes.mjs:70 /api/overview` | 加 `agents: {count, enabled}` |
| 客户端 HTTP | `app/lib/api.dart` 只有 `get/post/delete`,**无 put** | 新建/更新用 `POST /api/agent`,不新增方法 |
| 测试模板 | `server/test/subagents_test.mjs`(node:test,`tmpDir()` 隔离)、`app/test/skill_manage_page_test.dart`、`app/test/support/fake_server.dart`(`routes['POST /api/agent']`) | — |

## 2. 服务端

### 2.1 `server/subagents.mjs`(小改,回归门在前)

```js
export function listAgentDefs(cwd, agentDir = getAgentDir())   // 全量:含 enabled:false、含被遮蔽的项目级
// 返回项:parseAgentMeta 的字段 + { origin: "user"|"project", path, body, shadowed: bool }
//   shadowed = 项目级且同名已出现在用户级
// trusted = isProjectTrusted(cwd, agentDir);未信任不扫项目目录(与运行时一致)
export function listAgents(cwd, agentDir = getAgentDir())      // = listAgentDefs(...).filter(a => a.enabled && !a.shadowed) + 原 5s 缓存
export const DEFAULT_TOOLS                                        // 已有,补 export
```

- 目录扫描逻辑从 `listAgents` 搬进 `listAgentDefs`;`listAgents` 只剩过滤 + 缓存,行为不变
- 门:`node --test server/test/subagents_test.mjs` 8 例必绿后再往下

### 2.2 `server/fsutil.mjs`

- 把 `moveToTrash(src, trashDir)` 从 `skills.mjs:164` 搬过来导出(`skills.mjs` 改为 import)

### 2.3 新建 `server/agent_defs.mjs`(预计 ~260 行)

```js
export function renderAgentFile(f)   // 纯函数:字段 → 文件文本。只输出有值的键;tools 写成单行 "tools: read, grep, bash"
export function createAgentDefs({ defaultCwd, gSend = () => {} })
// 返回 handle(req, res, url);handle.overview = async (cwd) => ({ count, enabled })
```

路由(`?cwd=` 缺省 `defaultCwd`;变更类成功后回 `{ ok, trash?, ...listAgentDefs(cwd) }`,与 skills 同形):

| 方法 + 路径 | 入参 | 行为 |
|---|---|---|
| `GET /api/agents` | `fresh=1` 忽略(无缓存,直接扫) | `{ agents, trusted, cwd }` |
| `POST /api/agent` | body `{ scope: "user"\|"project", name, description, tools?, model?, thinking?, readonly?, enabled?, body, overwrite? }` | 新建或覆盖,见校验 |
| `POST /api/agent/toggle` | body `{ path }` | 翻转 `enabled:`:有则改值,无则在 frontmatter 内 description 行后插入;文件无 frontmatter 则在头部补一个只含 `enabled: false` 的块 |
| `DELETE /api/agent` | `?path=` | 移进 `<agentDir>/agents-trash/<name>-<localStamp()>.md` |

`POST /api/agent` 校验(返回 `{code, error}`):
1. `name` 匹配 `/^[a-z0-9][a-z0-9_-]{0,31}$/`,否则 400
2. `description` 非空且 ≤500 字,否则 400
3. `scope === "project"` 且项目未信任 → 400「先信任本项目」
4. `readonly === true` → 忽略 `tools`,写 `readonly: true` + 不写 tools(运行时锁回只读四件套)
5. `tools` 非数组或含空串 → 400;`body` ≤64KB
6. 目标 `<agentsDir>/<name>.md` 已存在且无 `overwrite` → 409
7. 项目目录 `<cwd>/.pi/agents/` 不存在则 `mkdirSync recursive`
8. 写入:`fs.writeFileSync(tmp)` → `renameSync`;写后 `resetAgentCache()` + `gSend({ t: "agents_changed", cwd })`(客户端暂不消费,留给后续)

`DELETE`/`toggle` 的 `path` 必须 `safeReal(path)` 落在用户 agents 目录或当前项目 agents 目录内,否则 400(防删任意文件)。

### 2.4 装配 `server/index.mjs` + `server/misc_routes.mjs`

- `index.mjs:119` 之后:`const handleAgentsApi = createAgentDefs({ defaultCwd: config.defaultCwd, gSend: core.gSend })` + `if (await handleAgentsApi(req, res, url)) return;`
- `index.mjs:124`:`handleMiscApi(..., { skills, extensions, agents: handleAgentsApi.overview })`
- `misc_routes.mjs:70` `/api/overview`:`Promise.all` 多取一个,回包加 `agents`(单项失败 null,客户端隐藏计数)

### 2.5 服务端测试 `server/test/agent_defs_test.mjs`(node:test,`tmpDir()` 隔离 agentDir/cwd)

1. `renderAgentFile` → `parseAgentMeta` 往返:name/description/tools/model/thinking/readonly/enabled 全一致;空字段不输出键
2. upsert 校验:坏 name 400、空 description 400、未信任项目 400、已存在无 overwrite 409、有 overwrite 200
3. 项目级同名:`shadowed: true`;用户级同名:`shadowed: false`
4. toggle:已有 `enabled: true` → false;无 enabled 行 → 插入;无 frontmatter → 补块;三者都能被 `listAgents` 正确过滤
5. remove:原文件消失、`agents-trash/` 下出现带时间戳副本;越界 path 400
6. 写后 `listAgents` 立即反映新名单(缓存已重置)
7. 路由级:fake `req/res` 直接打 `handle`,GET/POST/DELETE 各一例;`handle.overview` 返回 `{count, enabled}`
8. 装配:`misc_routes` 的 `/api/overview` 回包含 `agents` 键(fakeRes)

门:`node --test server/test/*.test.mjs` 全绿;`PIBUDDY_PORT=8799 PIBUDDY_TOKEN=x node index.mjs` 起临时实例,curl 走一遍 GET → POST → toggle → DELETE。

## 3. 客户端

### 3.1 `app/lib/agent_info.dart`(新,~50 行)

```dart
class AgentInfo {
  final String name, description, scope /* user|project */, path, body;
  final List<String> tools;
  final String model, thinking;
  final bool enabled, readonly, shadowed;
  factory AgentInfo.fromJson(Map<String, dynamic>);
}
```

### 3.2 `app/lib/widgets/agent_manage_page.dart`(新,目标 ≤500 行;超了按 part 拆 `agent_manage_*.dart`)

`AgentManagePage({ required Settings settings, Api? api })`,状态机照 `skill_manage_page.dart:66-125`:`_cat`(agents/trusted/cwd)、`_error`、`_loading`、`_scope`(user|project,**只是过滤 + 新建默认作用域**,开关写的是文件本身不分层)、`_busy`(path,同一行转圈)。

- AppBar:标题「子代理」;actions:刷新、新建(打开 `showAgentEditSheet(scope: _scope)`)
- 顶部:`SegmentedButton` 全局 / 本项目(照 `_scopeBar`);本项目视图且 `!trusted` → 信任提示条,按钮打 `POST /api/skills/trust?cwd=`,文案改「项目级子代理不会被加载」
- 分组:当前作用域组在前、另一作用域组在后;标题「全局 · N」「项目 · <cwd> · N」;组内启用在前、禁用置灰沉底、按名排序(照 `_pick`)
- 行(照 `_SkillRow`):leading `CircleAvatar` + `Icons.groups_outlined`(secondary 色);title = name + `_Badge`(「只读」带 `lock_outline`、「被全局遮蔽」、model 短名);subtitle = description 两行;trailing = `Switch(enabled)`(onChanged → `POST /api/agent/toggle {path}`,期间 `_busy`)+ `PopupMenuButton`(编辑 / 删除)
- 删除:`AlertDialog`「删除子代理 <name>?文件会移到 ~/.pi/agent/agents-trash,可手动恢复」→ `DELETE /api/agent?path=`
- 点行:`showAgentDetailSheet`(字段表 + `MarkdownBody(body)`)
- 错误统一 `_describe(e)`(ApiException 取 body.error),SnackBar
- 底注:「定义文件在 ~/.pi/agent/agents 与 <cwd>/.pi/agents,与终端 pi 共用 · N 个」

### 3.3 `app/lib/widgets/agent_edit_sheet.dart`(新,~300 行)

```dart
class AgentDraft { name, description, scope, tools, model, thinking /* ''=继承 */, readonly, enabled, body }
Future<AgentDraft?> showAgentEditSheet(BuildContext ctx, { AgentInfo? initial, required String scope })
```

- `showModalBottomSheet(isScrollControlled, useSafeArea, showDragHandle)`;`Padding(MediaQuery.viewInsets)`;`ScrollView` + 底部固定「保存」
- 字段:
  - 名称:`TextField`,创建时可编辑、编辑时锁定;输入即转小写;validator 同服务端正则
  - 描述:多行 2 行,必填
  - 作用域:创建时 `SegmentedButton` 全局 / 本项目(默认取页面当前 `_scope`);编辑时只读显示
  - 工具:`FilterChip` 固定集合 `read / grep / find / ls / bash / write / edit`;默认勾选只读四件套;`readonly` 开 → 清掉非只读项并禁用这些 chip
  - 只读开关 `readonly`
  - 模型:`TextField` 选填,hint「留空 = 继承父会话」
  - 思考等级:`SegmentedButton` 继承 / off / low / medium / high
  - 启用开关 `enabled`
  - 正文:多行 ≥6 行,hint「写给子代理的系统提示」
- 保存:客户端先校验(name/description),通过后 `Navigator.pop(draft)`;页面拿到 draft 后 `POST /api/agent`(编辑时 `overwrite: true`,scope 取 `initial.scope`),成功用响应 `_adopt`,失败 SnackBar 并不关表单
- 与 `agent_manage_page.dart` 同 library(`part`),共享 `_describe`/徽章;若两文件都 <500 行也可各自独立,以 analyze 无 warning 为准

### 3.4 入口与摘要

- `settings_sections.dart _ExtensionsCard`:加 `onOpenAgents`;在「Skill 管理」行后插「子代理」行(icon `Icons.groups_outlined`,color `cs.secondary`,subtitle「创建、删除、启停」,trailing `_agentsTrailing`:「N 个」/「$enabled/$total 启用」/「未配置」);`build` 已 >120 行的风险:行插入后数一下,超了把三行抽成 `_piRows(context)` 小方法
- `settings_summary.dart _ExtSummary`:加 `agentsCount` / `agentsEnabled`,从 overview `agents` 解析;全 null 判定加上它
- `settings_screen.dart`:`_openAgents`(照 `_openSkills`,返回后 `_loadExtSummary(force: true)`)、传 `onOpenAgents`

### 3.5 客户端测试

- `app/test/agent_manage_page_test.dart`(照 `skill_manage_page_test.dart` 的注入方式):
  1. 列表分组与徽章:全局/项目各一条 + 一条 `shadowed` + 一条 `enabled: false` → 组顺序、沉底、「被全局遮蔽」「只读」徽章
  2. 未信任 → 显示提示条,点「信任本项目」→ `hits` 含 `POST /api/skills/trust`
  3. Switch → `POST /api/agent/toggle` body `{path}`
  4. 删除确认 → `DELETE /api/agent`,body/路径带 `path`;取消不发请求
  5. 新建:填名/描述 → `POST /api/agent` payload 含 `scope, name, description, tools: [read,grep,find,ls], enabled: true`;开 readonly 后 tools 只剩四件套
  6. 名字含大写/中文 → 保存按钮 disabled 或报错,不发请求
  7. 编辑:`initial` 填充、名称框只读、提交带 `overwrite: true`
- `app/test/settings_screen_test.dart` 补一例:overview 带 `agents: {count: 3, enabled: 2}` → 「子代理」行 trailing「2/3 启用」

门:`flutter analyze --fatal-warnings --no-fatal-infos` 0 error/warning;`flutter test` 全绿(lite_mode 三例 90s timeout 已有,不动)。

## 4. 顺序与总门

1. 服务端 2.1 → 跑 subagents_test(回归门)
2. 2.2 + 2.3 + 2.5 → agent_defs_test;8799 临时实例 curl 冒烟
3. 2.4 装配 → 全量 `node --test`
4. 客户端 3.1 → 3.2 → 3.3 → 3.4 → 3.5;analyze + test
5. `flutter build web` → 浏览器 `http://127.0.0.1:8789/?v=<n+1>` 看三处:设置页新行、管理页(列表/分组/底单)、新建表单(键盘弹起不遮保存钮)
6. `flutter build apk --release --target-platform android-arm64`
7. PROJECT_MEMORY.md 记一行(机制 + 教训);发版由用户决定(`./release.sh`)

## 5. 风险与对策

- `listAgents` 重构碰运行时:先做、先测,subagents_test 不绿不往下
- 项目 agents 目录不存在:`mkdirSync recursive` 只在 project 作用域写入时建,不在列表时建
- 文件名即 name 的无 frontmatter 文件(toggle 补块)要与 `parseAgentMeta` 的「无 frontmatter 用文件名」兼容 → 测试 4 覆盖
- `_ExtensionsCard.build` 行数超 120 → 抽 `_piRows`
- 设置页 `_loadExtSummary` 已有 30s 缓存:管理页返回时 `force: true` 已在 `_openSkills` 模式里,照抄即可
