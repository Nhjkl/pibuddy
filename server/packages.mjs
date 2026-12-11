// packages.mjs — /api/packages:Pi 包(npm:/git:/本地路径)的列表、更新检查、更新、安装与卸载
// 包是 skill/扩展/提示词/主题的分发单位(pi install / pi list / pi update / pi remove 管的就是这些),这里给它们一个手机端入口。
// 所有会动磁盘/联网的操作都走 SDK 的 DefaultPackageManager(与 pi CLI 同一份实现):版本读 installedPath/package.json,
// 更新检查走 checkForAvailableUpdates()(联网,默认不查,?updates=1 才查);安装/卸载走 installAndPersist/removeAndPersist
// (改前备份 settings.json,与 skill 启停同一套 backup);进度经全局通道 package_progress 推给客户端。
// 同一时刻只允许一个长操作在跑:它们会跑 npm/git,并发跑容易撞锁;重复请求 409。
import fs from "node:fs";
import path from "node:path";
import { DefaultPackageManager, SettingsManager, getAgentDir } from "@earendil-works/pi-coding-agent";
import { send, readBody } from "./http.mjs";
import { createInflight } from "./concurrency.mjs";
import { backup } from "./skills.mjs";
import { isProjectTrusted, trustProject } from "./trust.mjs";

const LIST_TTL = 30_000; // 列表缓存:settings 变动少;install/update/remove 后主动清

// 与 SDK package-manager.js 同一口径:PI_OFFLINE=1/true/yes
const isOffline = () => {
  const v = process.env.PI_OFFLINE;
  return !!v && (v === "1" || v.toLowerCase() === "true" || v.toLowerCase() === "yes");
};

const readVersion = (dir) => {
  try {
    return JSON.parse(fs.readFileSync(path.join(dir, "package.json"), "utf8")).version ?? null;
  } catch {
    return null;
  }
};

// 包源 → 短名:npm:@scope/pkg@1.2 → @scope/pkg;git:github.com/x/y@ref → x/y;本地路径 → 末段目录名
export function packageName(source) {
  let s = String(source ?? "").trim();
  if (s.startsWith("npm:")) return s.slice(4).replace(/(?<=.)@[^@]+$/, "") || s;
  const isGit = s.startsWith("git:") || s.includes("://");
  if (s.startsWith("git:")) s = s.slice(4);
  if (s.includes("://")) s = s.slice(s.indexOf("://") + 3);
  s = s.replace(/@[^/@]+$/, "");
  if (s.endsWith(".git")) s = s.slice(0, -4);
  const segs = s.split("/").filter((x) => x && x !== "." && x !== "..");
  if (!segs.length) return s;
  return (isGit && segs.length > 2 ? segs.slice(-2) : isGit ? segs : [segs.at(-1)]).join("/");
}

// 安装入口只认三种写法。SDK 的 parseSource 对认不出的串一律按本地路径处理(拼到 cwd 下),
// 打错前缀的 "nmp:x" 会变成 "Path does not exist: <cwd>/nmp:x",这里提前拦住给出格式提示
export function sourceKind(s) {
  if (/^npm:@?[A-Za-z0-9_.\/-]+(?:@[A-Za-z0-9_.^~*-]+)?$/.test(s)) return "npm";
  if (/^git:\S+$/.test(s) || /^https?:\/\/\S+$/.test(s)) return "git";
  if (s.startsWith("/") || s.startsWith("~")) return "local";
  return null;
}

const settingsFileFor = (cwd, scope) =>
  scope === "project" ? path.join(cwd, ".pi", "settings.json") : path.join(getAgentDir(), "settings.json");

// 返回 { handle, running }
export function createPackages({ defaultCwd, gSend = () => {}, onChanged = () => {} }) {
  const cache = new Map(); // cwd -> { at, payload }
  const inflight = createInflight();
  let active = null; // { source|null, cwd, started }

  function makePm(cwd, { trusted } = {}) {
    const agentDir = getAgentDir();
    return new DefaultPackageManager({
      cwd,
      agentDir,
      // 未信任的项目不读 .pi/settings.json(与 pi 一致);--local 安装是用户对着本项目的明确选择,按下去即信任
      settingsManager: SettingsManager.create(cwd, agentDir, { projectTrusted: trusted ?? isProjectTrusted(cwd, agentDir) }),
      commandOutput: "capture", // 不碰终端:输出截尾进错误消息,git/ssh 不交互
    });
  }

  // 列表本体:配置的包 + 已装版本 + 它贡献了多少 skill/扩展(走一次 resolve,与真实会话同源)
  async function build(cwd) {
    const pm = makePm(cwd);
    const configured = pm.listConfiguredPackages();
    const resolved = await pm.resolve(() => Promise.resolve("skip"));
    const count = (list) => {
      const bySrc = new Map();
      for (const r of list) {
        if (r.metadata?.origin !== "package") continue;
        const key = `${r.metadata.scope}\0${r.metadata.source}`;
        bySrc.set(key, (bySrc.get(key) ?? 0) + 1);
      }
      return bySrc;
    };
    const sk = count(resolved.skills);
    const ex = count(resolved.extensions);
    const packages = configured.map((p) => {
      const key = `${p.scope}\0${p.source}`;
      const version = p.installedPath ? readVersion(p.installedPath) : null;
      return {
        source: p.source,
        name: packageName(p.source),
        scope: p.scope,
        filtered: p.filtered, // settings 里是对象形态(带 skills/extensions 过滤键)
        installed: !!p.installedPath,
        installedPath: p.installedPath ?? null,
        version,
        skills: sk.get(key) ?? 0,
        extensions: ex.get(key) ?? 0,
        update: null, // { version } | null:只有 ?updates=1 才填
      };
    });
    return {
      packages,
      failures: (resolved.installFailures ?? []).map((f) => ({ source: f.source, scope: f.scope, message: f.message ?? String(f) })),
      offline: isOffline(),
      cwd,
    };
  }

  async function list(cwd, { force = false, updates = false } = {}) {
    const hit = cache.get(cwd);
    const fresh = !force && hit && Date.now() - hit.at < LIST_TTL ? hit.payload : await inflight.run(cwd, () => build(cwd).catch(() => null));
    if (!fresh) return { packages: [], failures: [], offline: isOffline(), cwd, error: "resolve failed" };
    cache.set(cwd, { at: Date.now(), payload: fresh });
    const base = { ...fresh, offline: isOffline() };
    if (!updates || base.offline) return base;
    // 更新检查要联网(npm view / git ls-remote),每次点都现查,不进缓存
    let available;
    try {
      available = await makePm(cwd).checkForAvailableUpdates();
    } catch (e) {
      return { ...base, updatesError: String(e?.message ?? e) };
    }
    const bySource = new Map(available.map((u) => [`${u.scope}\0${u.source}`, u]));
    return {
      ...base,
      packages: base.packages.map((p) => {
        const u = bySource.get(`${p.scope}\0${p.source}`);
        return u ? { ...p, update: { displayName: u.displayName } } : p;
      }),
    };
  }

  // 长操作公共骨架:互斥(409)→ 备份 settings → 进度逐条推流 → 跑 → 清缓存/通知会话 → 回新列表
  async function runOp(cwd, { source, verb, scope = "user", job }) {
    if (active) return { code: 409, error: `已有${verb}在跑`, active: active.source ?? "all" };
    if (scope === "project") trustProject(cwd, getAgentDir());
    backup(settingsFileFor(cwd, scope));
    active = { source, cwd, started: Date.now() };
    const events = [];
    try {
      const pm = makePm(cwd, { trusted: scope === "project" || undefined });
      pm.setProgressCallback((e) => {
        const ev = { t: "package_progress", cwd, source: e.source, action: e.action, type: e.type, message: e.message ?? "" };
        events.push(ev);
        gSend(ev);
      });
      const extra = (await job(pm)) ?? {};
      cache.clear();
      await onChanged(cwd);
      return { ok: true, events, ...extra, ...(await list(cwd, { force: true })) };
    } catch (e) {
      return { code: 500, error: String(e?.message ?? e), events, ...(cache.has(cwd) ? {} : await list(cwd, { force: true })) };
    } finally {
      active = null;
    }
  }

  const isConfigured = (pm, source, scope) =>
    pm.listConfiguredPackages().some((p) => p.scope === scope && pm.packageSourcesMatch(p.source, source, scope));

  // 更新:source 省略 = 全部可更新的远程包
  async function update(cwd, body) {
    if (isOffline()) return { code: 400, error: "PI_OFFLINE 已设置,离线模式不更新" };
    const source = typeof body?.source === "string" && body.source.trim() ? body.source.trim() : null;
    if (source && !makePm(cwd).listConfiguredPackages().some((p) => p.source === source)) return { code: 404, error: "package not found" };
    return runOp(cwd, { source, verb: "更新", job: (pm) => pm.update(source ?? undefined) });
  }

  // 安装:scope=project 等价 pi install --local(写项目 .pi/settings.json)
  async function install(cwd, body) {
    if (isOffline()) return { code: 400, error: "PI_OFFLINE 已设置,离线模式不安装" };
    const source = typeof body?.source === "string" ? body.source.trim() : "";
    if (!sourceKind(source)) {
      return { code: 400, error: "来源格式不对:要 npm:<包名>[@版本]、git:<仓库地址>[@ref] 或本地目录的绝对路径" };
    }
    const scope = body?.scope === "project" ? "project" : "user";
    const pm = makePm(cwd);
    if (isConfigured(pm, source, scope)) return { code: 409, error: "这个包已经配置过了" };
    return runOp(cwd, {
      source,
      verb: "安装",
      scope,
      job: (x) => x.installAndPersist(source, { local: scope === "project" }),
    });
  }

  // 卸载:npm 走 npm uninstall,git 删缓存目录,本地包只从 settings 摘掉(不动目录)
  async function remove(cwd, source, scope) {
    if (!source) return { code: 400, error: "source required" };
    const sc = scope === "project" ? "project" : "user";
    const pm = makePm(cwd);
    if (!isConfigured(pm, source, sc)) return { code: 404, error: "package not found" };
    return runOp(cwd, {
      source,
      verb: "卸载",
      scope: sc,
      job: async (x) => ({ removed: await x.removeAndPersist(source, { local: sc === "project" }) }),
    });
  }

  return {
    async handle(req, res, url) {
      if (!url.pathname.startsWith("/api/packages")) return false;
      const cwd = url.searchParams.get("cwd") || defaultCwd;
      if (url.pathname === "/api/packages" && req.method === "GET") {
        send(res, 200, await list(cwd, { updates: url.searchParams.get("updates") === "1" }));
        return true;
      }
      if (url.pathname === "/api/packages" && req.method === "DELETE") {
        const r = await remove(cwd, url.searchParams.get("source"), url.searchParams.get("scope"));
        send(res, r.code ?? 200, r);
        return true;
      }
      if (url.pathname === "/api/packages/update" && req.method === "POST") {
        const r = await update(cwd, await readBody(req));
        send(res, r.code ?? 200, r);
        return true;
      }
      if (url.pathname === "/api/packages/install" && req.method === "POST") {
        const r = await install(cwd, await readBody(req));
        send(res, r.code ?? 200, r);
        return true;
      }
      return false;
    },
    // 测试用:当前是否有长操作在跑
    running: () => active,
  };
}
