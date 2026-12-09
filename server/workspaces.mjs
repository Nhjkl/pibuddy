// workspaces.mjs — 工作区列表派生 + 置顶/隐藏偏好
// 「最近用过」=「最近有会话」,不落盘;置顶/隐藏存 ~/.pi/agent/pibuddy-workspaces.json(原子写 0600)。
// live 会话表经 createWorkspaces({ live, tempCwd, unloadEntry }) 注入:派生列表时只读(统计运行中会话),
// clear-sessions 逐出空闲会话时经 unloadEntry(统一卸载路径)。
import os from "node:os";
import path from "node:path";
import fs from "node:fs";
import { SessionManager, getAgentDir } from "@earendil-works/pi-coding-agent";
import { send, readBody } from "./http.mjs";

// 目录可读可进(R_OK|X_OK):派生列表与 recent 补全都靠这个探测,探测失败即不展示
async function dirReadable(real) {
  await fs.promises.access(real, fs.constants.R_OK | fs.constants.X_OK);
}

// body.cwd 单个或 body.cwds 数组 → 绝对路径字符串数组(hide 与 clear-sessions 共用)
function cwdListFromBody(body) {
  return (Array.isArray(body.cwds) ? body.cwds : [body.cwd]).filter(
    (p) => typeof p === "string" && path.isAbsolute(p),
  );
}

export function createWorkspaces({ live, tempCwd, unloadEntry }) {
  const WORKSPACE_PREFS = path.join(getAgentDir(), "pibuddy-workspaces.json");
  let wsCache = null; // { at, items } — 派生结果缓存 30s;openSession/删会话时 invalidate()

  // 置顶/偏好:读不到或损坏视为空
  async function readWorkspacePrefs() {
    const clean = (a) =>
      Array.isArray(a) ? a.filter((p) => typeof p === "string" && path.isAbsolute(p)) : [];
    try {
      const j = JSON.parse(await fs.promises.readFile(WORKSPACE_PREFS, "utf8"));
      return { version: 1, pins: clean(j.pins), hidden: clean(j.hidden) };
    } catch {}
    return { version: 1, pins: [], hidden: [] };
  }

  async function writeWorkspacePrefs(prefs) {
    const tmp = `${WORKSPACE_PREFS}.tmp`;
    await fs.promises.writeFile(tmp, JSON.stringify(prefs, null, 2), { mode: 0o600 });
    await fs.promises.rename(tmp, WORKSPACE_PREFS);
  }

  // 扫 sessions 目录全部会话头,按 cwd 聚合(realpath 归一并合并软链重复;
  // 目录不存在/不可进直接不返回,/tmp 与临时目录排除)
  async function deriveWorkspaces() {
    if (wsCache && Date.now() - wsCache.at < 30e3) return wsCache.items;
    const rootsDir = path.join(getAgentDir(), "sessions");
    let dirs = [];
    try {
      dirs = (await fs.promises.readdir(rootsDir, { withFileTypes: true })).filter((d) => d.isDirectory());
    } catch {
      return [];
    }
    const excluded = new Set([path.resolve(tempCwd), "/tmp"]);
    const runningByCwd = new Map(); // realpath → 在跑会话数
    for (const e of live.values()) {
      if (!e.s?.isStreaming || !e.cwd) continue;
      const real = await fs.promises.realpath(e.cwd).catch(() => null);
      if (real) runningByCwd.set(real, (runningByCwd.get(real) || 0) + 1);
    }
    const realCache = new Map(); // 原始 cwd → realpath|null
    const byReal = new Map();
    for (const d of dirs) {
      let sessions = [];
      try {
        sessions = await SessionManager.listAll(path.join(rootsDir, d.name));
      } catch {}
      for (const s of sessions) {
        const raw = path.resolve(s.cwd || "");
        if (!raw) continue;
        let real = realCache.get(raw);
        if (real === undefined) {
          try {
            real = await fs.promises.realpath(raw);
            await dirReadable(real);
          } catch {
            real = null; // 目录被删/无权限:不进列表(置顶记录留在偏好文件里)
          }
          realCache.set(raw, real);
        }
        if (!real || excluded.has(real)) continue;
        const item =
          byReal.get(real) ||
          { cwd: real, name: path.basename(real), parent: path.dirname(real), sessionCount: 0, running: 0, modified: 0 };
        item.sessionCount += 1;
        // SessionManager.listAll 的 modified 是 ISO 字符串(如 "2026-11-09T13:31:58.392Z"),归一到 ms
        const m = typeof s.modified === "number" ? s.modified : Date.parse(s.modified) || 0;
        if (m > item.modified) item.modified = m;
        byReal.set(real, item);
      }
    }
    const items = [...byReal.values()];
    for (const item of items) item.running = runningByCwd.get(item.cwd) || 0;
    items.sort((a, b) => b.modified - a.modified);
    wsCache = { at: Date.now(), items };
    return items;
  }

  function invalidate() {
    wsCache = null; // 会话文件增删后调用:派生缓存失效
  }

  // realpath 失败退回字面 resolve:目录刚被删时仍能按 slug 匹配找会话文件
  async function realOf(p) {
    try {
      return await fs.promises.realpath(p);
    } catch {
      return path.resolve(p);
    }
  }

  // 删除工作区(可批量)的全部本地会话文件。正在运行任务的会话跳过保留;
  // 其它在内存中打开的空闲会话先逐出再删——不逐出会被 liveFiles 挡住删不掉,
  // 目录会带着残余会话在派生列表里复活
  async function clearSessions(req, res) {
    const body = await readBody(req);
    const list = cwdListFromBody(body);
    if (!list.length) return send(res, 400, { error: "cwd/cwds required" });
    const want = new Set();
    for (const c of list) want.add(await realOf(c));
    for (const [id, e] of [...live]) {
      if (!e.s?.sessionFile || e.s.isStreaming || !e.cwd) continue;
      if (!want.has(await realOf(e.cwd))) continue;
      await unloadEntry(id, e); // 单个坏会话不阻断批量(swallowDispose 默认 true)
    }
    const liveFiles = new Set([...live.values()].map((e) => e.s?.sessionFile).filter(Boolean));
    let deleted = 0;
    let skipped = 0;
    for (const c of list) {
      let sessions = [];
      try {
        sessions = await SessionManager.list(await realOf(c));
      } catch {}
      for (const s of sessions) {
        if (liveFiles.has(s.path)) {
          skipped++;
          continue;
        }
        try {
          await fs.promises.rm(s.path, { force: true });
          deleted++;
        } catch {
          skipped++;
        }
      }
    }
    invalidate();
    return send(res, 200, { ok: true, deleted, skipped });
  }

  // 处理 GET /api/workspaces、POST /api/workspaces/pin、POST /api/workspaces/hide、POST /api/workspaces/clear-sessions。命中并回包返回 true。
  async function handle(req, res, url) {
    // 工作区列表:服务端派生 + 客户端 recent 兜底(切过但还没会话的目录);排序客户端做
    if (url.pathname === "/api/workspaces" && req.method === "GET") {
      let recent = [];
      try {
        recent = JSON.parse(url.searchParams.get("recent") || "[]");
      } catch {}
      if (!Array.isArray(recent)) recent = [];
      recent = recent.filter((p) => typeof p === "string" && path.isAbsolute(p)).slice(0, 16);
      const derived = await deriveWorkspaces();
      const prefs = await readWorkspacePrefs();
      const pinSet = new Set(prefs.pins);
      const hiddenSet = new Set(prefs.hidden);
      const items = derived.filter((w) => !hiddenSet.has(w.cwd));
      for (const w of items) w.pinned = pinSet.has(w.cwd);
      const seen = new Set(items.map((w) => w.cwd));
      for (const r of recent) {
        if (seen.has(r)) continue;
        let real = null;
        try {
          real = await fs.promises.realpath(r);
          await dirReadable(real);
        } catch {}
        if (!real || seen.has(real) || hiddenSet.has(real)) continue;
        seen.add(real);
        items.push({
          cwd: real,
          name: path.basename(real),
          parent: path.dirname(real),
          sessionCount: 0,
          running: 0,
          modified: 0,
          pinned: pinSet.has(real),
          fromRecent: true,
        });
      }
      send(res, 200, { home: os.homedir(), pins: prefs.pins, hidden: prefs.hidden, workspaces: items });
      return true;
    }

    // 置顶/取消置顶工作区(存偏好文件,手机/网页共用一台服务器即同步)
    if (url.pathname === "/api/workspaces/pin" && req.method === "POST") {
      const body = await readBody(req);
      const cwd = path.resolve(typeof body.cwd === "string" ? body.cwd : "");
      if (!path.isAbsolute(cwd)) {
        send(res, 400, { error: "cwd must be absolute" });
        return true;
      }
      const prefs = await readWorkspacePrefs();
      const pins = prefs.pins.filter((p) => p !== cwd);
      if (body.pinned !== false) pins.unshift(cwd); // 最近置顶在前
      if (pins.length > 50) pins.length = 50;
      await writeWorkspacePrefs({ version: 1, pins, hidden: prefs.hidden });
      send(res, 200, { ok: true, pins, hidden: prefs.hidden });
      return true;
    }

    // 隐藏/恢复工作区条目(不动会话文件)。cwd 单个或 cwds 数组;隐藏时顺带移出置顶
    if (url.pathname === "/api/workspaces/hide" && req.method === "POST") {
      const body = await readBody(req);
      const list = cwdListFromBody(body).map((p) => path.resolve(p));
      if (!list.length) {
        send(res, 400, { error: "cwd/cwds required" });
        return true;
      }
      const prefs = await readWorkspacePrefs();
      const set = new Set(prefs.hidden);
      if (body.hidden === false) {
        for (const c of list) set.delete(c);
      } else {
        for (const c of list) set.add(c);
        prefs.pins = prefs.pins.filter((p) => !set.has(p)); // 隐藏即取消置顶
      }
      const hidden = [...set].slice(-200); // 上限防膨胀
      await writeWorkspacePrefs({ version: 1, pins: prefs.pins, hidden });
      send(res, 200, { ok: true, pins: prefs.pins, hidden });
      return true;
    }

    if (url.pathname === "/api/workspaces/clear-sessions" && req.method === "POST") {
      await clearSessions(req, res);
      return true;
    }

    return false;
  }

  return { invalidate, handle }; // 派生/偏好读写是内部步骤,不对外
}
