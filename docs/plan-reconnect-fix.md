# 重连机制修复 · 动工计划

状态：已落地（A → v1.2.32，C → v1.2.33；B+C 服务端随 v1.2.33 发版后重启一次生效）· 2026-12-05
范围：`app/lib/sse/sse_io.dart`、`app/lib/chat_controller.dart`、`server/index.mjs`、`server/lib.mjs`

## 1. 背景

现有重连机制骨架是对的：EventSource/HttpClient 的自动重试都关掉，由 `ChatController._onSseDown` 单独拥有重连阶梯 `[2,3,5,8,13,21,30]s`；服务端不缓存事件，靠 `seq` 水位线 + 重连后 `GET /messages` 快照对齐；`_sessGen`/`_syncGen` 两代计数挡住切会话时的迟到回调；服务端重启后客户端按 cwd+path 找回会话文件并 `POST /api/sessions` 重开。

但逐行核对 + 探针实测（原生端对 404 的 `/events` 连打 5 次、`_tryRevive` 0 次调用）发现 8 处缺陷，Android 端实际上从未走通过"服务端重启 → 自动恢复"这条路：

| # | 级别 | 问题 | 位置 | 影响 |
|---|---|---|---|---|
| 1 | 🔴 | 原生 `connectSse` 不检查状态码，404/401 也发 `_open`，`rTries` 被清零，`_tryRevive` 永不触发 | `app/lib/sse/sse_io.dart:15-17`、`chat_controller.dart:1110-1122` | 服务重启 / 30 min TTL 回收 / 换 token 后，Android 陷入 2s 一轮的"绿→红"循环，只能退出会话重进 |
| 2 | 🟠 | `_tryRevive` 无代际守卫，HTTP 期间用户切了会话就按新 sessionId 找不到 → 清空新会话 | `chat_controller.dart:946-983` | 误报"找不到当前会话"、新打开的会话被清空 |
| 3 | 🟠 | 首次连接晚于快照重试预算（6 次 ≈ 62s）时，`_open` 不补拉快照（`seenOpen=false` → `wasDown=false`） | `chat_controller.dart:1110-1122` | 显示已连接但 transcript 永久为空 |
| 4 | 🟡 | 删除会话 / 清空工作区会话时 `entry.clients` 不 `res.end()`，只有 sweeper 会 | `server/index.mjs:905-922`、`:805-814` | 另一台设备看着的会话假在线，只剩心跳 |
| 5 | 🟡 | 全局流 `/api/events` 重连只收 `{t:'hello'}`，`bgAsks` 徽标不与现状对齐；`reconnectNow()` 不管全局流 | `server/index.mjs:574-590`、`chat_controller.dart:840-900` | 断线期间解决掉的决策卡徽标残留 / 新出现的缺失 |
| 6 | 🟡 | TTL sweeper 会回收"有客户端连着但 30 min 没动"的会话（`touch` 只在连接和快照时） | `server/index.mjs:44-56`、`:897` | 挂着看的会话每 30 min 被强制重建一次（展开态/滚动位置丢） |
| 7 | 🟢 | 客户端没有心跳看门狗：服务端每 15s 发 `: hb`，客户端不校验 | `app/lib/sse/sse_io.dart` | 半开 TCP（手机休眠/NAT）感知不到，`reconnectNow()` 因 `connected` 仍为 true 而 no-op |
| 8 | 🟢 | 服务端不可达时 `_tryRevive` 探测阻塞最长 20s；`_syncSnapshot` catch 里先 `_scheduleResync()` 再查代际 | `chat_controller.dart:946-983`、`:1039-1084` | 退避阶梯被拖长；旧会话的失败给新会话多排一次重建 |

目标：**服务端重启 / TTL 回收 / 删除 / 半开连接四类场景下，客户端 ≤ 5s 自愈，且绝不误伤用户刚切过去的会话；全局流恢复后徽标与现状一致。**

非目标（本期不做）：`Last-Event-ID` 服务端回放、退避抖动、跨设备会话状态同步、重连中 UI 文案（列为 P3 可选）。

## 2. 修复方案

### 2.1 P0 · 原生 SSE 检查状态码（#1）

`dart:io` 对 404/401 不抛异常，`req.close()` 照样返回响应流，所以必须自己看状态码，并把失败变成**类型化错误**交给控制器分类（2.8 要用）。

新文件 `app/lib/sse/sse_error.dart`（无依赖，避免和 `api.dart` 的 `ApiException` 循环引用）：

```dart
class SseHttpException implements Exception {
  const SseHttpException(this.status, this.body);
  final int status;   // 401 / 404 / 5xx
  final String body;
  @override
  String toString() => 'SSE HTTP $status${body.isEmpty ? '' : ': $body'}';
}

class SseUnreachable implements Exception {
  const SseUnreachable(this.cause);
  final String cause; // SocketException / TimeoutException 原文
  @override
  String toString() => 'SSE 服务不可达: $cause';
}
```

`app/lib/sse/sse_io.dart`：

```dart
final res = await req.close();
if (res.statusCode != 200) {
  // dart:io 对 404/401 不抛错;不检查会把错误响当成流打开,控制器以为连上了
  var body = '';
  try { body = await res.transform(utf8.decoder).join(); } catch (_) {}
  throw SseHttpException(res.statusCode, body);
}
if (!cancelled) ctrl.add({'t': '_open'});
```

并把外层 `catch (e)` 里的连接层错误归一：`if (e is SocketException || e is TimeoutException) e = SseUnreachable('$e');`（`chat_controller.dart` 不能 import `dart:io`，web 构建会挂）。

Web 端不变：EventSource 规范规定非 200 直接 fail（error 事件、不发 open、不自动重试），现有阶梯 + revive 已验证可用；EventSource 拿不到状态码，分类只对原生生效。

### 2.2 P0 · `_tryRevive` 代际守卫（#2、#8 文案）

`chat_controller.dart:946-983` 重写为：进入时冻结 gen/sid/cwd/name，每个 `await` 之后检查是否已切走；切走就返回 `true`（告诉阶梯"处理完了，别再 reconnect"，新会话自带订阅）。

```dart
Future<bool> _tryRevive() async {
  final gen = _sessGen, sid = sessionId, cwd = _cwd, name = sessionName;
  if (sid == null || cwd == null) return false;
  bool stale() => _disposed || gen != _sessGen || sessionId != sid;
  try {
    final r = await api!.get('/api/sessions', {'cwd': cwd});
    if (stale()) return true;
    Map<String, dynamic>? hit;
    for (final s in ((r['sessions'] ?? []) as List).cast<Map<String, dynamic>>()) {
      if (s['id'] == sid) { hit = s; break; }   // 用冻结的 sid,不读字段
    }
    if (hit == null) {
      error('会话已不在服务端（已删除或服务端已重启），请新建会话'); // 同时覆盖两种真实原因
      sessionId = null; sessionName = '新会话';
      connected = false; busy = false;
      _clearTranscript(); _notify();
      return true;
    }
    final nr = await api!.post('/api/sessions', {'cwd': cwd, 'path': hit['path']});
    if (stale()) return true;
    ErrorLog.add('服务端重启，已按文件恢复会话');
    await useSession(nr['id'] as String, name,
        running: nr['running'] == true, cwd: cwd, path: hit['path'] as String?);
    return true;
  } catch (_) {
    return stale(); // 服务端仍不可达 → false 走阶梯;已切走 → true 停阶梯
  }
}
```

`_onSseDown`（`:931-944`）的定时器回调同样冻结 `gen`，`await _tryRevive()` 之后 `if (_disposed || gen != _sessGen) return;` 再 `rTries++; reconnect();`，避免给新会话 `rTries++` 并重订阅。

### 2.3 P1 · 首连补快照 `_snapshotOk`（#3、#8b）

新增 `bool _snapshotOk = false; // 当前会话是否已有对齐过的快照(或本地即真相)`

- `useSession` 非 keepLocal 路径（`:793` 附近）：置 false；keepLocal 路径 `_drainBuffer()` 后置 **true**（懒创建首发时本地 transcript 就是真相，若此时拉快照可能把刚发的气泡抹掉——服务端还没把用户消息落盘）
- `newSession` / `switchWorkspace` / `clearAfterDelete`：置 false
- `_syncSnapshot` 成功路径（`_resyncTries = 0` 处）：置 true
- `_handleEvent` 的 `_open` 分支：`if (wasDown || !_snapshotOk) unawaited(_syncSnapshot());`
- `_syncSnapshot` 的 `catch`：把 `_scheduleResync()` 挪到代际检查**之后**（现在旧会话的失败会给新会话多排一次重建）

`_syncGen` 已保证并发快照只有最新一个会 drain，所以首连慢快照 + `_open` 触发的第二次快照不会重复清屏。

### 2.4 P1 · 服务端删除会话时结束客户端流（#4）

`server/lib.mjs` 新增并导出：

```js
export function closeClients(entry) {
  for (const res of entry.clients) { try { res.end(); } catch {} }
  entry.clients.clear();
}
```

`server/index.mjs` 三处替换：
- sweeper `:52-53` 的手写循环 → `closeClients(e)`
- `DELETE /api/sessions/:id`（`:905-907`）：`if (entry) { settleAllPendingUi(entry); closeClients(entry); await entry.s.dispose(); live.delete(id); }`
- `POST /api/workspaces/clear-sessions`（`:811-814`）同上

客户端收到流结束 → `_onSseDown` → 2s → 404 → revive → 列表里没有（文件已删）→ 走 2.2 的新文案清场；若是 TTL 回收则按 path 重开。

### 2.5 P1 · 服务端心跳即活跃（#6）

`server/index.mjs:897`：

```js
const hb = setInterval(() => { touch(entry); res.write(": hb\n\n"); }, 15000);
```

语义：还连着心跳的客户端 = 在用，不回收；断开后恢复 30 min TTL。Sweeper 的其余逻辑不动。

### 2.6 P2 · 全局流状态对齐（#5）

服务端 `GET /api/events`（`:574-590`）的 hello 带当前挂起的决策卡快照（sequential 模式每会话最多一张）：

```js
const asks = [];
for (const [id, e] of live)
  for (const [, h] of e.askBridge?.pending ?? [])
    asks.push({ id, reqId: h.req.id, title: h.req.title, cwd: e.cwd, path: e.s.sessionFile });
// hello: { t: "hello", asks }
```

客户端 `_watchGlobal`（`:840-892`）：
- 新增 `bool gConnected`：hello 时置 true，`_retryGlobal` / `_watchGlobal` 开头置 false
- 监听器开头处理 hello：`if (ev['t'] == 'hello') { gConnected = true; if (ev.containsKey('asks')) _reconcileBgAsks(ev['asks']); return; }`（`containsKey` 防新 APK 对旧服务端时把徽标全清）
- `_reconcileBgAsks`：按 sessionId 对齐 `bgAsks`/`bgAskMeta`——快照里有、本地没有 → 补徽标（重连时补发 `Notifier.showAsk`，首连只补徽标不打扰）；本地有、快照没有 → 移除 + `Notifier.cancelAsk`；当前会话自己的卡跳过（会话流负责）
- `reconnectNow()`（`:993`）：`if (!gConnected) { gRetry?.cancel(); _watchGlobal(); }`

### 2.7 P2 · 客户端心跳看门狗（#7）

`app/lib/sse/sse_io.dart`：响应流加空闲超时，服务端 15s 一次心跳，45s（3 次）没任何字节视为半开：

```dart
({Stream<Map<String, dynamic>> events, Future<void> Function() cancel}) connectSse(
  String url, String token, {Duration idleTimeout = const Duration(seconds: 45)}) {
  ...
  await for (final chunk in res.transform(utf8.decoder).timeout(
      idleTimeout, onTimeout: (sink) => sink.addError(StateError('SSE 心跳超时')))) { ... }
```

超时错误走现有 `catch → ctrl.addError → finally close` → 控制器阶梯。`idleTimeout` 做成参数仅供测试缩短。Web 端 EventSource 无法设空闲超时，保持现状。

### 2.8 P2 · 失败分类（#8）

依赖 2.1 的类型化错误。`_onSseDown`：

```dart
final gone = err is SseHttpException && err.status == 404; // 服务可达,会话不在内存 → 立刻 revive
final unreachable = err is SseUnreachable;                   // 服务不可达 → 不探测(探测也会卡 20s)
rTimer = Timer(Duration(milliseconds: reconnectBackoffMs * d), () async {
  rTimer = null;
  if (_disposed || gen != _sessGen) return;
  if ((gone || (!unreachable && rTries >= 2)) && await _tryRevive()) return;
  if (_disposed || gen != _sessGen) return;
  rTries++; reconnect();
});
```

效果：服务端重启后恢复时间从"2+3s + GET"缩到"一个阶梯步（2s）+ GET"；服务端宕机时阶梯不再被 20s 探测拖长。新增 `int reconnectBackoffMs = 1000;`（阶梯秒数 × 该系数）供测试压缩到 20。

401 等其他状态码：按阶梯退到 30s 封顶即可（配置错误，不该更快）。

### 2.9 P3 · 可选：重连中状态

`rTries ≥ 1` 时连接点用 `p.warning` + 文案"重连中…"，而不是断线瞬间就红。纯 UI，不影响本计划其余项。

## 3. 动工路线

| 批次 | 内容 | 文件 | 预估 | 交付 |
|---|---|---|---|---|
| A 客户端止血 | 2.1 + 2.2 + 2.3（含 8b）+ 新测试 T1–T4 | `app/lib/sse/sse_error.dart`(新)、`sse_io.dart`、`chat_controller.dart`、`app/test/reconnect_revive_test.dart`(新) | ~1.5h | `./release.sh` → 1.2.32 |
| B 服务端 | 2.4 + 2.5 + 服务端测试 T5/T6 | `server/lib.mjs`、`server/index.mjs`、`server/test/lib.test.mjs` | ~30min | `node --test test/lib.test.mjs` → 空闲时 `systemctl --user restart pibuddy` |
| C 增强 | 2.6 + 2.7 + 2.8 + T7–T9 | `sse_io.dart`、`chat_controller.dart`、`server/index.mjs`、`app/test/sse_idle_test.dart`、`app/test/global_events_test.dart`(新) | ~1.5h | 再次 `./release.sh` + 重启服务 |

批次 A、B 互不依赖可并行；B 的重启会杀掉正在跑的任务，选空闲时段。C 依赖 A（类型化错误）。

## 4. 测试计划

客户端统一沿用 `app/test/reconcile_seq_test.dart` 的写法：真实 `HttpServer.bind('127.0.0.1', 0)`、`HttpOverrides.global = null`、`SharedPreferences.setMockInitialValues({})`，`c.resyncBackoffMs = 50`、`c.reconnectBackoffMs = 20`（新）。

| 编号 | 文件 | 场景 | 断言 |
|---|---|---|---|
| T1 | `reconnect_revive_test.dart` | `/events` 一直 404，直到 `POST /api/sessions` 置 flag；`GET /api/sessions` 列表含 s9 | `listHits ≥ 1`、`postHits == 1`、`connected == true`、`items.length == 2`；全程 ≤ 3s |
| T2 | 同上 | `/events` 前 3 次 401，之后 200 | 401 期间 `connected` 从未为 true（无 `_open`）；成功后 `eventsHits == 4`（阶梯没被清零重置成 2s 连打） |
| T3 | 同上 | s9 的 `/events` 404；`GET /api/sessions` 延迟 300ms；期间 `useSession('s10')`（s10 正常） | 最终 `sessionId == 's10'`、s10 的 items 完整、无 `ErrorMsg`、`ErrorLog` 无"已按文件恢复" |
| T4 | 同上 | `resyncBackoffMs = 10`，`/events` 前 8 次 503，`/messages` 在 events 成功前 500 | 预算耗尽后首个 `_open` 触发补拉：`items.length == 2`、`connected == true` |
| T5 | `server/test/lib.test.mjs` | `closeClients(entry)`，entry.clients 放两个假 `{ended:false, end(){ended=true}}` | 两个都 `ended == true`，`clients.size == 0`；某个 `end()` 抛错不影响其他 |
| T6 | 同上（静态扫描，沿用现有 index.mjs 正则回归写法） | 扫 `server/index.mjs` | `closeClients(` 出现 ≥ 3 次；`/events` 的 `setInterval` 回调含 `touch(entry)` |
| T7 | `sse_idle_test.dart` | 服务端写完 headers + 一个事件后沉默；`idleTimeout: 200ms` | 1s 内收到 `StateError('SSE 心跳超时')` 错误事件 |
| T8 | `global_events_test.dart` | 假 `/api/events` 发 `hello{asks:[s7 的卡]}` → 再发不含的 hello | 第一次后 `bgAsks['s7']` 存在；第二次后移除且 `Notifier` 撤回（通过 `bgAskMeta` 为空验证） |
| T9 | `reconnect_revive_test.dart` | 404 场景 + 2.8 生效 | `listHits == 1` 在首个阶梯步内（≤ 500ms）发生，不等 `rTries ≥ 2` |

手工验收（Android 真机 + 服务端）：
1. 正在看某会话 → `systemctl --user restart pibuddy` → ≤ 5s 内恢复，设置 → 错误日志只有一条"服务端重启，已按文件恢复会话"，无"已重连/SSE 断开/快照同步失败"刷屏
2. 同场景在 revive 的 GET 期间（可用弱网或临时把 `/api/sessions` 延迟）切到另一会话 → 新会话内容不被清空
3. 挂机看一个会话超过 35 min → 不被回收（`journalctl --user -u pibuddy` 无 dispose 记录）
4. 网页端删除手机正在看的会话 → 手机 ≤ 5s 显示"会话已不在服务端"并回到空状态
5. 开飞行模式 60s 再恢复 → 自动重连（`reconnectNow` 或看门狗），徽标与实际挂起的决策卡一致

## 5. 验收标准

- [ ] T1–T9 全绿，`flutter analyze` 0 error，`flutter test` 全绿（注意整套跑会让 Node 饥饿 ~58s，属环境现象）
- [ ] Android：服务端重启 / TTL 回收 / 换 token 三种场景均自动恢复，无需退出会话
- [ ] 任何场景下 revive 不触碰用户在 revive 期间新打开的会话
- [ ] 删除会话后其他端 ≤ 5s 下线；挂机查看的会话不再被 TTL 回收
- [ ] 全局流重连后 `bgAsks` 与服务端 `pending` 一致
- [ ] 错误日志在单次恢复中不超过 2 条

## 6. 风险与回滚

| 风险 | 应对 |
|---|---|
| 2.1 改变了原生端对非 200 的行为：以前"假在线"，现在进入阶梯——若某些代理返回非 200 但仍是事件流（未见此用法）会断 | 探针与 T1/T2 覆盖；回滚 = 恢复 `sse_io.dart` 旧实现 |
| 2.3 keepLocal 若误置 `_snapshotOk=false` 会抹掉刚发的气泡 | 明确只在非 keepLocal 路径置 false；T4 覆盖非 keepLocal 路径 |
| 2.5 让长连接客户端永不过期，内存中 AgentSession 常驻 | 与"正在看"语义一致；断开即恢复 TTL；真泄漏的半开连接由 2.7 的看门狗收口 |
| 2.7 在服务端 CPU 饥饿（如整套 `flutter test` 期间）时可能误判断线 | 误判后走重连 + 快照自愈；阈值取 3 个心跳周期而非 1 个 |
| 2.6 新旧版本混跑（新 APK + 旧服务端） | `containsKey('asks')` 守卫，旧服务端下行为与现在完全一致 |
| 批次 B 重启服务会中断运行中的任务 | 选空闲时段；回滚 = `git revert` + 重启 |

每批一个 commit，批次 A 发版后 `server/dl/` 保留上一版 APK 作为客户端回滚点。

## 7. 不做（本期）

- `Last-Event-ID` 服务端回放缓冲：现有 seq 水位线 + 快照已够用，且不占服务端内存
- 退避抖动：单客户端场景无 thundering herd
- 跨设备会话状态同步（另一台设备发送/完成的增量）：需要服务端事件日志，另立计划

## 8. 落地记录

| 批次 | 版本 / commit | 内容 | 测试 |
|---|---|---|---|
| A | v1.2.32 `643961ee` | 2.1 状态码检查 + `SseHttpException`/`SseUnreachable`；2.2 `_tryRevive` 代际守卫；2.3 `_snapshotOk` 首连补快照；2.9 的 `reconnectBackoffMs` 可调 | `reconnect_revive_test` T1–T4 |
| B | 服务端（随 C 发版） | 2.4 `closeClients()` 覆盖 sweeper/DELETE/clear-sessions；2.5 心跳 `touch(entry)` | `lib.test.mjs` 单测 + 静态守护 |
| C | v1.2.33 | 2.6 hello 带 `asks` 快照 + `_reconcileBgAsks` + `reconnectNow` 覆盖全局流；2.7 `idleTimeout` 45s 看门狗；2.8 404 第一级即找回、连接层失败跳过探测 | T9/T10、`sse_idle_test`、`global_events_test` |

与计划的偏差：批次 B 与 C 的服务端重启合并为一次（发版后空闲时重启），避免两次中断运行中的任务。
