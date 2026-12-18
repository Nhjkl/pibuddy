import test from "node:test";
import assert from "node:assert/strict";
import { broadcastSeq } from "../http.mjs";
import { liteAssistant, liteEvent, liteMessages, simplifyMessage } from "../messages.mjs";

const asst = { role: "assistant", text: "答案", toolCalls: [{ id: "c1", name: "bash", preview: "ls" }], thinking: "想", ts: 1, usage: { input: 1 } };

test("liteAssistant: 带文本去 toolCalls/thinking,返回新对象不动源", () => {
  const out = liteAssistant(asst);
  assert.deepEqual(out, { role: "assistant", text: "答案", ts: 1, usage: { input: 1 } });
  assert.notEqual(out, asst);
  assert.equal(asst.toolCalls.length, 1);
  assert.equal(asst.thinking, "想");
});

test("liteAssistant: 只有工具调用/没开口 → null;带中止说明或错误 → 保留", () => {
  assert.equal(liteAssistant({ role: "assistant", text: "", toolCalls: [{ id: "c1" }] }), null);
  assert.equal(liteAssistant(undefined), null);
  assert.deepEqual(liteAssistant({ role: "assistant", text: "", stopReason: "aborted" }), { role: "assistant", text: "", stopReason: "aborted" });
  assert.ok(liteAssistant({ role: "assistant", text: "", errorMessage: "boom" }));
});

test("liteEvent: 思考增量/工具事件丢弃,等级变化与其余事件原样,assistant 去过程", () => {
  assert.equal(liteEvent({ t: "thinking", text: "x" }), null);
  assert.equal(liteEvent({ t: "tool_begin", id: "c1", name: "bash" }), null);
  assert.equal(liteEvent({ t: "toolResult", message: { role: "toolResult" } }), null);
  const lvl = { t: "think_level", level: "high", levels: ["low", "high"] };
  assert.equal(liteEvent(lvl), lvl);
  const delta = { t: "delta", text: "答" };
  assert.equal(liteEvent(delta), delta);
  const ev = { t: "assistant", message: asst, usage: {} };
  const out = liteEvent(ev);
  assert.deepEqual(out, { t: "assistant", usage: {}, message: { role: "assistant", text: "答案", ts: 1, usage: { input: 1 } } });
  assert.equal(out.message.toolCalls, undefined);
  assert.equal(liteEvent({ t: "assistant", message: { role: "assistant", text: "", toolCalls: [] } }), null);
});

test("liteMessages: 丢 toolResult 与空 assistant,user 原样", () => {
  const list = [
    { role: "user", text: "问" },
    { role: "assistant", text: "", toolCalls: [{ id: "c1" }] },
    { role: "toolResult", toolCallId: "c1", text: "out" },
    { role: "assistant", text: "答", toolCalls: [] },
  ];
  const out = liteMessages(list);
  assert.deepEqual(out, [{ role: "user", text: "问" }, { role: "assistant", text: "答" }]);
  assert.equal(out[0], list[0]);
});

test("liteMessages 与 simplifyMessage 输出兼容:SDK 消息经简化后过滤只剩答案", () => {
  const sdk = [
    { role: "user", content: "问", timestamp: 1 },
    { role: "assistant", content: [{ type: "toolCall", id: "c1", name: "bash", arguments: {} }], timestamp: 2 },
    { role: "toolResult", toolCallId: "c1", toolName: "bash", content: "out", timestamp: 3 },
    { role: "assistant", content: [{ type: "text", text: "答" }], timestamp: 4, stopReason: "stop" },
  ].map(simplifyMessage);
  assert.deepEqual(liteMessages(sdk), [{ role: "user", text: "问", ts: 1 }, { role: "assistant", text: "答", ts: 4 }]);
});

test("broadcastSeq: lite 订阅者只收过滤后的事件,seq 与普通订阅者一致", () => {
  const full = [], lite = [];
  const holder = { seq: 0, clients: [{ write: (l) => full.push(l) }, { lite: true, write: (l) => lite.push(l) }] };
  broadcastSeq(holder, { t: "thinking", text: "想" });
  broadcastSeq(holder, { t: "delta", text: "答" });
  broadcastSeq(holder, { t: "assistant", message: asst });
  broadcastSeq(holder, { t: "tool_begin", id: "c1" });
  const seqs = (arr) => arr.map((l) => JSON.parse(l.slice(6)).seq);
  assert.deepEqual(seqs(full), [1, 2, 3, 4]);
  assert.deepEqual(seqs(lite), [2, 3]);
  assert.deepEqual(JSON.parse(lite[0].slice(6)), { t: "delta", text: "答", seq: 2 });
  const a = JSON.parse(lite[1].slice(6));
  assert.equal(a.message.toolCalls, undefined);
  assert.equal(asst.toolCalls.length, 1); // 源对象未被改写
});
