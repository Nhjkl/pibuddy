// subagents_test.mjs — 子代理纯逻辑:frontmatter 解析 / agent 发现 / 名册与未知 agent / 历史查找 / 摘要
import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { parseAgentMeta, listAgents, resetAgentCache, createSubagentRuntime, findHistoricalRun, toolEvent, assistantParts, applyReply, steerDelivered, EVENT_TEXT_CAP, EVENT_TOOL_CAP, STEER_CAP, RESULT_CAP, steerFrame, parentText, planWorktree, isPathBusy } from "../subagents.mjs";
import { slugify } from "../worktrees.mjs";
import { simplifyMessage, toolTitle } from "../messages.mjs";
import { createSteerLedger } from "../steer_delivery.mjs";
import { createSessionCore } from "../sessions.mjs";
import { createSessionRoutes } from "../session_routes.mjs";
import { tmpDir } from "./helpers.mjs";

test("parseAgentMeta: 完整 frontmatter(name/description/tools 列表/model/thinking)", () => {
  const meta = parseAgentMeta(
    `---\nname: scout\ndescription: 快速侦察\nmodel: bigmodel/glm-5.4\nthinking: high\ntools:\n  - read\n  - grep\n  - bash\n---\n\n正文忽略`,
    "/x/agents/scout.md",
  );
  assert.equal(meta.name, "scout");
  assert.equal(meta.description, "快速侦察");
  assert.deepEqual(meta.tools, ["read", "grep", "bash"]);
  assert.equal(meta.model, "bigmodel/glm-5.4");
  assert.equal(meta.thinking, "high");
  assert.equal(meta.enabled, true);
});

test("parseAgentMeta: tools 逗号单行 + disallowed_tools 剔除 + readonly 锁回只读", () => {
  const meta = parseAgentMeta("---\nname: a\ntools: read, grep, bash, write\ndisallowed-tools: bash\n---", "");
  assert.deepEqual(meta.tools, ["read", "grep", "write"]);
  const ro = parseAgentMeta("---\nname: b\nreadonly: true\ntools: read, bash, write\n---", "");
  assert.deepEqual(ro.tools, ["read"]);
});

test("parseAgentMeta: 无 frontmatter 用文件名;enabled:false 不启用", () => {
  assert.equal(parseAgentMeta("no frontmatter", "/x/agents/pinger.md").name, "pinger");
  assert.equal(parseAgentMeta("---\nname: off\nenabled: false\n---", "").enabled, false);
});

test("listAgents: 用户级 + 项目级(同名用户级优先)", (t) => {
  const agentDir = tmpDir(t, "pibuddy-agents");
  const cwd = tmpDir(t, "pibuddy-agents");
  fs.mkdirSync(path.join(agentDir, "agents"), { recursive: true });
  fs.mkdirSync(path.join(cwd, ".pi", "agents"), { recursive: true });
  fs.writeFileSync(path.join(agentDir, "agents", "scout.md"), "---\nname: scout\ndescription: 全局侦察\n---");
  fs.writeFileSync(path.join(agentDir, "agents", "dup.md"), "---\nname: dup\ndescription: 全局版\n---");
  fs.writeFileSync(path.join(cwd, ".pi", "agents", "dup.md"), "---\nname: dup\ndescription: 项目版\n---");
  resetAgentCache();
  const list = listAgents(cwd, agentDir);
  const names = Object.fromEntries(list.map((a) => [a.name, a]));
  assert.equal(names.scout.description, "全局侦察");
  assert.equal(names.dup.description, "全局版"); // 同名:先扫用户级,项目级不覆盖
  assert.equal(names.scout.tools.join(","), "read,grep,find,ls"); // 默认只读白名单
  resetAgentCache();
});

test("listAgents: 空/缺目录返回空数组", (t) => {
  resetAgentCache();
  assert.deepEqual(listAgents(tmpDir(t, "pibuddy-agents"), tmpDir(t, "pibuddy-agents")), []);
  resetAgentCache();
});

function fakePi() {
  const captured = { tool: null, hooks: [] };
  const pi = {
    registerTool(t) {
      captured.tool = t;
    },
    on(name, fn) {
      captured.hooks.push([name, fn]);
    },
  };
  return { pi, captured };
}

test("makeExtension: 注册 subagent 工具;无参调用回名册;未知 agent 回可用列表", async (t) => {
  const agentDir = tmpDir(t, "pibuddy-agents");
  fs.mkdirSync(path.join(agentDir, "agents"), { recursive: true });
  fs.writeFileSync(path.join(agentDir, "agents", "scout.md"), "---\nname: scout\ndescription: 侦察\n---");
  const savedEnv = process.env.PI_CODING_AGENT_DIR;
  process.env.PI_CODING_AGENT_DIR = agentDir; // 隔离真机 ~/.pi/agent/agents,名册只看临时目录
  resetAgentCache();
  const runtime = createSubagentRuntime({ getModelRuntime: () => null });
  const ext = runtime.makeExtension({ broadcast: () => {}, getSessionId: () => "s1" });
  assert.equal(ext.name, "pibuddy-subagent");
  const { pi, captured } = fakePi();
  ext.factory(pi);
  assert.equal(captured.tool.name, "subagent");
  const ctx = { cwd: tmpDir(t, "pibuddy-agents"), model: undefined, thinkingLevel: undefined };
  const roster = await captured.tool.execute("call1", {}, undefined, null, ctx);
  assert.match(roster.content[0].text, /scout：侦察/);
  const miss = await captured.tool.execute("call2", { agent: "ghost", task: "x" }, undefined, null, ctx);
  assert.match(miss.content[0].text, /找不到子代理：ghost/);
  assert.match(miss.content[0].text, /scout/);
  if (savedEnv === undefined) delete process.env.PI_CODING_AGENT_DIR;
  else process.env.PI_CODING_AGENT_DIR = savedEnv;
  resetAgentCache();
});

test("runChild 广播:child_update/child_end 帧带非空 agent/task", async (t) => {
  // 重连后快照重建的工具行不重放 child_begin,客户端靠 update/end 帧补挂/回填运行记录
  const agentDir = tmpDir(t, "pibuddy-agents");
  fs.mkdirSync(path.join(agentDir, "agents"), { recursive: true });
  fs.writeFileSync(path.join(agentDir, "agents", "scout.md"), "---\nname: scout\ndescription: 侦察\n---");
  const savedEnv = process.env.PI_CODING_AGENT_DIR;
  process.env.PI_CODING_AGENT_DIR = agentDir;
  resetAgentCache();
  try {
    const runtime = createSubagentRuntime({ getModelRuntime: () => null });
    const frames = [];
    const ext = runtime.makeExtension({ broadcast: (f) => frames.push(f), getSessionId: () => "s1" });
    const { pi, captured } = fakePi();
    ext.factory(pi);
    const ctx = { cwd: os.tmpdir(), model: undefined, thinkingLevel: undefined };
    // 测试环境无模型:runChild 走快速失败路径,但失败也各发一帧 update/end(字段与线上节流帧一致)
    await captured.tool.execute("c1", { agent: "scout", task: "找线索" }, undefined, null, ctx);
    const up = frames.find((f) => f.t === "child_update");
    const end = frames.find((f) => f.t === "child_end");
    assert.ok(up, "至少广播一帧 child_update");
    assert.ok(end, "至少广播一帧 child_end");
    for (const f of [up, end]) {
      assert.equal(f.agent, "scout");
      assert.ok(typeof f.task === "string" && f.task.length > 0, "task 非空");
    }
  } finally {
    if (savedEnv === undefined) delete process.env.PI_CODING_AGENT_DIR;
    else process.env.PI_CODING_AGENT_DIR = savedEnv;
    resetAgentCache();
  }
});

test("abort 落在预检与 planWorktree 之间:结果标 aborted 而非 failed", async (t) => {
  // child_begin 广播正落在预检通过之后、planWorktree 之前,在其回调里 abort 即复现该窗口:
  // 后续 runChild 以已中止 signal 进入,终态必须是 aborted(哪怕 prompt 同时报错)
  const agentDir = tmpDir(t, "pibuddy-agents");
  fs.mkdirSync(path.join(agentDir, "agents"), { recursive: true });
  fs.writeFileSync(path.join(agentDir, "agents", "scout.md"), "---\nname: scout\ndescription: 侦察\n---");
  const savedEnv = process.env.PI_CODING_AGENT_DIR;
  process.env.PI_CODING_AGENT_DIR = agentDir;
  resetAgentCache();
  try {
    const runtime = createSubagentRuntime({ getModelRuntime: () => null });
    const ctrl = new AbortController();
    const frames = [];
    const ext = runtime.makeExtension({
      broadcast: (f) => {
        frames.push(f);
        if (f.t === "child_begin") ctrl.abort();
      },
      getSessionId: () => "s1",
    });
    const { pi, captured } = fakePi();
    ext.factory(pi);
    const ctx = { cwd: os.tmpdir(), model: undefined, thinkingLevel: undefined };
    const out = await captured.tool.execute("c1", { agent: "scout", task: "找线索" }, ctrl.signal, null, ctx);
    assert.ok(frames.some((f) => f.t === "child_begin"), "中止发生在 child_begin 广播之后(窗口内)");
    const run = out.details.pibuddy.runs[0];
    assert.equal(run.status, "aborted");
    const end = frames.find((f) => f.t === "child_end");
    assert.ok(end, "child_end 已广播");
    assert.equal(end.status, "aborted");
    // error 字段透出:liteRun 与 runSnapshot 都带(失败记录才有值,其余空串)
    assert.ok("error" in run && typeof run.error === "string", "liteRun 透出 error");
    const rec = runtime.findRun("s1", run.runId);
    assert.ok(rec, "注册表里有该 run");
    const snap = runtime.runSnapshot(rec);
    assert.ok("error" in snap && typeof snap.error === "string", "runSnapshot 透出 error");
  } finally {
    if (savedEnv === undefined) delete process.env.PI_CODING_AGENT_DIR;
    else process.env.PI_CODING_AGENT_DIR = savedEnv;
    resetAgentCache();
  }
});

test("runtime.parentText 就是模块导出的 parentText(execute 终稿汇总无闭包遮蔽)", () => {
  const rt = createSubagentRuntime({ getModelRuntime: () => null });
  assert.equal(rt.parentText, parentText);
  // 有 notes 的 run 终稿带插话摘要
  assert.ok(rt.parentText([{ status: "completed", result: "R", notes: ["n"] }]).includes("（用户中途插话 1 条：n）"));
});

test("findHistoricalRun: 从父会话消息按 runId 找 details.pibuddy.runs 项", () => {
  const run = { runId: "r2", agent: "scout", status: "completed" };
  const messages = [
    { role: "user", content: "hi" },
    { role: "assistant", content: [] },
    { role: "toolResult", toolCallId: "c1", details: { pibuddy: { runs: [{ runId: "r1", agent: "a" }, run] } } },
  ];
  assert.equal(findHistoricalRun(messages, "r2"), run);
  assert.equal(findHistoricalRun(messages, "zz"), null);
  assert.equal(findHistoricalRun([], "r1"), null);
});

test("simplifyMessage/toolTitle: subagent 摘要与标题", () => {
  assert.equal(toolTitle({ name: "subagent", arguments: { agent: "scout", task: "x" } }), "scout");
  assert.equal(toolTitle({ name: "subagent", arguments: { tasks: [{ agent: "a", task: "1" }, { agent: "b", task: "2" }] } }), "2 个并行");
  const msg = {
    role: "toolResult",
    toolCallId: "c1",
    toolName: "subagent",
    content: [{ type: "text", text: "done" }],
    isError: false,
    details: { pibuddy: { runs: [{ runId: "r1", agent: "scout", status: "completed", steps: 3, elapsedMs: 4200, task: "长任务".repeat(100) }] } },
  };
  const out = simplifyMessage(msg);
  assert.equal(out.child.runs.length, 1);
  assert.equal(out.child.runs[0].agent, "scout");
  assert.equal(out.child.runs[0].steps, 3);
  assert.ok(out.child.runs[0].task.length <= 200);
  // 无 details 的普通工具结果不带 child
  assert.equal(simplifyMessage({ role: "toolResult", toolCallId: "c2", toolName: "bash", content: [], isError: false }).child, undefined);
});

test("toolEvent: bash 单参数 → title/preview/result 齐全,无 durationMs 时无 durMs", () => {
  const e = toolEvent({
    name: "bash",
    args: { command: "ls -la" },
    result: { content: [{ type: "text", text: "a.txt" }] },
    isError: false,
  });
  assert.equal(e.kind, "tool");
  assert.equal(e.name, "bash");
  assert.equal(e.title, "ls -la");
  assert.equal(e.preview, "ls -la");
  assert.equal(e.result, "a.txt");
  assert.equal(e.isError, false);
  assert.equal("durMs" in e, false);
});

test("toolEvent: durationMs 四舍五入成 durMs", () => {
  const e = toolEvent({ name: "bash", args: { command: "x" }, durationMs: 1200.4 });
  assert.equal(e.durMs, 1200);
});

test("toolEvent: 多参数 args → preview 是 JSON 串", () => {
  const args = { path: "a.dart", oldText: "x", newText: "y" };
  assert.equal(toolEvent({ name: "edit", args }).preview, JSON.stringify(args));
});

test("toolEvent: 超长 preview/result 截到 EVENT_TOOL_CAP+1 并以 … 结尾", () => {
  const long = "字".repeat(EVENT_TOOL_CAP + 50);
  const e = toolEvent({ name: "bash", args: { command: long }, result: { content: [{ type: "text", text: long }] } });
  assert.equal(e.preview.length, EVENT_TOOL_CAP + 1);
  assert.ok(e.preview.endsWith("…"));
  assert.equal(e.result.length, EVENT_TOOL_CAP + 1);
  assert.ok(e.result.endsWith("…"));
});

test("toolEvent: result 纯字符串可取;仅 image 块无 result;args undefined → preview '{}'", () => {
  assert.equal(toolEvent({ name: "read", args: { path: "x" }, result: "纯文本" }).result, "纯文本");
  const img = toolEvent({ name: "read", args: { path: "x" }, result: { content: [{ type: "image", url: "data:image/png;base64,xx" }] } });
  assert.equal("result" in img, false);
  assert.equal(toolEvent({ name: "ls", args: undefined }).preview, "{}");
});

test("assistantParts: thinking/text 分开、toolCall 忽略;空消息两者皆空串", () => {
  const { text, thinking } = assistantParts({
    role: "assistant",
    content: [
      { type: "thinking", thinking: "想" },
      { type: "text", text: "答" },
      { type: "toolCall", id: "c1", name: "bash", arguments: {} },
    ],
  });
  assert.equal(text, "答");
  assert.equal(thinking, "想");
  const empty = assistantParts(undefined);
  assert.equal(empty.text, "");
  assert.equal(empty.thinking, "");
});

// ---- 装配级回归:subagents 必须从 core 透传到 routes,否则 /children 永远落兜底 404 ----
const stubRuntime = {
  findRun: (sid, runId) => (runId === "rr" ? { runId: "rr", agent: "scout", task: "t", status: "completed", steps: 1, elapsedMs: 10, result: "ok", events: [] } : undefined),
  runSnapshot: (r) => ({ runId: r.runId, agent: r.agent, task: r.task, status: r.status, steps: r.steps, elapsedMs: r.elapsedMs, result: r.result, events: [] }),
  abortRun: () => false,
  abortBySession: () => {},
  steerRun: () => ({ ok: true, queued: 0 }),
};

function fakeRes() {
  const captured = {};
  return {
    captured,
    writeHead(code, headers) { captured.code = code; captured.headers = headers; },
    end(body) { captured.body = body; },
  };
}

async function hitRoutes(deps, method, pathname, body) {
  const url = new URL(pathname, "http://x");
  const parts = url.pathname.split("/").filter(Boolean);
  const res = fakeRes();
  const routes = createSessionRoutes(deps);
  const req = {
    method,
    headers: {},
    on(ev, fn) {
      if (ev === "data" && body !== undefined) fn(JSON.stringify(body));
      else if (ev === "end") fn();
    },
  };
  await routes.handle(req, res, url, parts);
  return res.captured;
}

test("装配: createSessionCore 把 subagents 透传进返回对象", () => {
  const core = createSessionCore({ config: { defaultCwd: os.tmpdir() }, getModelRuntime: async () => null, subagents: stubRuntime });
  assert.equal(core.subagents, stubRuntime);
});

test("装配: routes 拿到 subagents 后 /children/:runId 能命中内存注册表", async () => {
  const entry = { s: { messages: [] }, clients: new Set(), cwd: os.tmpdir(), seq: 0 };
  const captured = await hitRoutes(
    {
      live: new Map([["s1", entry]]), cmdLock: { run: (fn) => fn() },
      openSession: async () => entry, runPrompt: async () => {}, chatModels: [],
      getModelRuntime: async () => null, broadcast: () => {}, gSend: () => {}, touch: () => {},
      defaultCwd: os.tmpdir(), sessionList: async () => [], simplifiedMessages: async () => [],
      unloadEntry: () => {}, invalidateWorkspaces: () => {},
      subagents: stubRuntime,
    },
    "GET", "/api/sessions/s1/children/rr",
  );
  assert.equal(captured.code, 200);
  const body = JSON.parse(captured.body);
  assert.equal(body.runId, "rr");
  assert.equal(body.agent, "scout");
  assert.equal(body.status, "completed");
});

test("装配: children GET 未加载会话按 id 找回(懒加载)后再查注册表", async () => {
  const entry = { s: { messages: [] }, clients: new Set(), cwd: os.tmpdir(), seq: 0 };
  const live = new Map();
  let opened = 0;
  const captured = await hitRoutes(
    {
      live, cmdLock: { run: (fn) => fn() },
      openSession: async ({ path }) => { opened++; live.set("s9", entry); return { id: "s9", path }; },
      runPrompt: async () => {}, chatModels: [],
      getModelRuntime: async () => null, broadcast: () => {}, gSend: () => {}, touch: () => {},
      defaultCwd: os.tmpdir(), sessionList: async () => [{ id: "s9", path: "/tmp/x.jsonl" }],
      simplifiedMessages: async () => [], unloadEntry: () => {}, invalidateWorkspaces: () => {},
      subagents: stubRuntime,
    },
    "GET", "/api/sessions/s9/children/rr",
  );
  assert.equal(captured.code, 200);
  assert.equal(opened, 1);
  assert.equal(JSON.parse(captured.body).runId, "rr");

  // 找不回会话 id → 404 session not loaded
  const miss = await hitRoutes(
    {
      live: new Map(), cmdLock: { run: (fn) => fn() },
      openSession: async () => { throw new Error("不应被调"); },
      runPrompt: async () => {}, chatModels: [],
      getModelRuntime: async () => null, broadcast: () => {}, gSend: () => {}, touch: () => {},
      defaultCwd: os.tmpdir(), sessionList: async () => [],
      simplifiedMessages: async () => [], unloadEntry: () => {}, invalidateWorkspaces: () => {},
      subagents: stubRuntime,
    },
    "GET", "/api/sessions/nope/children/rr",
  );
  assert.equal(miss.code, 404);
  assert.ok(String(miss.body).includes("session not loaded"));
});

test("tool_result 钩子:含失败/中止 run 时返回 { isError: true },正常时无返回值", async (t) => {
  const agentDir = tmpDir(t, "pibuddy-agents");
  fs.mkdirSync(path.join(agentDir, "agents"), { recursive: true });
  fs.writeFileSync(path.join(agentDir, "agents", "scout.md"), "---\nname: scout\ndescription: 侦察\n---");
  const savedEnv = process.env.PI_CODING_AGENT_DIR;
  process.env.PI_CODING_AGENT_DIR = agentDir;
  resetAgentCache();
  try {
    const runtime = createSubagentRuntime({ getModelRuntime: () => null });
    const ext = runtime.makeExtension({ broadcast: () => {}, getSessionId: () => "s1" });
    const { pi, captured } = fakePi();
    ext.factory(pi);
    const hook = captured.hooks.find(([n]) => n === "tool_result")?.[1];
    assert.ok(hook, "tool_result 钩子已注册");
    // SDK 约定:事件载 event.details(非 .result),修改靠返回值而非原地赋值
    const failed = { details: { pibuddy: { runs: [{ status: "completed" }, { status: "aborted" }] } } };
    assert.deepEqual(hook(failed), { isError: true });
    const aborted = { details: { pibuddy: { runs: [{ status: "failed" }] } } };
    assert.deepEqual(hook(aborted), { isError: true });
    const ok = { details: { pibuddy: { runs: [{ status: "completed" }] } } };
    assert.equal(hook(ok), undefined);
    assert.equal(hook({}), undefined); // 无 details 不炸
  } finally {
    if (savedEnv === undefined) delete process.env.PI_CODING_AGENT_DIR;
    else process.env.PI_CODING_AGENT_DIR = savedEnv;
    resetAgentCache();
  }
});

// ---- 插话(steer) ----
// ---- 插话标记(applyReply):runChild 需真 SDK session,无 fake 基建 → 抽纯函数单测标记变换 ----
test("applyReply: 插话已送达后下一条 reply 带 steer:true,标记即清,再下一条不带", () => {
  const run = { lastText: "", events: [], steerAnswerDue: false };
  applyReply(run, "第一步产出"); // 无插话:不带标记
  assert.deepEqual(run.events, [{ kind: "reply", text: "第一步产出" }]);
  run.steerAnswerDue = true; // 模拟 message_end(role=user) 分支的置位(SDK 送达 steering 消息时才发)
  applyReply(run, "回答插话");
  assert.deepEqual(run.events[1], { kind: "reply", text: "回答插话", steer: true });
  assert.equal(run.steerAnswerDue, false, "标记一次性:落行即清");
  applyReply(run, "继续原任务");
  assert.deepEqual(run.events[2], { kind: "reply", text: "继续原任务" });
  assert.equal(run.lastText, "继续原任务");
});

test("applyReply: 两条插话被同一轮回答只标一次;超长文本照常截断", () => {
  const long = "字".repeat(EVENT_TEXT_CAP + 10);
  const run = { lastText: "", events: [], steerAnswerDue: true };
  applyReply(run, "唯一一轮回答"); // 消费标记
  applyReply(run, long); // steerAnswerDue 已清 → 不标
  assert.deepEqual(run.events, [
    { kind: "reply", text: "唯一一轮回答", steer: true },
    { kind: "reply", text: "字".repeat(EVENT_TEXT_CAP) + "…" },
  ]);
});

test("steerDelivered: 首轮 prompt 的 user message_end 无 id 不在账本 → 不置位,reply 无 steer 字段", () => {
  const run = { events: [], steerAnswerDue: false, steeringQueue: createSteerLedger() };
  assert.equal(steerDelivered(run, { role: "user", content: "帮我修这个 bug" }), false);
  assert.equal(run.steerAnswerDue, false, "非插话 user 消息一律不置位");
  applyReply(run, "开头第一段正文"); // 回归点:首轮正文不再被标成「插话的回答」
  assert.deepEqual(run.events, [{ kind: "reply", text: "开头第一段正文" }]);
});

test("steerDelivered: 账本队首同 id 命中 → shift + 置位(reply 标一次);不同 id/不同文本/清空后不动", () => {
  const q = createSteerLedger();
  const framed = q.push("【用户中途插话】x"); // push 生成 id 并包框架
  const run = { events: [], steerAnswerDue: false, steeringQueue: q };
  assert.equal(steerDelivered(run, { role: "user", content: "对不上的消息" }), false);
  assert.equal(run.steerAnswerDue, false, "未命中不置位也不消费账本");
  assert.deepEqual(run.steeringQueue.queue, [framed]);
  assert.equal(
    steerDelivered(run, { role: "user", content: steerFrame("【用户中途插话】x", "deadbeef") }),
    false,
    "同正文不同 id 不命中",
  );
  // content 数组形式:各 text part 拼接出 framed 全文,按 id 命中
  const half = Math.floor(framed.length / 2);
  assert.equal(
    steerDelivered(run, { role: "user", content: [{ type: "text", text: framed.slice(0, half) }, { type: "text", text: framed.slice(half) }] }),
    true,
  );
  assert.equal(run.steerAnswerDue, true, "送达即置位,由 applyReply 消费");
  assert.deepEqual(run.steeringQueue.queue, []);
  applyReply(run, "回答插话");
  assert.deepEqual(run.events[0], { kind: "reply", text: "回答插话", steer: true });
  applyReply(run, "继续原任务");
  assert.deepEqual(run.events[1], { kind: "reply", text: "继续原任务" });
  // 清空(收尾作废)后同一 frame 再来也不命中
  run.steeringQueue.clear();
  run.steerAnswerDue = false;
  assert.equal(steerDelivered(run, { role: "user", content: framed }), false, "清空后不命中");
  assert.equal(run.steerAnswerDue, false);
});

test("steerFrame: 含原文、指令在前、marker 紧贴原文收尾", () => {
  const f = steerFrame("进度如何?");
  assert.ok(f.startsWith("下面是用户在你执行任务途中发来的消息。"));
  assert.ok(f.includes("[用户中途插话 · 不是新任务]\n进度如何?"));
  assert.ok(f.endsWith("进度如何?"));
  assert.ok(f.includes("若是问题"));
  assert.ok(f.includes("然后在同一轮继续执行原任务"));
});

test("parentText: 无 notes 时输出与无插话形态逐字节一致(回归)", () => {
  assert.equal(parentText([{ status: "completed", result: "R", notes: [] }]), "R");
  assert.equal(parentText([{ status: "completed", result: "" }]), "子代理已完成，但没有产出文本。");
  assert.equal(parentText([{ status: "failed", agent: "a", error: "e", result: "p" }]), "子代理 a 失败：e\n\n部分输出：\np");
  assert.equal(parentText([{ status: "aborted", agent: "b", error: "", result: "" }]), "子代理 b 被中止");
  const multi = parentText([
    { status: "completed", agent: "a", result: "A" },
    { status: "failed", agent: "b", error: "e2", result: "" },
  ]);
  assert.equal(multi, "## 1. a — 完成\nA\n\n## 2. b — 失败\ne2");
});

test("parentText: 单/多 run + notes 追加插话记录;completed 再提示中途汇报;notes 单条截 200 字", () => {
  const done = parentText([{ status: "completed", result: "产出", notes: ["进度?", "改用 bash"] }]);
  assert.ok(done.startsWith("产出"));
  assert.ok(done.includes("（用户中途插话 2 条：进度? / 改用 bash）"));
  assert.ok(done.includes("子代理在回答插话后结束，结果可能只是中途汇报。"));

  const failed = parentText([{ status: "failed", agent: "a", error: "x", result: "", notes: ["n"] }]);
  assert.ok(failed.includes("（用户中途插话 1 条：n）"));
  assert.ok(!failed.includes("中途汇报"));

  const multi = parentText([
    { status: "completed", agent: "a", result: "A", notes: ["n1"] },
    { status: "failed", agent: "b", error: "e2", result: "", notes: [] },
    { status: "completed", agent: "c", result: "C", notes: [] },
  ]);
  assert.ok(multi.includes("## 1. a — 完成\nA\n\n（用户中途插话 1 条：n1）子代理在回答插话后结束，结果可能只是中途汇报。"));
  assert.ok(multi.includes("## 2. b — 失败\ne2"));
  assert.ok(multi.includes("## 3. c — 完成\nC"));

  const long = parentText([{ status: "completed", agent: "a", result: "x", notes: ["字".repeat(300)] }]);
  assert.ok(long.includes("字".repeat(200) + "…"));
  assert.ok(!long.includes("字".repeat(201)));
});

test("parentText: 多 run 满载按段预算截断——整体 ≤ RESULT_CAP,两处插话摘要与中途汇报提示保住", () => {
  const big = "字".repeat(30_000);
  const out = parentText([
    { status: "completed", agent: "a", result: big, notes: ["n1"] },
    { status: "completed", agent: "b", result: big },
    { status: "completed", agent: "c", result: big, notes: ["n2"] },
  ]);
  assert.ok(out.length <= RESULT_CAP);
  assert.equal(out.split("用户中途插话").length - 1, 2);
  assert.equal(out.split("中途汇报").length - 1, 2);
});

test("装配: POST /children/:runId/steer 透传 steerRun 并按 code 映射 404/409/200", async () => {
  const entry = { s: { messages: [] }, clients: new Set(), cwd: os.tmpdir(), seq: 0 };
  const deps = (steerRun) => ({
    live: new Map([["s1", entry]]), cmdLock: { run: (fn) => fn() },
    openSession: async () => { throw new Error("不应被调"); },
    runPrompt: async () => {}, chatModels: [],
    getModelRuntime: async () => null, broadcast: () => {}, gSend: () => {}, touch: () => {},
    defaultCwd: os.tmpdir(), sessionList: async () => [],
    simplifiedMessages: async () => [], unloadEntry: () => {}, invalidateWorkspaces: () => {},
    subagents: { ...stubRuntime, steerRun },
  });

  const miss = await hitRoutes(deps(() => ({ ok: false, code: 404 })), "POST", "/api/sessions/s1/children/rr/steer", { text: "进度?" });
  assert.equal(miss.code, 404);
  assert.equal(JSON.parse(miss.body).error, "子代理不存在或已结束");

  const ended = await hitRoutes(deps(() => ({ ok: false, code: 409 })), "POST", "/api/sessions/s1/children/rr/steer", { text: "进度?" });
  assert.equal(ended.code, 409);
  assert.equal(JSON.parse(ended.body).error, "子代理已结束");

  let got;
  const ok = await hitRoutes(
    deps((sid, runId, text) => { got = { sid, runId, text }; return { ok: true, queued: 1 }; }),
    "POST", "/api/sessions/s1/children/rr/steer", { text: "进度?" },
  );
  assert.equal(ok.code, 200);
  assert.deepEqual(JSON.parse(ok.body), { ok: true, queued: 1 });
  assert.deepEqual(got, { sid: "s1", runId: "rr", text: "进度?" });
});

test("装配: steer 参数校验——空文本 400、非字符串 400、超长 400,均不触达 steerRun", async () => {
  const entry = { s: { messages: [] }, clients: new Set(), cwd: os.tmpdir(), seq: 0 };
  let calls = 0;
  const deps = () => ({
    live: new Map([["s1", entry]]), cmdLock: { run: (fn) => fn() },
    openSession: async () => { throw new Error("不应被调"); },
    runPrompt: async () => {}, chatModels: [],
    getModelRuntime: async () => null, broadcast: () => {}, gSend: () => {}, touch: () => {},
    defaultCwd: os.tmpdir(), sessionList: async () => [],
    simplifiedMessages: async () => [], unloadEntry: () => {}, invalidateWorkspaces: () => {},
    subagents: { ...stubRuntime, steerRun: () => { calls++; return { ok: true, queued: 0 }; } },
  });

  const blank = await hitRoutes(deps(), "POST", "/api/sessions/s1/children/rr/steer", { text: "   " });
  assert.equal(blank.code, 400);
  assert.equal(JSON.parse(blank.body).error, "text required");

  const nonStr = await hitRoutes(deps(), "POST", "/api/sessions/s1/children/rr/steer", { text: 42 });
  assert.equal(nonStr.code, 400);

  const long = await hitRoutes(deps(), "POST", "/api/sessions/s1/children/rr/steer", { text: "x".repeat(STEER_CAP + 1) });
  assert.equal(long.code, 400);
  assert.equal(JSON.parse(long.body).error, `text too long (max ${STEER_CAP})`);
  assert.equal(calls, 0);
});

// ---- worktree 派工(planWorktree / isPathBusy 纯逻辑 + execute 接线) ----
test("planWorktree: 未启用直通", async () => {
  let created = 0;
  const worktrees = { create: async () => { created++; return { path: "/wt", rel: "" }; } };
  const r = await planWorktree({ worktrees, enabled: false, task: "修 复-Login 登录", cwd: "/repo/sub" });
  assert.deepEqual(r, { childCwd: "/repo/sub" }); // 无 wt 键,不调 create
  assert.equal(created, 0);
});

test("planWorktree: 启用时建 worktree 并镜像子目录", async () => {
  const calls = [];
  const worktrees = {
    create: async (arg) => {
      calls.push(arg);
      return { name: "fix-login", path: "/wt", branch: "pibuddy/fix-login", rel: "sub" };
    },
  };
  const task = "Fix-Login 表单";
  const r = await planWorktree({ worktrees, enabled: true, task, cwd: "/repo/sub" });
  assert.equal(r.childCwd, "/wt/sub"); // rel 非空 → worktree 内同相对路径
  assert.equal(r.wt.path, "/wt");
  assert.equal(calls.length, 1);
  assert.equal(calls[0].repo, "/repo/sub");
  assert.equal(calls[0].name, slugify(task));
});

test("planWorktree: 非 git cwd → error 文本", async () => {
  const worktrees = { create: async () => { throw new Error("not a git repo"); } };
  const r = await planWorktree({ worktrees, enabled: true, task: "x", cwd: "/no/git" });
  assert.ok(r.error.includes("worktree 创建失败"));
  assert.ok(r.error.includes("去掉 worktree 参数"));
  assert.ok(r.error.includes("not a git repo")); // 带原因,父 agent 才能判断怎么降级
  assert.equal(r.childCwd, undefined);
});

test("planWorktree: worktrees 未注入而 enabled → error 文本", async () => {
  const r = await planWorktree({ worktrees: undefined, enabled: true, task: "x", cwd: "/repo" });
  assert.ok(r.error.includes("worktree 创建失败"));
  assert.ok(r.error.includes("去掉 worktree 参数"));
});

test("planWorktree: slug 碰攬 409 → 自动名重试一次(不带 name),重试再失败才回错误", async () => {
  // CJK 任务 slugify 后极易同名:首次 create 409,重试换服务端自动名应成功
  const calls = [];
  let first = true;
  const worktrees = {
    create: async (arg) => {
      calls.push(arg);
      if (first) {
        first = false;
        throw Object.assign(new Error("worktree already exists: /wt/fix"), { status: 409 });
      }
      return { name: "wt-a1b2", path: "/wt/wt-a1b2", branch: "pibuddy/wt-a1b2", rel: "" };
    },
  };
  const r = await planWorktree({ worktrees, enabled: true, task: "修复登录表单", cwd: "/repo" });
  assert.equal(r.childCwd, "/wt/wt-a1b2"); // 重试成功
  assert.equal(r.wt.name, "wt-a1b2");
  assert.equal(calls.length, 2);
  assert.equal(calls[0].name, slugify("修复登录表单")); // 首次仍带 slug 名
  assert.equal("name" in calls[1], false); // 重试不带 name → 服务端生成 wt-<4hex>

  // 重试也失败:回错误文本(带重试失败原因),不抛异常炸流程
  const failBoth = {
    create: async () => { throw Object.assign(new Error("worktree already exists"), { status: 409 }); },
  };
  const r2 = await planWorktree({ worktrees: failBoth, enabled: true, task: "x", cwd: "/repo" });
  assert.ok(r2.error.includes("worktree 创建失败"));
  assert.ok(r2.error.includes("already exists"));
});

test("runSnapshot: 带 worktree(重连后详情快照不丢分支标识);无 worktree 为 null", () => {
  const rt = createSubagentRuntime({ getModelRuntime: () => null });
  const base = {
    runId: "r1", agent: "scout", task: "t", status: "completed", steps: 1, elapsedMs: 5,
    startedAt: Date.now(), curTool: "", curTitle: "", result: "R", events: [], notes: [],
  };
  const wt = { name: "fix", path: "/wt/fix", branch: "pibuddy/fix" };
  const withWt = rt.runSnapshot({ ...base, worktree: wt });
  assert.deepEqual(withWt.worktree, wt); // 快照带 worktree,app 历史回退取分支用
  const noWt = rt.runSnapshot({ ...base });
  assert.equal(noWt.worktree, null); // 无 worktree 显式 null,不缺键
});

test("isPathBusy: 运行中命中/已完成不命中/子路径命中", () => {
  const runs = new Map([
    ["r1", { status: "running", cwd: "/wt/a" }],
    ["r2", { status: "completed", cwd: "/wt/b" }],
    ["r3", { status: "running", cwd: "/wt/a/deep/nested" }],
  ]);
  assert.equal(isPathBusy(runs, "/wt/a"), true, "运行中命中(自身)");
  assert.equal(isPathBusy(runs, "/wt/a/deep"), true, "运行中命中(子路径 r3)");
  assert.equal(isPathBusy(runs, "/wt/b"), false, "已完成不命中");
  assert.equal(isPathBusy(runs, "/wt/ab"), false, "前缀非路径边界不算");
  assert.equal(isPathBusy(runs, "/elsewhere"), false);
});

// execute 接线:fake worktrees(路径用真实存在的临时目录,子会话才能建;无模型走快速失败路径,与广播测试同)
test("execute: worktree:true → child_begin 带 preparing 无 worktree,首帧 update 带 worktree,liteRun 含 worktree", async (t) => {
  const agentDir = tmpDir(t, "pibuddy-agents");
  fs.mkdirSync(path.join(agentDir, "agents"), { recursive: true });
  fs.writeFileSync(path.join(agentDir, "agents", "scout.md"), "---\nname: scout\ndescription: 侦察\n---");
  const savedEnv = process.env.PI_CODING_AGENT_DIR;
  process.env.PI_CODING_AGENT_DIR = agentDir;
  resetAgentCache();
  try {
    const wtDir = tmpDir(t, "pibuddy-wt-child");
    fs.mkdirSync(path.join(wtDir, "sub"), { recursive: true });
    const calls = [];
    const worktrees = {
      create: async (arg) => {
        calls.push(arg);
        return { name: "fix-login", path: wtDir, branch: "pibuddy/fix-login", top: wtDir, rel: "sub" };
      },
    };
    const runtime = createSubagentRuntime({ getModelRuntime: () => null, worktrees });
    const frames = [];
    const ext = runtime.makeExtension({ broadcast: (f) => frames.push(f), getSessionId: () => "s1" });
    const { pi, captured } = fakePi();
    ext.factory(pi);
    const cwd = tmpDir(t, "pibuddy-cwd");
    const ctx = { cwd, model: undefined, thinkingLevel: undefined };
    const out = await captured.tool.execute("c1", { agent: "scout", task: "Fix-Login 表单", worktree: true }, undefined, null, ctx);
    assert.deepEqual(calls[0], { repo: cwd, name: slugify("Fix-Login 表单") });
    const begin = frames.find((f) => f.t === "child_begin");
    assert.ok(begin, "child_begin 已广播(worktree 规划前)");
    assert.equal(begin.phase, "preparing");
    assert.equal("worktree" in begin, false, "预备态 begin 不带 worktree");
    const up = frames.find((f) => f.t === "child_update");
    assert.ok(up, "首帧 child_update 已广播");
    assert.deepEqual(up.worktree, { name: "fix-login", path: wtDir, branch: "pibuddy/fix-login" });
    const runs = out.details.pibuddy.runs;
    assert.deepEqual(runs[0].worktree, { name: "fix-login", path: wtDir, branch: "pibuddy/fix-login" });
    assert.equal(runs[0].cwd, path.join(wtDir, "sub"), "child cwd 镜像到 worktree 内同相对路径");
  } finally {
    if (savedEnv === undefined) delete process.env.PI_CODING_AGENT_DIR;
    else process.env.PI_CODING_AGENT_DIR = savedEnv;
    resetAgentCache();
  }
});

test("execute: worktrees 未注入而 worktree:true → 错误文本(fail-loud,不静默降级)", async (t) => {
  const agentDir = tmpDir(t, "pibuddy-agents");
  fs.mkdirSync(path.join(agentDir, "agents"), { recursive: true });
  fs.writeFileSync(path.join(agentDir, "agents", "scout.md"), "---\nname: scout\ndescription: 侦察\n---");
  const savedEnv = process.env.PI_CODING_AGENT_DIR;
  process.env.PI_CODING_AGENT_DIR = agentDir;
  resetAgentCache();
  try {
    const runtime = createSubagentRuntime({ getModelRuntime: () => null }); // 未注入 worktrees
    const ext = runtime.makeExtension({ broadcast: () => {}, getSessionId: () => "s1" });
    const { pi, captured } = fakePi();
    ext.factory(pi);
    const ctx = { cwd: tmpDir(t, "pibuddy-cwd"), model: undefined, thinkingLevel: undefined };
    const out = await captured.tool.execute("c1", { agent: "scout", task: "隔离任务", worktree: true }, undefined, null, ctx);
    assert.ok(out.content[0].text.includes("worktree 创建失败"), "回错误文本而非静默降级到父 cwd");
    assert.ok(out.content[0].text.includes("去掉 worktree 参数"));
    assert.equal(out.details.pibuddy.runs[0].status, "failed");
    assert.equal(out.details.pibuddy.runs[0].worktree, null);
  } finally {
    if (savedEnv === undefined) delete process.env.PI_CODING_AGENT_DIR;
    else process.env.PI_CODING_AGENT_DIR = savedEnv;
    resetAgentCache();
  }
});

test("execute: worktree 创建失败逐 job 判定——失败 job 回错误文本不启动,其余照常", async (t) => {
  const agentDir = tmpDir(t, "pibuddy-agents");
  fs.mkdirSync(path.join(agentDir, "agents"), { recursive: true });
  fs.writeFileSync(path.join(agentDir, "agents", "scout.md"), "---\nname: scout\ndescription: 侦察\n---");
  const savedEnv = process.env.PI_CODING_AGENT_DIR;
  process.env.PI_CODING_AGENT_DIR = agentDir;
  resetAgentCache();
  try {
    const wtDir = tmpDir(t, "pibuddy-wt-child");
    const worktrees = {
      create: async ({ name }) => {
        if (name === "boom") throw new Error("not a git repo");
        return { name, path: wtDir, branch: `pibuddy/${name}`, top: wtDir, rel: "" };
      },
    };
    const runtime = createSubagentRuntime({ getModelRuntime: () => null, worktrees });
    const frames = [];
    const ext = runtime.makeExtension({ broadcast: (f) => frames.push(f), getSessionId: () => "s1" });
    const { pi, captured } = fakePi();
    ext.factory(pi);
    const ctx = { cwd: tmpDir(t, "pibuddy-cwd"), model: undefined, thinkingLevel: undefined };
    const out = await captured.tool.execute(
      "c1",
      { tasks: [{ agent: "scout", task: "正常任务一" }, { agent: "scout", task: "boom" }], worktree: true },
      undefined, null, ctx,
    );
    const begins = frames.filter((f) => f.t === "child_begin");
    assert.equal(begins.length, 2, "失败 job 也先广播 child_begin(preparing)");
    assert.ok(begins.every((b) => b.phase === "preparing"));
    const updated = new Set(frames.filter((f) => f.t === "child_update").map((f) => f.runId));
    const wtFailed = frames.filter((f) => f.t === "child_end" && f.status === "failed").find((f) => !updated.has(f.runId));
    assert.ok(wtFailed, "worktree 失败 job:begin→child_end failed 直落,全程无 child_update");
    assert.equal(wtFailed.steps, 0);
    assert.ok(out.content[0].text.includes("worktree 创建失败"));
    assert.ok(out.content[0].text.includes("去掉 worktree 参数"));
    const runs = out.details.pibuddy.runs;
    assert.equal(runs[0].status, "failed"); // 无模型快速失败,但 worktree 照建
    assert.ok(runs[0].worktree, "正常 job 照常建 worktree");
    assert.equal(runs[1].status, "failed");
    assert.equal(runs[1].worktree, null);
    assert.equal(runs[1].cwd, ctx.cwd, "未建成的 job 记父 cwd,不在任何 worktree 下");
  } finally {
    if (savedEnv === undefined) delete process.env.PI_CODING_AGENT_DIR;
    else process.env.PI_CODING_AGENT_DIR = savedEnv;
    resetAgentCache();
  }
});

test("execute: preparing 预备态——planWorktree 失败回 child_end failed;非 worktree 任务先 preparing 后由首帧 update 隐式转 running", async (t) => {
  const agentDir = tmpDir(t, "pibuddy-agents");
  fs.mkdirSync(path.join(agentDir, "agents"), { recursive: true });
  fs.writeFileSync(path.join(agentDir, "agents", "scout.md"), "---\nname: scout\ndescription: 侦察\n---");
  const savedEnv = process.env.PI_CODING_AGENT_DIR;
  process.env.PI_CODING_AGENT_DIR = agentDir;
  resetAgentCache();
  try {
    const runtime = createSubagentRuntime({
      getModelRuntime: () => null,
      worktrees: { create: async () => { throw new Error("not a git repo"); } },
    });
    const frames = [];
    const ext = runtime.makeExtension({ broadcast: (f) => frames.push(f), getSessionId: () => "s1" });
    const { pi, captured } = fakePi();
    ext.factory(pi);
    const ctx = { cwd: tmpDir(t, "pibuddy-cwd"), model: undefined, thinkingLevel: undefined };
    const out = await captured.tool.execute("c1", { agent: "scout", task: "隔离任务", worktree: true }, undefined, null, ctx);
    assert.equal(frames[0].t, "child_begin");
    assert.equal(frames[0].phase, "preparing");
    assert.equal("worktree" in frames[0], false);
    assert.equal(frames.some((f) => f.t === "child_update"), false, "worktree 失败全程无 child_update");
    const end = frames.find((f) => f.t === "child_end");
    assert.ok(end, "planWorktree 失败也收束到 child_end");
    assert.equal(end.runId, frames[0].runId);
    assert.equal(end.status, "failed");
    assert.equal(end.steps, 0);
    assert.equal(typeof end.elapsedMs, "number");
    assert.ok(out.content[0].text.includes("worktree 创建失败"));
    assert.equal(out.details.pibuddy.runs[0].status, "failed");

    // 非 worktree 任务:同样先 preparing begin,随后首帧 update 隐式转 running(无 worktree 键)
    frames.length = 0;
    await captured.tool.execute("c2", { agent: "scout", task: "普通任务" }, undefined, null, ctx);
    assert.equal(frames[0].t, "child_begin");
    assert.equal(frames[0].phase, "preparing");
    const up = frames.find((f) => f.t === "child_update");
    assert.ok(up, "首帧 child_update 已广播");
    assert.equal(up.runId, frames[0].runId);
    assert.equal("worktree" in up, false, "非 worktree 任务 update 不带 worktree 键");
  } finally {
    if (savedEnv === undefined) delete process.env.PI_CODING_AGENT_DIR;
    else process.env.PI_CODING_AGENT_DIR = savedEnv;
    resetAgentCache();
  }
});

test("worktree 自动定名接线:共享 tmp 树计数收敛,failed 不触发改名,worktree 帧不泄漏 top", async (t) => {
  // 无模型环境 runChild 必走 failed:completed 触发改名的分支由 worktrees.test.mjs 直测
  // maybeAutoRename 覆盖;这里验证接线本身——计数收敛、failed 不 fire、广播/落盘形状不带 top
  const agentDir = tmpDir(t, "pibuddy-agents");
  fs.mkdirSync(path.join(agentDir, "agents"), { recursive: true });
  fs.writeFileSync(path.join(agentDir, "agents", "scout.md"), "---\nname: scout\ndescription: 侦察\n---");
  const savedEnv = process.env.PI_CODING_AGENT_DIR;
  process.env.PI_CODING_AGENT_DIR = agentDir;
  resetAgentCache();
  try {
    const wtPath = tmpDir(t, "pibuddy-wt");
    const wtInfo = { name: "wt-tmp-ab12", path: wtPath, branch: "pibuddy/wt-tmp-ab12", top: wtPath };
    const renames = [];
    const stubWorktrees = {
      create: async () => ({ ...wtInfo }), // 两个 run 拿同一棵 tmp 树(计数合并场景)
      maybeAutoRename: async (info, hint) => {
        renames.push([info.name, hint]);
        return "renamed";
      },
    };
    const runtime = createSubagentRuntime({ getModelRuntime: () => null, worktrees: stubWorktrees });
    const frames = [];
    const ext = runtime.makeExtension({ broadcast: (f) => frames.push(f), getSessionId: () => "s1" });
    const { pi, captured } = fakePi();
    ext.factory(pi);
    const ctx = { cwd: tmpDir(t, "pibuddy-cwd"), model: undefined, thinkingLevel: undefined };

    const [o1, o2] = await Promise.all([
      captured.tool.execute("c1", { agent: "scout", task: "修复登录", worktree: true }, undefined, null, ctx),
      captured.tool.execute("c2", { agent: "scout", task: "写文档", worktree: true }, undefined, null, ctx),
    ]);
    assert.equal(o1.details.pibuddy.runs[0].status, "failed");
    assert.equal(o2.details.pibuddy.runs[0].status, "failed");
    assert.deepEqual(renames, [], "failed 的 run 不得触发自动定名");

    // 落盘/广播形状:worktree 只投影 name/path/branch,不泄漏仓库绝对路径 top
    for (const o of [o1, o2]) {
      assert.deepEqual(o.details.pibuddy.runs[0].worktree, { name: wtInfo.name, path: wtInfo.path, branch: wtInfo.branch });
    }
    const ups = frames.filter((f) => f.t === "child_update" && f.worktree);
    assert.ok(ups.length >= 2, "两 run 各至少一帧带 worktree 的 update");
    for (const f of ups) {
      assert.deepEqual(f.worktree, { name: wtInfo.name, path: wtInfo.path, branch: wtInfo.branch });
      assert.equal("top" in f.worktree, false);
    }
  } finally {
    if (savedEnv === undefined) delete process.env.PI_CODING_AGENT_DIR;
    else process.env.PI_CODING_AGENT_DIR = savedEnv;
    resetAgentCache();
  }
});
