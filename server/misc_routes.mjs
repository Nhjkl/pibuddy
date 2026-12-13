// misc_routes.mjs — 杂项接口:health / APK 下载(免鉴权)+ version / mcp / fs(鉴权后)
// handleMiscPublic 在鉴权前调用(health、/dl/*);handleMiscApi 在鉴权后调用(version、mcp、fs、overview)。
// 返回 true = 已处理。overview 由 index.mjs 传入各域路由的 overview(cwd) 取数器,
// 让设置页摘要一次拿全,替代客户端 4 路并行 GET + 各自 TTL。

import fs from "node:fs";
import path from "node:path";
import { getAgentDir } from "@earendil-works/pi-coding-agent";
import { send } from "./http.mjs";

const DL_DIR = path.join(import.meta.dirname, "dl");
const APK_RE = /^PiBuddy-v(\d+\.\d+\.\d+)\.apk$/;

export function handleMiscPublic(req, res, url) {
  if (url.pathname === "/api/health") return send(res, 200, { ok: true });

  // APK 下载:免 token(手机浏览器直接下),目录白名单防路径穿越
  if (url.pathname.startsWith("/dl/")) {
    const name = url.pathname.slice(4);
    const file = path.join(DL_DIR, path.basename(name));
    if (!/^[-.A-Za-z0-9]+$/.test(name) || !fs.existsSync(file)) return send(res, 404, { error: "not found" });
    res.writeHead(200, { "content-type": name.endsWith(".apk") ? "application/vnd.android.package-archive" : "application/octet-stream", "content-length": fs.statSync(file).size });
    fs.createReadStream(file).pipe(res);
    return true;
  }
  return false;
}

export async function handleMiscApi(req, res, url, overviews = null) {
  // 最新版本:扫 dl 目录文件名取最大 semver,发新版只需 cp 新 APK 进来
  if (url.pathname === "/api/version" && req.method === "GET") {
    try {
      const fsMod = fs.promises;
      const files = (await fsMod.readdir(DL_DIR)).filter((f) => APK_RE.test(f));
      let best = null;
      for (const f of files) {
        const v = f.match(APK_RE)[1].split(".").map(Number);
        if (!best || v[0] * 1e6 + v[1] * 1e3 + v[2] > best.k) best = { v, k: v[0] * 1e6 + v[1] * 1e3 + v[2], f };
      }
      if (!best) return send(res, 200, { latest: null });
      const size = (await fsMod.stat(path.join(DL_DIR, best.f))).size;
      return send(res, 200, { latest: best.v.join("."), apk: best.f, size });
    } catch {
      return send(res, 200, { latest: null });
    }
  }

  // MCP 服务器列表(设置页展示):直接读 ~/.pi/agent/mcp.json;overview 复用同一份
  async function readMcpServers() {
    const list = [];
    try {
      const raw = JSON.parse(await fs.promises.readFile(path.join(getAgentDir(), "mcp.json"), "utf8"));
      for (const [name, cfg] of Object.entries(raw.mcpServers ?? {})) {
        list.push({
          name,
          type: cfg.type ?? (cfg.url ? "http" : "stdio"),
          detail: cfg.url ?? [cfg.command, ...(cfg.args ?? [])].filter(Boolean).join(" "),
        });
      }
    } catch {}
    return list;
  }

  if (url.pathname === "/api/mcp" && req.method === "GET") {
    send(res, 200, { servers: await readMcpServers() }); return true;
  }

  // 设置页摘要:四域计数一次拿全;单项失败为 null,客户端按 null 隐藏对应卡片
  if (url.pathname === "/api/overview" && req.method === "GET") {
    const cwd = url.searchParams.get("cwd") || undefined;
    const [skills, packages, extensions] = overviews
      ? await Promise.all([overviews.skills?.(cwd), overviews.packages?.(cwd), overviews.extensions?.(cwd)])
      : [null, null, null];
    let mcp = null;
    try { mcp = { count: (await readMcpServers()).length }; } catch {}
    return send(res, 200, { skills, packages, mcp, extensions });
  }

  // 目录浏览(设置页选 cwd 用):只返回子目录列表
  if (url.pathname === "/api/fs" && req.method === "GET") {
    const root = path.resolve(url.searchParams.get("path") || "/");
    const out = { path: root, parent: path.dirname(root) !== root ? path.dirname(root) : null, dirs: [], error: null };
    try {
      const names = await fs.promises.readdir(root, { withFileTypes: true });
      out.dirs = names.filter((n) => n.isDirectory()).map((n) => n.name).sort((a, b) => a.localeCompare(b));
    } catch (e) {
      out.error = String(e.code || e.message); // ENOENT / EACCES / ENOTDIR
    }
    return send(res, 200, out);
  }
  return false;
}
