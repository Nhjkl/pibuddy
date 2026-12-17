// 主聊天插话标记:runPrompt(steer) 入队 → 交付时 message_end 按队首文本命中 →
// m.steer 随 user 广播下发 + pibuddy:steer custom 条目落 jsonl → 重载历史 simplifiedMessages 按
// steers 账本(getBranch custom 条目)顺序回标;agent_settled 清空未送达队列
import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createAssistantMessageEventStream } from "@earendil-works/pi-ai";
import { createSessionCore, deliverSteer } from "../sessions.mjs";
import { liteMessages, simplifyMessage } from "../messages.mjs";

function makeCore() {
  return createSessionCore({
    config: { defaultCwd: os.tmpdir(), tempCwd: os.tmpdir(), idleTtlMs: 60_000, sweepIntervalMs: 60_000 },
    getModelRuntime: () => null,
  });
}

const mkUser = (text, ts) => ({ role: "user", content: text, timestamp: ts });

// ---------- deliverSteer:交付判定纯函数 ----------

test("deliverSteer: 队首同文本命中 → 标 steer + steers 账本 + pibuddy:steer 条目 + 队首移出", () => {
  const calls = [];
  const entry = { steeringQueue: ["看下 index.ts"], sm: { appendCustomEntry: (t, d) => calls.push([t, d]) } };
  const message = { role: "user", content: [{ type: "text", text: "看下 index.ts" }] };
  const m = simplifyMessage(message);
  assert.equal(deliverSteer(entry, message, m), true);
  assert.equal(m.steer, true);
  assert.deepEqual(entry.steers, ["看下 index.ts"]);
  assert.deepEqual(calls, [["pibuddy:steer", { text: "看下 index.ts" }]]);
  assert.deepEqual(entry.steeringQueue, []);
});

test("deliverSteer: 首轮 prompt 等非队首文本不标,队列不动;空队列不标;无 sm 不炸", () => {
  const calls = [];
  const entry = { steeringQueue: ["真插话"], sm: { appendCustomEntry: (t, d) => calls.push([t, d]) } };
  const m = simplifyMessage({ role: "user", content: "帮我修这个 bug" });
  assert.equal(deliverSteer(entry, { role: "user", content: "帮我修这个 bug" }, m), false);
  assert.equal("steer" in m, false);
  assert.deepEqual(entry.steeringQueue, ["真插话"]);
  assert.deepEqual(calls, []);
  const m2 = simplifyMessage({ role: "user", content: "真插话" });
  assert.equal(deliverSteer({ steeringQueue: [] }, { role: "user", content: "真插话" }, m2), false);
  assert.equal("steer" in m2, false);
  assert.equal(deliverSteer({ steeringQueue: ["x"] }, { role: "user", content: "x" }, simplifyMessage({ role: "user", content: "x" })), true);
});

// ---------- simplifiedMessages:历史回标 ----------

test("simplifiedMessages: getBranch 的两条 pibuddy:steer 按序回标,lite 透传,二次调用标记保持", () => {
  const core = makeCore();
  const entry = {
    s: { messages: [mkUser("开场提问", 1), mkUser("中途插话一", 2), mkUser("中途插话二", 3)] },
    sm: {
      getBranch: () => [
        { type: "custom", customType: "pibuddy:steer", data: { text: "中途插话一" } },
        { type: "custom", customType: "pibuddy:steer", data: { text: "中途插话二" } },
      ],
    },
  };
  const out = core.simplifiedMessages(entry);
  assert.deepEqual(
    out.map((m) => [m.text, m.steer === true]),
    [["开场提问", false], ["中途插话一", true], ["中途插话二", true]],
  );
  assert.deepEqual(
    liteMessages(out).filter((m) => m.role === "user").map((m) => m.steer === true),
    [false, true, true],
  );
  assert.deepEqual(entry.steers, ["中途插话一", "中途插话二"]);
  assert.equal(core.simplifiedMessages(entry)[1].steer, true); // 简化缓存复用:标记保持
});

test("simplifiedMessages: 无 sm / getBranch 抛异常 → 按无插话处理;已有 steers 账本时不读 sm", () => {
  const core = makeCore();
  assert.deepEqual(core.simplifiedMessages({ s: { messages: [mkUser("x", 1)] } }).map((m) => "steer" in m), [false]);
  const thrown = {
    s: { messages: [mkUser("x", 1)] },
    sm: { getBranch: () => { throw new Error("boom"); } },
  };
  assert.deepEqual(core.simplifiedMessages(thrown).map((m) => "steer" in m), [false]);
  const preset = { s: { messages: [mkUser("插话", 1)] }, steers: ["插话"] };
  assert.equal(core.simplifiedMessages(preset)[0].steer, true);
});

// ---------- 真实会话集成:入队 → 交付标记 + 落盘 → settle 清队列 ----------

const FAKE_MODEL = { provider: "test", id: "fake", api: "test", name: "Fake", contextWindow: 128_000, maxTokens: 8192 };

function fakeStream(text) {
  const stream = createAssistantMessageEventStream();
  queueMicrotask(() => {
    stream.push({ type: "start", partial: { role: "assistant", content: [], api: "test", provider: "test", model: "fake", timestamp: Date.now() } });
    stream.push({ type: "text_start", partial: { type: "text", text: "" } });
    stream.push({ type: "text_delta", delta: text, partial: { type: "text", text } });
    stream.push({ type: "text_end", partial: { type: "text", text } });
    stream.push({
      type: "done", reason: "stop",
      message: { role: "assistant", content: [{ type: "text", text }], api: "test", provider: "test", model: "fake", usage: { input: 1, output: 1, cacheRead: 0, cacheWrite: 0, totalTokens: 2 }, stopReason: "stop", timestamp: Date.now() },
    });
  });
  return stream;
}

async function waitFor(fn, ms = 5000) {
  const start = Date.now();
  while (!fn()) {
    if (Date.now() - start > ms) throw new Error("waitFor timeout");
    await new Promise((r) => setTimeout(r, 10));
  }
}

test("真实会话:插话交付时广播带 steer、落 pibuddy:steer 条目、settle 清 steeringQueue", async () => {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), "pibuddy-steer-"));
  const saved = process.env.PI_CODING_AGENT_DIR;
  process.env.PI_CODING_AGENT_DIR = path.join(base, "agent"); // 密封:不加载用户扩展/技能
  let core = null;
  try {
    core = createSessionCore({
      config: { defaultCwd: base, tempCwd: base, idleTtlMs: 30 * 60_000, sweepIntervalMs: 60_000 },
      getModelRuntime: () => ({ getAvailableSnapshot: () => [], checkAuth: async () => true, hasConfiguredAuth: () => true }),
    });
    const { id } = await core.open({ cwd: base });
    const entry = core.live.get(id);
    entry.sm.appendSessionInfo("预置名"); // 已命名 → settle 后 autoName 直接跳过,不碰真网络
    await entry.s.setModel(FAKE_MODEL);

    // 第 1 轮流式挂起,给插话留交付窗口;第 2 轮(插话的回答)正常流完
    let release;
    const gate = new Promise((r) => (release = r));
    let calls = 0;
    entry.s.agent.streamFunction = async (model, context, options) => {
      calls++;
      if (calls === 1) { await gate; return fakeStream("好的"); }
      return fakeStream("插话的回答");
    };

    const frames = [];
    entry.clients.add({ write: (l) => frames.push(l) });

    const p1 = core.runPrompt(id, "第一个问题");
    await waitFor(() => calls === 1);
    assert.equal(entry.s.isStreaming, true);
    const p2 = core.runPrompt(id, "插话内容", true); // isStreaming → steer 模式:入队 + SDK steer

    // 仍在第 1 轮:开场提问的 user 回显已立即下发(无 steer),插话尚未交付
    assert.deepEqual(entry.steeringQueue, ["插话内容"]);
    assert.deepEqual(
      frames.filter((l) => l.includes('"t":"user"')).map((l) => { const m = JSON.parse(l.slice(6)).message; return [m.text, m.steer === true]; }),
      [["第一个问题", false]],
    );
    release();
    await p1;
    await p2;
    await waitFor(() => entry.settledAt > 0);
    assert.deepEqual(entry.steeringQueue, []); // (c) settle 后队列清空

    // (a) 交付:user 帧只有插话带 steer:true;开场提问不带
    const users = frames.filter((l) => l.includes('"t":"user"')).map((l) => JSON.parse(l.slice(6)).message);
    assert.equal(users.length, 2);
    assert.deepEqual(users.map((m) => [m.text, m.steer === true]), [["第一个问题", false], ["插话内容", true]]);

    // (b) 落盘:pibuddy:steer custom 条目在 branch 上,历史回标正确
    assert.deepEqual(entry.steers, ["插话内容"]);
    assert.deepEqual(
      entry.sm.getBranch().filter((e) => e.type === "custom" && e.customType === "pibuddy:steer").map((e) => e.data.text),
      ["插话内容"],
    );
    const hist = core.simplifiedMessages(entry);
    assert.equal(hist.find((m) => m.text === "第一个问题")?.steer, undefined);
    assert.equal(hist.find((m) => m.text === "插话内容")?.steer, true);
  } finally {
    process.env.PI_CODING_AGENT_DIR = saved;
    try { core?.settleAndDisposeAll(); } catch {}
    fs.rmSync(base, { recursive: true, force: true });
  }
});
