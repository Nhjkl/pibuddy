// workspaces.mjs — 工作区列表派生 + 置顶偏好 + 从列表移除(hidden)
// 「最近用过」=「最近有会话」,不落盘;置顶/移除记录存 ~/.pi/agent/pibuddy-workspaces.json(原子写 0600)。
// live 会话表经 createWorkspaces({ live, tempCwd }) 注入:派生列表时只读(统计运行中会话)。
import os from "node:os";
import path from "node:path";
import fs from "node:fs";
import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { SessionManager, getAgentDir } from "@earendil-works/pi-coding-agent";
import { send, readBody } from "./http.mjs";
import { createTtlCache, createCmdLock } from "./concurrency.mjs";

// pin/hide 的读-改-写串行:偏好文件只有一份,多端并发写会互相覆盖(后写丢前写),
// 两个写路径都必须经同一把锁包住整个读-算-写
const prefsLock = createCmdLock();

const RECENT_MAX = 16; // recent 兜底回包上限:客户端最近列表的可视规模,再多只增噪音
const HIDDEN_MAX = 200; // hidden 记录上限:防偏好文件无限膨胀,超限丢最旧

// 目录可读可进(R_OK|X_OK):派生列表与 recent 补全都靠这个探测,探测失败即不展示
async function dirReadable(real) {
  await fs.promises.access(real, fs.constants.R_OK | fs.constants.X_OK);
}

// git toplevel 解析(worktree 归属锚点):cwd 非 git/不存在/git 不在 PATH 等任何
// 失败一律回 null,不抛。调用方是逐目录项调用,经 deriveWorkspaces 的 TTL 缓存限频
const execFileP = promisify(execFile); // 裸 execFile 无回调时回 ChildProcess,不是 stdout/stderr

export async function resolveRepoTop(cwd) {
  try {
    const { stdout } = await execFileP("git", ["rev-parse", "--show-toplevel"], { cwd, timeout: 5e3 });
    return stdout.trim() || null;
  } catch {
    return null;
  }
}

export function createWorkspaces({ live, tempCwd }) {
  const WORKSPACE_PREFS = path.join(getAgentDir(), "pibuddy-workspaces.json");
  const wsCache = createTtlCache(30e3); // 派生结果缓存 30s;openSession/删会话时 invalidate()

  // /tmp 与临时目录不算工作区(临时会话只由客户端的「临时会话」伪节点承载):
  // 派生列表与 recent 兜底共用这份排除集。元素放 resolve + realpath 两种形态,
  // 会话 cwd 与 recent 都是 realpath 后再比对(macOS 的 os.tmpdir() 与 /tmp 都在
  // /var 软链下,只 path.resolve 会对不上 /private 前缀);目录尚不存在时只有
  // resolve 形态可用
  const excluded = new Set([path.resolve(tempCwd), path.resolve("/tmp")]);
  for (const p of [tempCwd, "/tmp"]) {
    try {
      excluded.add(fs.realpathSync(path.resolve(p)));
    } catch {
      // 目录还不存在:只挡 resolve 形态
    }
  }

  // 置顶/移除偏好:读不到或损坏视为空
  async function readWorkspacePrefs() {
    const clean = (a) =>
      Array.isArray(a) ? a.filter((p) => typeof p === "string" && path.isAbsolute(p)) : [];
    try {
      const j = JSON.parse(await fs.promises.readFile(WORKSPACE_PREFS, "utf8"));
      return { version: 1, pins: clean(j.pins), hidden: clean(j.hidden) };
    } catch {
      // 偏好文件读不到/损坏(首次运行、手改坏):视为空,不挡列表
    }
    return { version: 1, pins: [], hidden: [] };
  }

  async function writeWorkspacePrefs(prefs) {
    const tmp = `${WORKSPACE_PREFS}.tmp`;
    await fs.promises.writeFile(tmp, JSON.stringify(prefs, null, 2), { mode: 0o600 });
    await fs.promises.rename(tmp, WORKSPACE_PREFS);
  }

  // 扫 sessions 目录全部会话头,按 cwd 聚合(realpath 归一并合并软链重复;
  // 目录不存在/不可进直接不返回;/tmp 与临时目录不算工作区,经上方 excluded
  // 排除,该集合同样用于 GET 的 recent 兜底)
  async function deriveWorkspaces() {
    return wsCache.get("all", async () => {
    const rootsDir = path.join(getAgentDir(), "sessions");
    let dirs = [];
    try {
      dirs = (await fs.promises.readdir(rootsDir, { withFileTypes: true })).filter((d) => d.isDirectory());
    } catch {
      return [];
    }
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
      } catch {
        // 单个会话目录读不了(权限/损坏):跳过,它不产出工作区条目
      }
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
    // repo 逐项串行(目录级小列表);整段在 wsCache TTL 缓存内,30s 至多一轮,天然限频
    for (const item of items) item.repo = await resolveRepoTop(item.cwd);
    return items;
    });
  }

  function invalidate() {
    wsCache.clear(); // 会话文件增删后调用:派生缓存失效
  }

  // worktree 折叠组的会话计数:cwd → {count, running}。直接复用 deriveWorkspaces
  // 的派生项(sessionCount/running 已算好),与之共享同一份 30s TTL 缓存,零额外扫描;
  // 键是 realpath 归一后的 cwd,调用方须用同口径路径精确查(查不到按 0 处理)
  async function stats() {
    const items = await deriveWorkspaces();
    return new Map(items.map((w) => [w.cwd, { count: w.sessionCount, running: w.running }]));
  }

  // 处理 GET /api/workspaces、POST /api/workspaces/pin、POST /api/workspaces/hide。命中并回包返回 true。
  async function handle(req, res, url) {
    // 工作区列表:服务端派生 + 客户端 recent 兜底(切过但还没会话的目录);排序客户端做。
    // 兜底同样经 excluded 排除临时目录:客户端 recentCwds 里历史残留的 tempCwd 不回显
    if (url.pathname === "/api/workspaces" && req.method === "GET") {
      let recent = [];
      try {
        recent = JSON.parse(url.searchParams.get("recent") || "[]");
      } catch {
        // recent 参数非 JSON:客户端坏参,按空列表兜底
      }
      if (!Array.isArray(recent)) recent = [];
      recent = recent.filter((p) => typeof p === "string" && path.isAbsolute(p)).slice(0, RECENT_MAX);
      const derived = await deriveWorkspaces();
      const prefs = await readWorkspacePrefs();
      const pinSet = new Set(prefs.pins);
      const hiddenSet = new Set(prefs.hidden);
      const items = derived
        .filter((w) => !hiddenSet.has(w.cwd))
        .map((w) => ({ ...w, pinned: pinSet.has(w.cwd) }));
      const seen = new Set(items.map((w) => w.cwd));
      for (const r of recent) {
        if (seen.has(r)) continue;
        let real = null;
        try {
          real = await fs.promises.realpath(r);
          await dirReadable(real);
        } catch {
          // recent 目录不存在/不可读:跳过该条兜底
        }
        if (!real || seen.has(real) || hiddenSet.has(real) || excluded.has(real)) continue;
        seen.add(real);
        items.push({
          cwd: real,
          name: path.basename(real),
          parent: path.dirname(real),
          sessionCount: 0,
          running: 0,
          modified: 0,
          repo: null, // recent 兜底只有目录本身,不探 git
          pinned: pinSet.has(real),
          fromRecent: true,
        });
      }
      send(res, 200, {
        home: os.homedir(),
        pins: prefs.pins,
        hidden: prefs.hidden,
        workspaces: items,
      });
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
      let pins;
      await prefsLock.run("ws-prefs", async () => {
        const prefs = await readWorkspacePrefs();
        pins = prefs.pins.filter((p) => p !== cwd);
        if (body.pinned !== false) pins.unshift(cwd); // 最近置顶在前
        if (pins.length > 50) pins.length = 50;
        // 置顶不动移除记录:恢复显示后置顶状态还在
        await writeWorkspacePrefs({ version: 1, pins, hidden: prefs.hidden });
      });
      send(res, 200, { ok: true, pins });
      return true;
    }

    // 从列表移除/恢复:只记偏好不删文件;恢复入口是「添加工作区」(客户端选目录后发 hidden:false)
    if (url.pathname === "/api/workspaces/hide" && req.method === "POST") {
      const body = await readBody(req);
      const raw = typeof body.cwd === "string" ? body.cwd : "";
      // 先验原始入参再 resolve:resolve("") 会落到服务端 cwd,缺参数就把根工作区藏了
      if (!path.isAbsolute(raw)) {
        send(res, 400, { error: "cwd must be absolute" });
        return true;
      }
      const resolved = path.resolve(raw);
      // 过滤键与 GET 一致用 realpath:客户端发的是选择器拼接路径,settings.cwd 可能是软链,
      // 只 resolve 不解链会对不上 GET 的派生项,解除移除就静默失效;目录已删时退回 resolve 值
      const key = await fs.promises.realpath(resolved).catch(() => resolved);
      let hidden;
      await prefsLock.run("ws-prefs", async () => {
        const prefs = await readWorkspacePrefs();
        const rest = prefs.hidden.filter((p) => p !== key);
        hidden = body.hidden === false ? rest : [...rest, key].slice(-HIDDEN_MAX); // 上限防偏好文件膨胀
        await writeWorkspacePrefs({ version: 1, pins: prefs.pins, hidden });
      });
      send(res, 200, { ok: true, hidden });
      return true;
    }

    return false;
  }

  return { invalidate, handle, stats }; // 派生/偏好读写是内部步骤,不对外
}
