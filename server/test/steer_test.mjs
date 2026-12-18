// 主聊天插话标记:runPrompt(steer) 经插话账本入队(push 生成 id 并包框架,SDK 收到/落盘的都是 framed 全文)
// → 交付时 message_end 按 frame 里的插话 id 与账本队首 id 相等判定(正文被改也认得住)→ 命中由账本返回原文,
// m.steer/m.text=原文随 user 广播下发(回显仍见原文)+ pibuddy:steer custom 条目存 {id,text} 落 jsonl
// → 重载历史 simplifiedMessages 按 id 回标(不依赖账本与消息的相对顺序);旧会话条目/帧无 id,仍按文本顺序回标;
// agent_settled 清空未送达账本
import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createAssistantMessageEventStream } from "@earendil-works/pi-ai";
import { createSessionCore, deliverSteer } from "../sessions.mjs";
// 统一走 messages.mjs 转出面 import,钉住转发契约(实现都在 ../steer_delivery.mjs)
import { liteMessages, simplifyMessage, steerFrame, stripSteerFrame, steerIdOf, newSteerId, STEER_MARK, createSteerLedger, extractText } from "../messages.mjs";
import { requeue } from "../session_routes.mjs";

function makeCore() {
  return createSessionCore({
    config: { defaultCwd: os.tmpdir(), tempCwd: os.tmpdir(), idleTtlMs: 60_000, sweepIntervalMs: 60_000 },
    getModelRuntime: () => null,
  });
}

const mkUser = (text, ts) => ({ role: "user", content: text, timestamp: ts });

// ---------- deliverSteer:交付判定纯函数(入队即账本 push 包框架嵌 id,按 id 与队首判定) ----------

test("deliverSteer: 账本队首同 id 命中 → 标 steer、m.text=账本原文、账本/条目存 {id,text}、队首移出", () => {
  const calls = [];
  const raw = "看下 index.ts";
  const q = createSteerLedger();
  const framed = q.push(raw); // 生成 id 并包框架
  const id = steerIdOf(framed);
  assert.match(id, /^[0-9a-f]{8}$/);
  const entry = { steeringQueue: q, sm: { appendCustomEntry: (t, d) => calls.push([t, d]) } };
  const message = { role: "user", content: [{ type: "text", text: framed }] };
  const m = simplifyMessage(message);
  assert.equal(deliverSteer(entry, message, m), true);
  assert.equal(m.steer, true);
  assert.equal(m.text, raw); // 回显/落盘都是账本里的原文
  assert.deepEqual(entry.steers, [{ id, text: raw }]);
  assert.deepEqual(calls, [["pibuddy:steer", { id, text: raw }]]);
  assert.deepEqual(entry.steeringQueue.queue, []);
});

test("deliverSteer: 同 id 正文被改仍命中,raw 取账本原文(SDK 万一改写正文不影响判定)", () => {
  const raw = "看下 index.ts";
  const q = createSteerLedger();
  const framed = q.push(raw);
  const id = steerIdOf(framed);
  // 指令行与正文都被换掉、只留 id 行的 frame:判定只认 id
  const altered = `指令被换\n${STEER_MARK}\n#pibuddy-steer:${id}\n被改过的正文`;
  assert.notEqual(altered, framed);
  const entry = { steeringQueue: q };
  const m = simplifyMessage({ role: "user", content: altered });
  assert.equal(deliverSteer(entry, { role: "user", content: altered }, m), true);
  assert.equal(m.text, raw); // 返回账本原文,不是 message 里的文本
  assert.deepEqual(entry.steers, [{ id, text: raw }]);
  assert.deepEqual(entry.steeringQueue.queue, []);
});

test("deliverSteer: 不同 id 同正文不命中;无 id 行旧 frame 不命中;裸原文/非队首文本/空账本不命中;无 sm 不炸", () => {
  const calls = [];
  const q = createSteerLedger();
  const framed = q.push("真插话");
  const id = steerIdOf(framed);
  const entry = { steeringQueue: q, sm: { appendCustomEntry: (t, d) => calls.push([t, d]) } };
  // 同正文、不同 id:id 对不上队首,不 shift、不标、不落盘
  const other = steerFrame("真插话", "deadbeef");
  const m = simplifyMessage({ role: "user", content: other });
  assert.equal(deliverSteer(entry, { role: "user", content: other }, m), false);
  assert.equal("steer" in m, false);
  // 旧式无 id 行 frame(现版 push 不会再产生,防御):永不命中
  const legacyFramed = steerFrame("真插话");
  const m2 = simplifyMessage({ role: "user", content: legacyFramed });
  assert.equal(deliverSteer(entry, { role: "user", content: legacyFramed }, m2), false);
  assert.equal("steer" in m2, false);
  // 裸原文(首轮 prompt 等)无 id:永不命中
  const m3 = simplifyMessage({ role: "user", content: "真插话" });
  assert.equal(deliverSteer(entry, { role: "user", content: "真插话" }, m3), false);
  assert.equal("steer" in m3, false);
  // 非队首文本
  const m4 = simplifyMessage({ role: "user", content: "帮我修这个 bug" });
  assert.equal(deliverSteer(entry, { role: "user", content: "帮我修这个 bug" }, m4), false);
  assert.equal("steer" in m4, false);
  assert.deepEqual(calls, []); // 以上全不落盘
  assert.deepEqual(entry.steeringQueue.queue, [framed]); // 队列原样
  // 空账本不命中;命中路径无 sm 不炸
  const m5 = simplifyMessage({ role: "user", content: framed });
  assert.equal(deliverSteer({ steeringQueue: createSteerLedger() }, { role: "user", content: framed }, m5), false);
  const e6 = { steeringQueue: q }; // 命中路径无 sm 不炸
  const m6 = simplifyMessage({ role: "user", content: framed });
  assert.equal(deliverSteer(e6, { role: "user", content: framed }, m6), true); // sanity:原样仍命中
  assert.deepEqual(e6.steers, [{ id, text: "真插话" }]);
});

// ---------- steerFrame/stripSteerFrame/steerIdOf:frame 格式与剥壳 ----------

test("steerFrame/stripSteerFrame/steerIdOf: 有/无 id 行两种 frame 往返一致;原文含 STEER_MARK 不受影响;非法输入原样/null", () => {
  const raw = "看下 index.ts";
  // 旧式(无 id 行):行为与从前一致
  const old = steerFrame(raw);
  assert.equal(stripSteerFrame(old), raw);
  assert.equal(steerIdOf(old), null);
  // 新式(带 id):marker 行后多一行 id 行,strip 剥净,steerIdOf 取出
  const id = "abcd1234";
  const framed = steerFrame(raw, id);
  assert.ok(framed.includes(`#pibuddy-steer:${id}\n${raw}`));
  assert.equal(stripSteerFrame(framed), raw);
  assert.equal(steerIdOf(framed), id);
  // 原文里再出现 STEER_MARK:indexOf 认首个 marker,原文原样往返(两种 frame 都验证)
  const tricky = `前\n${STEER_MARK}\n后`;
  assert.equal(stripSteerFrame(steerFrame(tricky)), tricky);
  assert.equal(stripSteerFrame(steerFrame(tricky, id)), tricky);
  assert.equal(steerIdOf(steerFrame(tricky, id)), id);
  // 非法输入:非 string 原样返回;无 marker 原样;空 id → null
  assert.equal(stripSteerFrame(null), null);
  assert.equal(stripSteerFrame("普通首轮 prompt"), "普通首轮 prompt");
  assert.equal(steerIdOf(null), null);
  assert.equal(steerIdOf("普通首轮 prompt"), null);
  assert.equal(steerIdOf(`${STEER_MARK}\n#pibuddy-steer:\nx`), null);
  assert.match(newSteerId(), /^[0-9a-f]{8}$/);
});

// ---------- simplifiedMessages:历史回标 ----------

test("simplifiedMessages: 旧会话 getBranch 无 id 条目按文本顺序回标,lite 透传,二次调用标记保持", () => {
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
  assert.deepEqual(entry.steers, [{ text: "中途插话一" }, { text: "中途插话二" }]);
  assert.equal(core.simplifiedMessages(entry)[1].steer, true); // 简化缓存复用:标记保持
});

test("simplifiedMessages: 会话内 framed 文本 + 账本 {id,text} → 按 id 回标、文本还原文,二次调用幂等", () => {
  const core = makeCore();
  const raw = "中途插话";
  const id = newSteerId();
  const framed = steerFrame(raw, id);
  const entry = {
    s: { messages: [mkUser("开场提问", 1), mkUser(framed, 2)] },
    sm: {
      getBranch: () => [{ type: "custom", customType: "pibuddy:steer", data: { id, text: raw } }],
    },
  };
  const out = core.simplifiedMessages(entry);
  assert.deepEqual(
    out.map((m) => [m.text, m.steer === true]),
    [["开场提问", false], [raw, true]], // 按 id 认出并剥回原文
  );
  assert.deepEqual(entry.steers, [{ id, text: raw }]);
  // 简化缓存复用同一对象:剥壳后的第二次调用认不出 marker(已写回原文),标记不重不乱
  assert.deepEqual(
    core.simplifiedMessages(entry).map((m) => [m.text, m.steer === true]),
    [["开场提问", false], [raw, true]],
  );
});

test("simplifiedMessages: id 优先回标不依赖账本与消息的相对顺序,与插话同文的普通消息不误标", () => {
  const core = makeCore();
  const a = "aaaa1111", b = "bbbb2222";
  const rawA = "插话甲", rawB = "插话乙";
  const entry = {
    // 消息顺序 frame(b) → 普通 → frame(a) → 与插话同文的普通消息;账本分支顺序却是 a 在前 b 在后
    s: { messages: [mkUser("你好", 1), mkUser(steerFrame(rawB, b), 2), mkUser(steerFrame(rawA, a), 3), mkUser(rawA, 4)] },
    sm: {
      getBranch: () => [
        { type: "custom", customType: "pibuddy:steer", data: { id: a, text: rawA } },
        { type: "custom", customType: "pibuddy:steer", data: { id: b, text: rawB } },
      ],
    },
  };
  const expected = [["你好", false], [rawB, true], [rawA, true], [rawA, false]]; // 末条同文普通消息不标
  assert.deepEqual(
    core.simplifiedMessages(entry).map((m) => [m.text, m.steer === true]),
    expected,
  );
  assert.deepEqual( // 二次幂等:剥壳已写回缓存对象,再跑不重标不错位
    core.simplifiedMessages(entry).map((m) => [m.text, m.steer === true]),
    expected,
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
  const preset = { s: { messages: [mkUser("插话", 1)] }, steers: [{ text: "插话" }] }; // 旧会话形态(无 id)
  assert.equal(core.simplifiedMessages(preset)[0].steer, true);
});

// ---------- 真实会话集成:入队 → 交付标记 + 落盘 → settle 清账本 ----------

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

test("真实会话:插话交付时广播带 steer、落带 id 的 pibuddy:steer 条目、settle 清账本", async () => {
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
    const p2 = core.runPrompt(id, "插话内容", true); // isStreaming → steer 模式:账本 push(生成 id)+ SDK steer

    // 仍在第 1 轮:开场提问的 user 回显已立即下发(无 steer),插话尚未交付;账本队首是带 id 的 framed 全文
    const framed = entry.steeringQueue.queue[0];
    const steerId = steerIdOf(framed);
    assert.match(steerId, /^[0-9a-f]{8}$/);
    assert.equal(entry.steeringQueue.length, 1);
    assert.equal(stripSteerFrame(framed), "插话内容");
    assert.deepEqual(
      frames.filter((l) => l.includes('"t":"user"')).map((l) => { const m = JSON.parse(l.slice(6)).message; return [m.text, m.steer === true]; }),
      [["第一个问题", false]],
    );
    release();
    await p1;
    await p2;
    await waitFor(() => entry.settledAt > 0);
    assert.deepEqual(entry.steeringQueue.queue, []); // (c) settle 后账本清空

    // (a) 交付:user 帧只有插话带 steer:true;开场提问不带
    const users = frames.filter((l) => l.includes('"t":"user"')).map((l) => JSON.parse(l.slice(6)).message);
    assert.equal(users.length, 2);
    assert.deepEqual(users.map((m) => [m.text, m.steer === true]), [["第一个问题", false], ["插话内容", true]]);

    // (a2) SDK 侧:插话 user 消息落的是 framed 全文(含 id 行;模型看到框架,历史按 id 回标的前提)
    assert.ok(
      entry.s.messages.filter((m) => m?.role === "user").map((m) => extractText(m.content)).includes(framed),
    );

    // (b) 落盘:pibuddy:steer custom 条目在 branch 上,带交付时的 id,历史回标正确
    assert.deepEqual(entry.steers, [{ id: steerId, text: "插话内容" }]);
    assert.deepEqual(
      entry.sm.getBranch().filter((e) => e.type === "custom" && e.customType === "pibuddy:steer").map((e) => e.data),
      [{ id: steerId, text: "插话内容" }],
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
  requeue(entry, "s1", { steering: [steerFrame(raw, "abcd1234")], followUp: ["排队消息"] }, runPrompt);
  // 空闲续跑没有插话语境:steering 项剥壳落原文(带 id 行的 frame 也剥净);steer 旗标不传(undefined)
  // → 真 runPrompt 判定 mode = followUp → streamingBehavior followUp,按普通发送跑
  assert.deepEqual(calls, [["s1", raw, undefined], ["s1", "排队消息", undefined]]);
  assert.equal(entry.steeringQueue, undefined); // 空闲分支不碰插话账本
});

test("requeue: 流式分支账本覆盖式重建(不共享引用,id→原文映射保留)+ steer/followUp 逐条原样回填", () => {
  const steered = [], followed = [];
  const tmp = createSteerLedger();
  const f1 = tmp.push("插话一"); // 生产队列全经 push 产生:framed 带 id 行
  const f2 = tmp.push("插话二");
  const q = { steering: [f1, f2], followUp: ["排队一", "排队二"] };
  const entry = {
    s: { isStreaming: true, steer: async (t) => { steered.push(t); }, followUp: async (t) => { followed.push(t); } }, // 真 steer/followUp 返回 Promise
    steeringQueue: createSteerLedger(),
  };
  entry.steeringQueue.push("上一轮残留"); // 撤回路径:账本里还是旧批次,重建须覆盖而非追加
  requeue(entry, "s1", q, () => { throw new Error("流式分支不应走空闲续跑"); });
  // 覆盖式重建:agent_settled 已清空账本(abort 路径)/撤回路径账本还是旧批次;新队列不与 q.steering
  // 共享引用,两表此后独立演化;framed 原样进账本(id 行保留)
  assert.deepEqual(entry.steeringQueue.queue, [f1, f2]);
  assert.ok(entry.steeringQueue.queue !== q.steering);
  assert.deepEqual(steered, [f1, f2]); // SDK 队列存 framed 全文,原样回填(不剥壳)
  assert.deepEqual(followed, q.followUp);
  // 重建恢复 id→原文映射:交付判定照常工作
  assert.equal(entry.steeringQueue.deliver({ role: "user", content: [{ type: "text", text: f1 }] }), "插话一");
  assert.deepEqual(entry.steeringQueue.queue, [f2]);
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

  // (1) steer 抛错:framed 永不交付,居末位则摘除,不占队首死挡后续插话判定
  await core.runPrompt("t1", "插话", true);
  assert.deepEqual(entry.steeringQueue.queue, []);
  assert.deepEqual(errs, ["compaction in progress"]); // 错误随 error 帧下发,不裸抛
  assert.equal(entry.prompting, false);

  // (2) 队首已有未交付插话:只摘本次的末位,早先的保留
  const early = entry.steeringQueue.push("早先的插话");
  await core.runPrompt("t1", "再来一条", true);
  assert.deepEqual(entry.steeringQueue.queue, [early]);

  // (3) 抛错时 framed 已非末位(身后又压入新插话):不摘,防误删别人的队尾
  entry.steeringQueue.clear(); // 清掉 (2) 的残留,单看本场景
  entry.s.prompt = async () => {
    entry.steeringQueue.push("后压入的插话");
    throw new Error("boom");
  };
  await core.runPrompt("t1", "会抛错的插话", true);
  const [fMine, fLater] = entry.steeringQueue.queue;
  assert.equal(stripSteerFrame(fMine), "会抛错的插话");
  assert.equal(stripSteerFrame(fLater), "后压入的插话");

  // (4) 非 steer 模式(followUp):不入账本,抛错完全不动
  const kept = entry.steeringQueue.push("已有插话");
  entry.s.prompt = async () => { throw new Error("boom"); };
  await core.runPrompt("t1", "普通排队消息");
  assert.deepEqual(entry.steeringQueue.queue, [fMine, fLater, kept]);
});

// ---------- deliverSteer: 同文本连续插话与 / 前缀插话 ----------

test("deliverSteer: 同文本连续两条按各自 id 逐条命中;/ 开头与 /skill: 前缀 framed 照常命中并剥回原文", () => {
  // 同文本两条先后入账本(id 各异):交付第一条后队首滑到第二条,第二条按自己的 id 命中
  const raw = "同一条插话";
  const q = createSteerLedger();
  const f1 = q.push(raw);
  const f2 = q.push(raw);
  assert.notEqual(steerIdOf(f1), steerIdOf(f2)); // id 各异,同文不混淆
  const entry = { steeringQueue: q };
  const deliver = (framed) => {
    const m = simplifyMessage({ role: "user", content: framed });
    return deliverSteer(entry, { role: "user", content: framed }, m) && m;
  };
  const m1 = deliver(f1);
  assert.deepEqual(entry.steeringQueue.queue, [f2]);
  const m2 = deliver(f2);
  assert.deepEqual(entry.steeringQueue.queue, []);
  assert.deepEqual(entry.steers, [{ id: steerIdOf(f1), text: raw }, { id: steerIdOf(f2), text: raw }]);
  assert.equal(m1.text, raw);
  assert.equal(m2.text, raw);

  // / 开头与 /skill: 前缀:框架指令在前保证整段不以 / 开头(SDK 不会当扩展命令/skill 展开改写文本),
  // frame 原样回传 → 按 id 照常命中;剥壳后原文原样保留前导 /
  for (const cmd of ["/compact 一下", "/skill:commit 提交一下"]) {
    const ledger = createSteerLedger();
    const f = ledger.push(cmd);
    assert.ok(!f.startsWith("/")); // 框架不变式:整段不以 / 开头
    const e = { steeringQueue: ledger };
    const m = simplifyMessage({ role: "user", content: f });
    assert.equal(deliverSteer(e, { role: "user", content: f }, m), true);
    assert.equal(m.text, cmd);
    assert.deepEqual(e.steeringQueue.queue, []);
  }
});
