// subagents_test.mjs — 子代理纯逻辑:frontmatter 解析 / agent 发现 / 名册与未知 agent / 历史查找 / 摘要
import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { parseAgentMeta, listAgents, resetAgentCache, createSubagentRuntime, findHistoricalRun } from "../subagents.mjs";
import { simplifyMessage, toolTitle } from "../messages.mjs";
import { createSessionCore } from "../sessions.mjs";
import { createSessionRoutes } from "../session_routes.mjs";

function tmpDir() {
  return fs.mkdtempSync(path.join(os.tmpdir(), "pibuddy-agents-"));
}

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

test("listAgents: 用户级 + 项目级(同名用户级优先)", () => {
  const agentDir = tmpDir();
  const cwd = tmpDir();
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
  fs.rmSync(agentDir, { recursive: true, force: true });
  fs.rmSync(cwd, { recursive: true, force: true });
  resetAgentCache();
});

test("listAgents: 空/缺目录返回空数组", () => {
  resetAgentCache();
  assert.deepEqual(listAgents(tmpDir(), tmpDir()), []);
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

test("makeExtension: 注册 subagent 工具;无参调用回名册;未知 agent 回可用列表", async () => {
  const agentDir = tmpDir();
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
  const ctx = { cwd: tmpDir(), model: undefined, thinkingLevel: undefined };
  const roster = await captured.tool.execute("call1", {}, undefined, null, ctx);
  assert.match(roster.content[0].text, /scout：侦察/);
  const miss = await captured.tool.execute("call2", { agent: "ghost", task: "x" }, undefined, null, ctx);
  assert.match(miss.content[0].text, /找不到子代理：ghost/);
  assert.match(miss.content[0].text, /scout/);
  if (savedEnv === undefined) delete process.env.PI_CODING_AGENT_DIR;
  else process.env.PI_CODING_AGENT_DIR = savedEnv;
  fs.rmSync(agentDir, { recursive: true, force: true });
  resetAgentCache();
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

// ---- 装配级回归:subagents 必须从 core 透传到 routes,否则 /children 永远落兜底 404 ----
const stubRuntime = {
  findRun: (sid, runId) => (runId === "rr" ? { runId: "rr", agent: "scout", task: "t", status: "completed", steps: 1, elapsedMs: 10, result: "ok", events: [] } : undefined),
  runSnapshot: (r) => ({ runId: r.runId, agent: r.agent, task: r.task, status: r.status, steps: r.steps, elapsedMs: r.elapsedMs, result: r.result, events: [] }),
  abortRun: () => false,
  abortBySession: () => {},
};

function fakeRes() {
  const captured = {};
  return {
    captured,
    writeHead(code, headers) { captured.code = code; captured.headers = headers; },
    end(body) { captured.body = body; },
  };
}

async function hitRoutes(deps, method, pathname) {
  const url = new URL(pathname, "http://x");
  const parts = url.pathname.split("/").filter(Boolean);
  const res = fakeRes();
  const routes = createSessionRoutes(deps);
  await routes.handle({ method, headers: {}, on: () => {} }, res, url, parts);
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

test("tool_result 钩子:含失败/中止 run 时返回 { isError: true },正常时无返回值", async () => {
  const agentDir = tmpDir();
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
    fs.rmSync(agentDir, { recursive: true, force: true });
    resetAgentCache();
  }
});
