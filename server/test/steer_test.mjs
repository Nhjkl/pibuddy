// 主聊天插话标记:runPrompt(steer) 入队即 steerFrame 包框架 → 交付时 message_end 按 framed
// 队首逐字比对命中 → stripSteerFrame 剥回原文,m.steer/m.text=原文随 user 广播下发(回显仍见原文)
// + pibuddy:steer custom 条目存原文落 jsonl(SDK user 条目存 framed 全文)→ 重载历史
// simplifiedMessages 按 steers 账本(getBranch custom 条目)回标:旧会话原文对原文,新会话剥壳后比对;
// agent_settled 清空未送达队列
import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createAssistantMessageEventStream } from "@earendil-works/pi-ai";
import { createSessionCore, deliverSteer } from "../sessions.mjs";
import { liteMessages, simplifyMessage, steerFrame, extractText } from "../messages.mjs";
import { requeue } from "../session_routes.mjs";

function makeCore() {
  return createSessionCore({
    config: { defaultCwd: os.tmpdir(), tempCwd: os.tmpdir(), idleTtlMs: 60_000, sweepIntervalMs: 60_000 },
    getModelRuntime: () => null,
  });
}

const mkUser = (text, ts) => ({ role: "user", content: text, timestamp: ts });

// ---------- deliverSteer:交付判定纯函数(入队即 framed,比对/剥壳都按 framed 走) ----------

test("deliverSteer: framed 队首同文本命中 → 剥壳标 steer、m.text=原文、账本/条目存原文、队首移出", () => {
  const calls = [];
  const raw = "看下 index.ts";
  const framed = steerFrame(raw);
  const entry = { steeringQueue: [framed], sm: { appendCustomEntry: (t, d) => calls.push([t, d]) } };
  const message = { role: "user", content: [{ type: "text", text: framed }] };
  const m = simplifyMessage(message);
  assert.equal(deliverSteer(entry, message, m), true);
  assert.equal(m.steer, true);
  assert.equal(m.text, raw); // 回显/落盘都是剥壳后的原文
  assert.deepEqual(entry.steers, [raw]);
  assert.deepEqual(calls, [["pibuddy:steer", { text: raw }]]);
  assert.deepEqual(entry.steeringQueue, []);
});

test("deliverSteer: 裸原文 ≠ framed 队首不标不动;首轮 prompt 等非队首文本不动;空队列不标;无 sm 不炸", () => {
  const calls = [];
  const framed = steerFrame("真插话");
  const entry = { steeringQueue: [framed], sm: { appendCustomEntry: (t, d) => calls.push([t, d]) } };
  // 裸原文与 framed 队首逐字不等:不标、不落盘、队列原样(严格相等是比对唯一口径)
  const m = simplifyMessage({ role: "user", content: "真插话" });
  assert.equal(deliverSteer(entry, { role: "user", content: "真插话" }, m), false);
  assert.equal("steer" in m, false);
  assert.deepEqual(entry.steeringQueue, [framed]);
  assert.deepEqual(calls, []);
  const m2 = simplifyMessage({ role: "user", content: "帮我修这个 bug" });
  assert.equal(deliverSteer(entry, { role: "user", content: "帮我修这个 bug" }, m2), false);
  assert.equal("steer" in m2, false);
  const m3 = simplifyMessage({ role: "user", content: "真插话" });
  assert.equal(deliverSteer({ steeringQueue: [] }, { role: "user", content: "真插话" }, m3), false);
  assert.equal("steer" in m3, false);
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

test("simplifiedMessages: 会话内 framed 文本 + 账本原文 → 剥壳回标、文本还原文,二次调用幂等", () => {
  const core = makeCore();
  const raw = "中途插话";
  const entry = {
    s: { messages: [mkUser("开场提问", 1), mkUser(steerFrame(raw), 2)] },
    sm: {
      getBranch: () => [{ type: "custom", customType: "pibuddy:steer", data: { text: raw } }],
    },
  };
  const out = core.simplifiedMessages(entry);
  assert.deepEqual(
    out.map((m) => [m.text, m.steer === true]),
    [["开场提问", false], [raw, true]], // framed 剥回原文
  );
  assert.deepEqual(entry.steers, [raw]);
  // 简化缓存复用同一对象:剥壳后的第二次调用走「原文对原文」分支,标记不重不乱
  assert.deepEqual(
    core.simplifiedMessages(entry).map((m) => [m.text, m.steer === true]),
    [["开场提问", false], [raw, true]],
  );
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
    const p2 = core.runPrompt(id, "插话内容", true); // isStreaming → steer 模式:入队(即包框架)+ SDK steer

    // 仍在第 1 轮:开场提问的 user 回显已立即下发(无 steer),插话尚未交付;队首是 framed 全文
    assert.deepEqual(entry.steeringQueue, [steerFrame("插话内容")]);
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

    // (a2) SDK 侧:插话 user 消息落的是 framed 全文(模型看到框架,历史剥壳比对的前提)
    assert.ok(
      entry.s.messages.filter((m) => m?.role === "user").map((m) => extractText(m.content)).includes(steerFrame("插话内容")),
    );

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

// ---------- requeue:abort/撤回后摘下队列的原样续跑(session_routes 纯函数,runPrompt 注入) ----------

test("requeue: 空闲分支 steering 剥壳降级为普通 runPrompt(落原文、不带 steer 旗标),followUp 原样", () => {
  const calls = [];
  async function runPrompt(id, text, steer) { calls.push([id, text, steer]); } // 真 runPrompt 是 async,返回 Promise
  const raw = "看下 index.ts";
  const entry = { s: { isStreaming: false } };
  requeue(entry, "s1", { steering: [steerFrame(raw)], followUp: ["排队消息"] }, runPrompt);
  // 空闲续跑没有插话语境:steering 项剥壳落原文;steer 旗标不传(undefined)→ 真 runPrompt
  // 判定 mode = followUp → streamingBehavior followUp,按普通发送跑
  assert.deepEqual(calls, [["s1", raw, undefined], ["s1", "排队消息", undefined]]);
  assert.equal(entry.steeringQueue, undefined); // 空闲分支不碰插话账本
});

test("requeue: 流式分支账本覆盖式重建(新数组不共享引用)+ steer/followUp 逐条原样回填", () => {
  const steered = [], followed = [];
  const q = { steering: [steerFrame("插话一"), steerFrame("插话二")], followUp: ["排队一", "排队二"] };
  const entry = {
    s: { isStreaming: true, steer: async (t) => { steered.push(t); }, followUp: async (t) => { followed.push(t); } }, // 真 steer/followUp 返回 Promise
    steeringQueue: ["上一轮残留"],
  };
  requeue(entry, "s1", q, () => { throw new Error("流式分支不应走空闲续跑"); });
  // 覆盖式重建:agent_settled 已清空账本(abort 路径)/撤回路径账本还是旧批次,须整体替换而非追加;
  // 新数组,不与被摘的 q.steering 共享引用,两表此后独立演化
  assert.deepEqual(entry.steeringQueue, [q.steering[0], q.steering[1]]);
  assert.ok(entry.steeringQueue !== q.steering);
  assert.deepEqual(steered, q.steering); // SDK 队列存 framed 全文,原样回填(不剥壳)
  assert.deepEqual(followed, q.followUp);
});

test("requeue: 卸载竞态下 steer/followUp/runPrompt 的 rejection 被吞,不产生 unhandled rejection", async () => {
  const boom = () => Promise.reject(new Error("disposed"));
  requeue({ s: { isStreaming: true, steer: boom, followUp: boom } }, "s1", { steering: ["a"], followUp: ["b"] }, boom);
  requeue({ s: { isStreaming: false } }, "s1", { steering: ["a"], followUp: ["b"] }, boom);
  await new Promise((r) => setTimeout(r, 20)); // 留 rejection 传播窗口:未吞会崩整个测试进程
});

// ---------- runPrompt: steer 入队后 prompt 抛错的账本兜底 ----------

test("runPrompt: steer 模式 prompt 抛错 → 账本末位 framed 摘除;非末位/非 steer 模式不动", async () => {
  const core = makeCore();
  const errs = [];
  const entry = {
    s: { isStreaming: true, prompt: async () => { throw new Error("compaction in progress"); } },
    clients: new Set([{ write: (l) => { if (l.includes('"t":"error"')) errs.push(JSON.parse(l.slice(6)).message); } }]),
    seq: 0, prompting: false, used: 0,
  };
  core.live.set("t1", entry); // 假 entry 直入 live 表,不建真 SDK 会话

  // (1) steer 抛错:framed 永不交付,居末位则摘除,不占队首死挡后续插话比对
  await core.runPrompt("t1", "插话", true);
  assert.deepEqual(entry.steeringQueue, []);
  assert.deepEqual(errs, ["compaction in progress"]); // 错误随 error 帧下发,不裸抛
  assert.equal(entry.prompting, false);

  // (2) 队首已有未交付插话:只摘本次的末位,早先的保留
  entry.steeringQueue = [steerFrame("早先的插话")];
  await core.runPrompt("t1", "再来一条", true);
  assert.deepEqual(entry.steeringQueue, [steerFrame("早先的插话")]);

  // (3) 抛错时 framed 已非末位(身后又压入新插话):不摘,防误删别人的队尾
  entry.steeringQueue = []; // 清掉 (2) 的残留,单看本场景
  entry.s.prompt = async () => {
    entry.steeringQueue.push(steerFrame("后压入的插话"));
    throw new Error("boom");
  };
  await core.runPrompt("t1", "会抛错的插话", true);
  assert.deepEqual(entry.steeringQueue, [steerFrame("会抛错的插话"), steerFrame("后压入的插话")]);

  // (4) 非 steer 模式(followUp):不入账本,抛错完全不动
  entry.steeringQueue = [steerFrame("已有插话")];
  entry.s.prompt = async () => { throw new Error("boom"); };
  await core.runPrompt("t1", "普通排队消息");
  assert.deepEqual(entry.steeringQueue, [steerFrame("已有插话")]);
});

// ---------- deliverSteer: 同文本连续插话与 / 前缀插话 ----------

test("deliverSteer: 同文本连续两条逐条命中;/ 开头与 /skill: 前缀 framed 逐字命中并剥回原文", () => {
  // 同文本两条 framed 入账本:交付第一条后队首滑到第二条,同文本仍逐字命中
  const raw = "同一条插话";
  const framed = steerFrame(raw);
  const entry = { steeringQueue: [framed, framed] };
  const deliver = () => {
    const m = simplifyMessage({ role: "user", content: [{ type: "text", text: framed }] });
    return deliverSteer(entry, { role: "user", content: [{ type: "text", text: framed }] }, m) && m;
  };
  const m1 = deliver();
  assert.deepEqual(entry.steeringQueue, [framed]);
  const m2 = deliver();
  assert.deepEqual(entry.steeringQueue, []);
  assert.deepEqual(entry.steers, [raw, raw]); // 账本两条同文原文都在
  assert.equal(m1.text, raw);
  assert.equal(m2.text, raw);

  // / 开头与 /skill: 前缀:框架指令在前保证整段不以 / 开头(SDK 不会当扩展命令/skill 展开改写文本),
  // 入队与交付逐字一致 → 照常命中;剥壳后原文原样保留前导 /
  for (const cmd of ["/compact 一下", "/skill:commit 提交一下"]) {
    const f = steerFrame(cmd);
    assert.ok(!f.startsWith("/")); // 框架不变式:整段不以 / 开头
    const e = { steeringQueue: [f] };
    const m = simplifyMessage({ role: "user", content: f });
    assert.equal(deliverSteer(e, { role: "user", content: f }, m), true);
    assert.equal(m.text, cmd);
    assert.deepEqual(e.steeringQueue, []);
  }
});
