// 决策卡桥(ask_user)单测:纯逻辑层 createAskBridge,不依赖 HTTP/SDK。
// 覆盖:唯一 settle 竞争、24h 兜底(短 ttlMs 等效)、取消语义、410(迟到应答)、settleAll 生命周期、快照结构。
import test from "node:test";
import assert from "node:assert/strict";
import { createAskBridge } from "../lib.mjs";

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
  assert.equal(req.id.length > 0, true);
  assert.equal(globalEvents[0].t, "ui_request");
  assert.equal(globalEvents[0].id, "s1");
  assert.equal(globalEvents[0].reqId, req.id);
  assert.equal(globalEvents[0].title, "用哪个方案?");
  assert.equal(bridge.pending.size, 1);
  bridge.settleAll(); // 清理,防句柄泄漏
});

test("选项应答:resolve value,broadcast ui_resolve{value},全局 ui_resolve,pending 清空", async () => {
  const { bridge, sessEvents, globalEvents } = makeBridge();
  const p = bridge.requestAsk("选一个", ["A", "B"]);
  const req = sessEvents[0].req;
  const answered = bridge.respond(req.id, { value: "B" });
  assert.equal(answered, true);
  assert.equal(await p, "B"); // select 契约:文本原样返回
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
  assert.equal(await p, "我自己写的一个方案");
});

test("取消应答:resolve undefined(不是空串),payload 带 cancelled:true", async () => {
  const { bridge, sessEvents } = makeBridge();
  const p = bridge.requestAsk("问题", ["甲", "乙"]);
  const req = sessEvents[0].req;
  bridge.respond(req.id, { cancelled: true });
  assert.equal(await p, undefined);
  assert.equal(sessEvents[1].cancelled, true);
});

test("唯一 settle:两个迟到应答,只有第一个生效,第二个返回 false(HTTP 层 410)", async () => {
  const { bridge, sessEvents } = makeBridge();
  const p = bridge.requestAsk("问题", ["A", "B"]);
  const req = sessEvents[0].req;
  assert.equal(bridge.respond(req.id, { value: "A" }), true);
  assert.equal(bridge.respond(req.id, { value: "B" }), false); // 幂等:迟到应答不得二次 resolve
  assert.equal(await p, "A");
  assert.equal(sessEvents.filter((e) => e.t === "ui_resolve").length, 1);
});

test("24h 兜底:短 ttlMs 等效验证,超时按取消解决", async () => {
  const { bridge, sessEvents } = makeBridge({ ttlMs: 30 });
  const p = bridge.requestAsk("问题", ["A", "B"]);
  const result = await p; // 30ms 兜底触发
  assert.equal(result, undefined); // 超时=取消,不悬挂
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
  assert.equal(await p1, undefined);
  assert.equal(await p2, undefined);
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
  assert.equal(await p, "ok");
});
