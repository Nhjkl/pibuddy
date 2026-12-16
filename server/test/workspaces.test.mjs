import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { EventEmitter } from "node:events";
import { createWorkspaces } from "../workspaces.mjs";

// /api/workspaces 的 hide 行为:agentDir 用 PI_CODING_AGENT_DIR 密封到临时目录,
// 绝不碰真实 ~/.pi/agent(读写 pibuddy-workspaces.json)。派生列表需要 sessions 目录,
// 这里直接用 recent 塞一个存在的目录来驱动 GET 的可见性判断。
// hide 的存储键归一到 realpath(macOS 的 os.tmpdir() 在 /var 下,真实路径带 /private 前缀),
// 断言一律用 fs.realpathSync 后的值。

const tmp = () => fs.mkdtempSync(path.join(os.tmpdir(), "pbs-ws-"));

function mockRes() {
  return {
    code: 0,
    body: "",
    writeHead(code) {
      this.code = code;
    },
    end(b) {
      this.body += b ?? "";
    },
  };
}

function mockReq(body, method = "POST") {
  const req = new EventEmitter();
  req.method = method;
  queueMicrotask(() => {
    if (body !== undefined) req.emit("data", JSON.stringify(body));
    req.emit("end");
  });
  return req;
}

const jget = (res) => (res.body ? JSON.parse(res.body) : null);

const seal = (dir) => {
  const saved = process.env.PI_CODING_AGENT_DIR;
  process.env.PI_CODING_AGENT_DIR = dir;
  return () => {
    if (saved === undefined) delete process.env.PI_CODING_AGENT_DIR;
    else process.env.PI_CODING_AGENT_DIR = saved;
    fs.rmSync(dir, { recursive: true, force: true });
  };
};

test("workspaces: hide 记偏好并过滤列表,false 恢复,pin 不动 hidden,缺 cwd 400", async () => {
  const dir = tmp();
  const restore = seal(dir);
  const prefsFile = path.join(dir, "pibuddy-workspaces.json");
  const real = fs.realpathSync(dir); // hide 存的是 realpath 键
  const recentQ = `?recent=${encodeURIComponent(JSON.stringify([dir]))}`;
  try {
    const ws = createWorkspaces({ live: new Map(), tempCwd: "/tmp" });

    // ① hide 加入:GET 的 hidden 含 realpath 键,workspaces 不含它(recent 兜底也跳过)
    let res = mockRes();
    await ws.handle(mockReq({ cwd: dir, hidden: true }), res, new URL("http://x/api/workspaces/hide"));
    assert.equal(res.code, 200);
    assert.deepEqual(jget(res), { ok: true, hidden: [real] });

    res = mockRes();
    await ws.handle(mockReq(undefined, "GET"), res, new URL(`http://x/api/workspaces${recentQ}`));
    const hidden = jget(res);
    assert.equal(res.code, 200);
    assert.deepEqual(hidden.hidden, [real]);
    assert.deepEqual(hidden.workspaces, []);

    // ② hidden:false 幂等删除;恢复后 recent 兜底重新可见(cwd 以 realpath 返回)
    for (let i = 0; i < 2; i++) {
      res = mockRes();
      await ws.handle(mockReq({ cwd: dir, hidden: false }), res, new URL("http://x/api/workspaces/hide"));
      assert.equal(res.code, 200);
      assert.deepEqual(jget(res), { ok: true, hidden: [] });
    }
    res = mockRes();
    await ws.handle(mockReq(undefined, "GET"), res, new URL(`http://x/api/workspaces${recentQ}`));
    assert.deepEqual(jget(res).workspaces.map((w) => w.cwd), [real]);

    // ③ pin 写入后 hidden 仍在(恢复后置顶状态不被移除记录抹掉)
    await ws.handle(mockReq({ cwd: dir, hidden: true }), mockRes(), new URL("http://x/api/workspaces/hide"));
    res = mockRes();
    await ws.handle(mockReq({ cwd: dir, pinned: true }), res, new URL("http://x/api/workspaces/pin"));
    assert.equal(res.code, 200);
    const prefs = JSON.parse(fs.readFileSync(prefsFile, "utf8"));
    assert.deepEqual(prefs, { version: 1, pins: [dir], hidden: [real] });

    // ④ 缺 cwd / 非绝对路径 → 400,且坏请求不破坏已有偏好
    res = mockRes();
    await ws.handle(mockReq({ hidden: true }), res, new URL("http://x/api/workspaces/hide"));
    assert.equal(res.code, 400);
    res = mockRes();
    await ws.handle(mockReq({ cwd: "rel/path", hidden: true }), res, new URL("http://x/api/workspaces/hide"));
    assert.equal(res.code, 400);
    assert.deepEqual(JSON.parse(fs.readFileSync(prefsFile, "utf8")), {
      version: 1,
      pins: [dir],
      hidden: [real],
    });
  } finally {
    restore();
  }
});

test("workspaces: pin 后 hide 不抹 pins", async () => {
  const dir = tmp();
  const restore = seal(dir);
  const prefsFile = path.join(dir, "pibuddy-workspaces.json");
  const real = fs.realpathSync(dir);
  try {
    const ws = createWorkspaces({ live: new Map(), tempCwd: "/tmp" });

    let res = mockRes();
    await ws.handle(mockReq({ cwd: dir, pinned: true }), res, new URL("http://x/api/workspaces/pin"));
    assert.equal(res.code, 200);
    assert.deepEqual(JSON.parse(fs.readFileSync(prefsFile, "utf8")), {
      version: 1,
      pins: [dir],
      hidden: [],
    });

    res = mockRes();
    await ws.handle(mockReq({ cwd: dir, hidden: true }), res, new URL("http://x/api/workspaces/hide"));
    assert.equal(res.code, 200);
    assert.deepEqual(JSON.parse(fs.readFileSync(prefsFile, "utf8")), {
      version: 1,
      pins: [dir],
      hidden: [real],
    });
  } finally {
    restore();
  }
});

test("workspaces: hide 过滤 sessions 派生的工作区(软链路径也能对上)", async () => {
  const dir = tmp();
  const restore = seal(dir);
  const proj = path.join(dir, "proj");
  fs.mkdirSync(proj, { recursive: true });
  const link = path.join(dir, "proj-link");
  fs.symlinkSync(proj, link); // 客户端可能发选择器拼接的软链路径
  const sessDir = path.join(dir, "sessions", "sess-proj");
  fs.mkdirSync(sessDir, { recursive: true });
  fs.writeFileSync(
    path.join(sessDir, "s1.jsonl"),
    `${JSON.stringify({ type: "session", id: "s1", cwd: proj, timestamp: "2026-12-01T10:00:00.000Z" })}\n`,
  );
  try {
    const ws = createWorkspaces({ live: new Map(), tempCwd: "/tmp" });
    const real = fs.realpathSync(proj);

    // 派生列表里能看到 proj(cwd 已归一到 realpath)
    let res = mockRes();
    await ws.handle(mockReq(undefined, "GET"), res, new URL("http://x/api/workspaces"));
    assert.equal(res.code, 200);
    assert.deepEqual(jget(res).workspaces.map((w) => w.cwd), [real]);

    // 用软链路径 hide,服务端归一到 realpath 后照样命中
    res = mockRes();
    await ws.handle(mockReq({ cwd: link, hidden: true }), res, new URL("http://x/api/workspaces/hide"));
    assert.equal(res.code, 200);
    assert.deepEqual(jget(res), { ok: true, hidden: [real] });

    // 再 GET:派生列表过滤掉,hidden 里是 realpath 键
    res = mockRes();
    await ws.handle(mockReq(undefined, "GET"), res, new URL("http://x/api/workspaces"));
    assert.deepEqual(jget(res).workspaces, []);
    assert.deepEqual(jget(res).hidden, [real]);
  } finally {
    restore();
  }
});

test("workspaces: recent 兜底排除临时目录与 /tmp(realpath 归一,软链路径也命中)", async () => {
  const dir = tmp();
  const restore = seal(dir);
  const scratch = path.join(dir, "scratch");
  const other = path.join(dir, "other");
  const link = path.join(dir, "link");
  fs.mkdirSync(scratch, { recursive: true });
  fs.mkdirSync(other, { recursive: true });
  fs.symlinkSync(scratch, link); // 客户端可能发选择器拼接的软链路径
  try {
    const ws = createWorkspaces({ live: new Map(), tempCwd: scratch });
    const recentQ = `?recent=${encodeURIComponent(
      JSON.stringify([scratch, link, "/tmp", other]),
    )}`;
    const res = mockRes();
    await ws.handle(mockReq(undefined, "GET"), res, new URL(`http://x/api/workspaces${recentQ}`));
    assert.equal(res.code, 200);
    // scratch(直接路径)与 link(软链,realpath 后同 scratch)都被排除集挡下,
    // /tmp 整个被排除,只剩 other
    assert.deepEqual(jget(res).workspaces.map((w) => w.cwd), [fs.realpathSync(other)]);
  } finally {
    restore();
  }
});
