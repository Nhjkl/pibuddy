// session_queue_test.mjs — 排队/插话计数协议:n=followUp 队列长度(客户端按它把排队气泡转正),
// s=steering 队列长度(待送达插话数,交付后归 0)。hello.queued 只算 followUp;messages.queued
// 保持原语义(含 steering),messages.steering 单独给插话数。
import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createSessionCore } from "../sessions.mjs";
import { createSessionRoutes } from "../session_routes.mjs";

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

// fake session:两条 followUp 排队 + 一条 steering 待送达
function fakeSession() {
  return {
    isStreaming: true,
    pendingMessageCount: 3, // followUp + steering
    getFollowUpMessages: () => ["b", "c"],
    getSteeringMessages: () => ["a"],
    messages: [],
  };
}

test("hello:queued 只算 followUp 队列,steering 单独给待送达插话数", async () => {
  const entry = { s: fakeSession(), clients: new Set(), cwd: os.tmpdir(), seq: 7 };
  let closeCb;
  const written = [];
  const sseRes = { writeHead() {}, write(l) { written.push(l); }, end() {} };
  const routes = createSessionRoutes({
    live: new Map([["s1", entry]]), cmdLock: { run: (fn) => fn() },
    openSession: async () => entry, runPrompt: async () => {}, chatModels: [],
    getModelRuntime: async () => null, broadcast: () => {}, gSend: () => {}, touch: () => {},
    defaultCwd: os.tmpdir(), sessionList: async () => [], simplifiedMessages: (e) => e.s.messages,
    unloadEntry: () => {}, invalidateWorkspaces: () => {}, subagents: null,
  });
  const req = { method: "GET", headers: {}, on(ev, fn) { if (ev === "close") closeCb = fn; } };
  await routes.handle(req, sseRes, new URL("/api/sessions/s1/events", "http://x"), ["api", "sessions", "s1", "events"]);
  closeCb?.(); // 清掉 openSse 的心跳定时器,别吊住测试进程
  const hello = JSON.parse(written[0].slice(6)); // 去掉 "data: " 前缀
  assert.deepEqual(
    { t: hello.t, busy: hello.busy, queued: hello.queued, steering: hello.steering, lastSeq: hello.lastSeq },
    { t: "hello", busy: true, queued: 2, steering: 1, lastSeq: 7 },
  );
});

test("messages 快照:steering 给插话数;queued 语义不变(仍含 steering)", async () => {
  const entry = { s: fakeSession(), clients: new Set(), cwd: os.tmpdir(), seq: 7 };
  const captured = await hitRoutes(
    {
      live: new Map([["s1", entry]]), cmdLock: { run: (fn) => fn() },
      openSession: async () => entry, runPrompt: async () => {}, chatModels: [],
      getModelRuntime: async () => null, broadcast: () => {}, gSend: () => {}, touch: () => {},
      defaultCwd: os.tmpdir(), sessionList: async () => [], simplifiedMessages: (e) => e.s.messages,
      unloadEntry: () => {}, invalidateWorkspaces: () => {}, subagents: null,
    },
    "GET", "/api/sessions/s1/messages",
  );
  assert.equal(captured.code, 200);
  const body = JSON.parse(captured.body);
  assert.equal(body.steering, 1);
  assert.equal(body.queued, 3);
  assert.equal(body.running, true);
  assert.deepEqual(body.messages, []);
});

test("queue_update 广播:帧为 {t:'queue', n=followUp 数, s=steering 数}", async () => {
  const agentDir = fs.mkdtempSync(path.join(os.tmpdir(), "pibuddy-q-agent-"));
  const cwd = fs.mkdtempSync(path.join(os.tmpdir(), "pibuddy-q-cwd-"));
  const saved = process.env.PI_CODING_AGENT_DIR;
  process.env.PI_CODING_AGENT_DIR = agentDir; // 密封 agent 目录:不加载用户扩展/技能
  try {
    const core = createSessionCore({
      config: { defaultCwd: cwd, tempCwd: cwd, idleTtlMs: 30 * 60_000, sweepIntervalMs: 60_000 },
      getModelRuntime: () => ({ getAvailableSnapshot: () => [] }), // 空模型表:只为建会话,不发请求
    });
    const { id } = await core.open({ cwd });
    const entry = core.live.get(id);
    const frames = [];
    entry.clients.add({ write: (l) => frames.push(l) });
    await entry.s.followUp("b");
    await entry.s.followUp("c");
    await entry.s.steer("a"); // 走 SDK _queueSteer:进 steering 队列,不进 followUp
    assert.deepEqual(
      frames.map((l) => JSON.parse(l.slice(6))).map(({ t, n, s }) => ({ t, n, s })), // 去掉 "data: " 前缀
      [{ t: "queue", n: 1, s: 0 }, { t: "queue", n: 2, s: 0 }, { t: "queue", n: 2, s: 1 }],
    );
    await core.settleAndDisposeAll();
  } finally {
    process.env.PI_CODING_AGENT_DIR = saved;
    fs.rmSync(agentDir, { recursive: true, force: true });
    fs.rmSync(cwd, { recursive: true, force: true });
  }
});
