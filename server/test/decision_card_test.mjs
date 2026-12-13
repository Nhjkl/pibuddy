// 决策卡桥(ask_user)单测:纯逻辑层 createAskBridge,不依赖 HTTP/SDK。
// 覆盖:唯一 settle 竞争、24h 兜底(短 ttlMs 等效)、取消语义、410(迟到应答)、settleAll 生命周期、快照结构、
// 推荐项/倒计时(到期按推荐 auto 应答、hold 转手动、阅读下限)。requestAsk 解决为结果对象 { value, auto? } | { cancelled: true }。
import test from "node:test";
import assert from "node:assert/strict";
import { createAskBridge, askAutoDelaySec } from "../ask_user.mjs";

const NOOP = () => {};

function makeBridge({ ttlMs = 60_000, genId } = {}) {
  const sessEvents = []; // 会话流 broadcast
  const globalEvents = []; // 全局流 gSend
  const bridge = createAskBridge({
    sessionId: "s1",
    ttlMs,
    broadcast: (obj) => sessEvents.push(obj),
    gSend: (obj) => globalEvents.push(obj),
    ...(genId ? { genId } : {}),
  });
  return { bridge, sessEvents, globalEvents };
}

test("requestAsk 广播 ui_request(req) + 全局提醒,pending 挂起,promise 未决", async () => {
  const { bridge, sessEvents, globalEvents } = makeBridge();
  const p = bridge.requestAsk("用哪个方案?", ["A", "B"], "背景说明");
  const raced = await Promise.race([p.then(() => "settled"), new Promise((r) => setTimeout(() => r("pending"), 20))]);
  assert.equal(raced, "pending");
  assert.equal(sessEvents.length, 1);
  const req = sessEvents[0].req;
  assert.equal(sessEvents[0].t, "ui_request");
  assert.equal(req.kind, "ask");
  assert.equal(req.title, "用哪个方案?");
  assert.deepEqual(req.options, ["A", "B"]);
  assert.equal(req.message, "背景说明");
  assert.equal(req.allowCustom, true);
  assert.equal(req.recommended, 0); // 默认推荐第一项
  assert.equal("autoDelaySec" in req, false); // 没给倒计时就不发字段(客户端不出计时条)
  assert.equal("deadline" in req, false);
  assert.equal(req.id.length > 0, true);
  assert.equal(globalEvents[0].t, "ui_request");
  assert.equal(globalEvents[0].id, "s1");
  assert.equal(globalEvents[0].reqId, req.id);
  assert.deepEqual(globalEvents[0].req, req); // 全局流带整个 req(与 /api/status 同形),客户端只解析一种形状
  assert.equal(globalEvents[0].req.title, "用哪个方案?");
  assert.deepEqual(globalEvents[0].req.options, ["A", "B"]);
  assert.equal(globalEvents[0].req.recommended, 0);
  assert.equal(globalEvents[0].req.message, "背景说明");
  assert.equal(bridge.pending.size, 1);
  bridge.settleAll(); // 清理,防句柄泄漏
});

test("选项应答:resolve value,broadcast ui_resolve{value},全局 ui_resolve,pending 清空", async () => {
  const { bridge, sessEvents, globalEvents } = makeBridge();
  const p = bridge.requestAsk("选一个", ["A", "B"]);
  const req = sessEvents[0].req;
  const answered = bridge.respond(req.id, { value: "B" });
  assert.equal(answered, true);
  assert.deepEqual(await p, { value: "B" }); // 结果对象;SDK select 契约(文本)由 index.mjs 映射
  assert.deepEqual(sessEvents[1], { t: "ui_resolve", id: req.id, value: "B" });
  assert.deepEqual(globalEvents[1], { t: "ui_resolve", id: "s1", reqId: req.id });
  assert.equal(bridge.pending.size, 0);
});

test("自定义应答与 hint→message:自定义文本原样送达", async () => {
  const { bridge, sessEvents } = makeBridge();
  const p = bridge.requestAsk("问题", ["甲", "乙"], "这是 hint");
  const req = sessEvents[0].req;
  assert.equal(req.message, "这是 hint");
  bridge.respond(req.id, { value: "我自己写的一个方案" });
  assert.deepEqual(await p, { value: "我自己写的一个方案" });
});

test("取消应答:resolve undefined(不是空串),payload 带 cancelled:true", async () => {
  const { bridge, sessEvents } = makeBridge();
  const p = bridge.requestAsk("问题", ["甲", "乙"]);
  const req = sessEvents[0].req;
  bridge.respond(req.id, { cancelled: true });
  assert.deepEqual(await p, { cancelled: true });
  assert.equal(sessEvents[1].cancelled, true);
});

test("唯一 settle:两个迟到应答,只有第一个生效,第二个返回 false(HTTP 层 410)", async () => {
  const { bridge, sessEvents } = makeBridge();
  const p = bridge.requestAsk("问题", ["A", "B"]);
  const req = sessEvents[0].req;
  assert.equal(bridge.respond(req.id, { value: "A" }), true);
  assert.equal(bridge.respond(req.id, { value: "B" }), false); // 幂等:迟到应答不得二次 resolve
  assert.deepEqual(await p, { value: "A" });
  assert.equal(sessEvents.filter((e) => e.t === "ui_resolve").length, 1);
});

test("24h 兜底:短 ttlMs 等效验证,超时按取消解决", async () => {
  const { bridge, sessEvents } = makeBridge({ ttlMs: 30 });
  const p = bridge.requestAsk("问题", ["A", "B"]);
  const result = await p; // 30ms 兜底触发
  assert.deepEqual(result, { cancelled: true }); // 超时=取消,不悬挂
  assert.equal(sessEvents[1].cancelled, true);
  assert.equal(bridge.pending.size, 0);
});

test("兜底后迟到应答落 410 语义:false", async () => {
  const { bridge, sessEvents } = makeBridge({ ttlMs: 20 });
  const p = bridge.requestAsk("问题", ["A", "B"]);
  await p;
  assert.equal(bridge.respond(sessEvents[0].req.id, { value: "迟到了" }), false);
});

test("settleAll:多张挂起全部按取消解决,工具体不悬挂", async () => {
  const { bridge, sessEvents } = makeBridge();
  const p1 = bridge.requestAsk("q1", ["A", "B"]);
  const p2 = bridge.requestAsk("q2", ["C", "D"]);
  assert.equal(bridge.pending.size, 2);
  bridge.settleAll();
  assert.deepEqual(await p1, { cancelled: true });
  assert.deepEqual(await p2, { cancelled: true });
  assert.equal(bridge.pending.size, 0);
  assert.equal(sessEvents.filter((e) => e.t === "ui_resolve").length, 2);
  // settleAll 后 respond 全部落 410
  for (const e of sessEvents.filter((e) => e.t === "ui_request")) {
    assert.equal(bridge.respond(e.req.id, { value: "x" }), false);
  }
});

test("requestAsk 无 hint 时 message 为 undefined(协议不发空字段)", async () => {
  const { bridge, sessEvents } = makeBridge();
  const p = bridge.requestAsk("q", ["A", "B"]);
  assert.equal("message" in sessEvents[0].req, false);
  bridge.settleAll();
  await p;
});

test("无选项/undefined options 不炸(防御:非 ask_user 源如 MCP 可能传入怪参数)", async () => {
  const { bridge, sessEvents } = makeBridge();
  const p = bridge.requestAsk("q", undefined);
  assert.deepEqual(sessEvents[0].req.options, []);
  bridge.respond(sessEvents[0].req.id, { value: "ok" });
  assert.deepEqual(await p, { value: "ok" });
});

test("推荐项与倒计时:req 带 recommended/autoDelaySec/deadline,到期按推荐 auto 应答,广播 ui_resolve{value,auto}", async () => {
  const { bridge, sessEvents, globalEvents } = makeBridge();
  const p = bridge.requestAsk("用哪个方案?", ["A", "B", "C"], "我倾向 B", { recommended: 1, autoDelaySec: 3 });
  const req = sessEvents[0].req;
  assert.equal(req.recommended, 1);
  assert.equal(req.autoDelaySec, 3); // 15 字 → 下限 3s,与建议值相同
  assert.ok(req.deadline > Date.now() && req.deadline <= Date.now() + 3000);
  const raced = await Promise.race([p.then(() => "settled"), new Promise((r) => setTimeout(() => r("pending"), 1500))]);
  assert.equal(raced, "pending"); // 没到期不解决
  assert.deepEqual(await p, { value: "B", auto: true }); // 到期:推荐项 + auto 标记
  assert.deepEqual(sessEvents[1], { t: "ui_resolve", id: req.id, value: "B", auto: true });
  assert.deepEqual(globalEvents[1], { t: "ui_resolve", id: "s1", reqId: req.id });
  assert.equal(bridge.pending.size, 0);
});

test("阅读下限:长问题+长选项的倒计时被拉长到够读完(3-10s),短问题不短于 3s,未设置不倒计时", async () => {
  const longQ = "数据库迁移方案选哪个？".repeat(3); // 30 字
  const longOpts = ["pt-osc 在线改表，几乎不锁表但要跑 40 分钟", "直接 ALTER TABLE，停写 10 分钟内完成", "新建表双写切换，改动量最大"]; // 66 字
  assert.equal(askAutoDelaySec(3, longQ, longOpts), 7); // 96 字 → ceil(96/18)+1 = 6+1
  assert.equal(askAutoDelaySec(30, longQ, longOpts), 30); // 模型要更久就按模型的
  assert.equal(askAutoDelaySec(1, "q", ["a", "b"]), 3); // 下限 3
  assert.equal(askAutoDelaySec(999, "q", ["a", "b"]), 60); // 上限 60
  assert.equal(askAutoDelaySec(undefined, "q", ["a", "b"]), null);
  assert.equal(askAutoDelaySec("3", "q", ["a", "b"]), null); // 非数字忽略
  const { bridge, sessEvents } = makeBridge();
  const p = bridge.requestAsk("q", ["a", "b"], undefined, { autoDelaySec: "x" });
  assert.equal("autoDelaySec" in sessEvents[0].req, false);
  bridge.settleAll();
  await p;
});

test("hold 转手动:撤掉倒计时,广播 ui_hold,之后到期不再应答;用户从容选择", async () => {
  const { bridge, sessEvents } = makeBridge();
  const p = bridge.requestAsk("q", ["A", "B"], undefined, { autoDelaySec: 2 });
  const req = sessEvents[0].req;
  assert.equal(bridge.hold(req.id), true);
  assert.deepEqual(sessEvents[1], { t: "ui_hold", id: req.id });
  const waited = await Promise.race([p.then(() => "settled"), new Promise((r) => setTimeout(() => r("pending"), 2600))]);
  assert.equal(waited, "pending"); // 原到期点过了还没应答
  assert.equal(bridge.hold(req.id), true); // 重复 hold 幂等,不再广播
  assert.equal(sessEvents.filter((e) => e.t === "ui_hold").length, 1);
  bridge.respond(req.id, { value: "A" });
  assert.deepEqual(await p, { value: "A" }); // 手动选择不带 auto
  assert.equal(bridge.hold("nope"), false); // 410 语义
});

test("到期后迟到 hold/应答落 410 语义:false,不二次 resolve", async () => {
  const { bridge, sessEvents } = makeBridge();
  const p = bridge.requestAsk("q", ["A", "B"], undefined, { recommended: 5, autoDelaySec: 2 }); // recommended 越界 → 0
  const req = sessEvents[0].req;
  assert.equal(req.recommended, 0);
  assert.deepEqual(await p, { value: "A", auto: true });
  assert.equal(bridge.hold(req.id), false);
  assert.equal(bridge.respond(req.id, { value: "B" }), false);
});

test("无选项时不倒计时(防御:MCP 怪参数),hold 仍可 200", async () => {
  const { bridge, sessEvents } = makeBridge();
  const p = bridge.requestAsk("q", undefined, undefined, { autoDelaySec: 3 });
  assert.equal("autoDelaySec" in sessEvents[0].req, false);
  assert.equal(bridge.hold(sessEvents[0].req.id), true);
  bridge.settleAll();
  await p;
});
