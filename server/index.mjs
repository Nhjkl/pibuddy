#!/usr/bin/env node
/**
 * PiBuddy server — minimal OhMyBuddy-style backend on the Pi SDK.
 *
 * Env:
 *   PIBUDDY_HOST   listen host   (default 0.0.0.0)
 *   PIBUDDY_PORT   listen port   (default 8788)
 *   PIBUDDY_TOKEN  auth token    (auto-generated + printed if missing)
 *   PIBUDDY_HOME   default workspace cwd for new sessions (default $HOME)
 *
 * API (all /api/* need `Authorization: Bearer <token>`):
 *   GET    /api/health
 *   GET    /api/sessions?cwd=/path            list persisted sessions
 *   POST   /api/sessions {cwd, path?}         create new (or open existing) session
 *   GET    /api/sessions/:id/messages         transcript snapshot
 *   GET    /api/sessions/:id/events           SSE stream
 *   POST   /api/sessions/:id/message {text}   send prompt (async, stream via SSE)
 *   POST   /api/sessions/:id/abort
 *   POST   /api/sessions/:id/rename {name}    rename session (?path= for unloaded files)
 *   DELETE /api/sessions/:id?file=1&cwd=...   unload from memory; file=1 also deletes the .jsonl
 *   POST   /api/upload?name=<文件名>           body = raw bytes (image or any file, ≤15MB) → {path, size, name}
 *   GET    /api/file?path=/abs/path           echo an uploaded file (upload dir only; images inline, others attachment)
 */
import http from "node:http";
import fs from "node:fs";
import path from "node:path";
import { randomBytes } from "node:crypto";
import { SessionManager, ModelRuntime } from "@earendil-works/pi-coding-agent";
import { send, authorized, readBody, openSse } from "./http.mjs";
import { pickToolImage } from "./messages.mjs";
import { handleUploadApi } from "./upload.mjs";
import { handleMiscPublic, handleMiscApi } from "./misc_routes.mjs";
import { handleSkillsApi } from "./skills.mjs";
import { createWorkspaces } from "./workspaces.mjs";
import { createScriptsRoutes } from "./scripts_routes.mjs";
import { createSessionRoutes } from "./session_routes.mjs";
import { createSessionCore } from "./sessions.mjs";
import { loadConfig } from "./config.mjs";

// systemd 环境下 PATH 只有 /usr/bin:/bin,stdio MCP(如 npx 启动的 zai-mcp-server)会 spawn 失败;把 node 自带 bin(npx 同目录)补进去
process.env.PATH = path.dirname(process.execPath) + ":" + (process.env.PATH || "");

// ---------- 组装根:配置 → 会话核心 → 各域路由 ----------
const config = loadConfig();
const TOKEN = config.token || randomBytes(16).toString("hex");
let modelRuntime = null; // loaded at listen() below
const hooks = {}; // 跨域回调,各模块建好后回填(避免构造顺序依赖)
const core = createSessionCore({ config, getModelRuntime: () => modelRuntime, hooks });
const { unloadEntry } = core; // clear-sessions 批量逐出用(统一卸载:解决卡→断流→dispose→摘表)
const wsStore = createWorkspaces({ live: core.live, tempCwd: config.tempCwd });
hooks.onSessionCreated = () => wsStore.invalidate();
// 项目脚本(.agents/scripts 规范):运行器+目录监听收进 scripts_routes.mjs;变了走全局通道 scripts_changed
const scriptRoutes = createScriptsRoutes({ gSend: core.gSend, defaultCwd: config.defaultCwd });
hooks.onSettled = (entry) => scriptRoutes.settled(entry.cwd);
// /api/sessions 域路由:基础设施(live 表/命令锁/openSession/runPrompt/broadcast)注入,路由层纯委托
const sessionRoutes = createSessionRoutes({
  live: core.live, cmdLock: core.cmdLock, openSession: core.open, runPrompt: core.runPrompt,
  chatModels: core.chatModels, getModelRuntime: () => modelRuntime,
  broadcast: core.broadcast, gSend: core.gSend, touch: core.touch,
  defaultCwd: config.defaultCwd,
  sessionList: (cwd) => SessionManager.list(cwd),
  simplifiedMessages: core.simplifiedMessages,
  unloadEntry: core.unloadEntry,
  invalidateWorkspaces: () => wsStore.invalidate(),
});

const server = http.createServer((req, res) => {
  // 兜底:任何路由抛错(含原 try 块之前的转发段)都必须回包,不能挂着请求让客户端干等超时
  route(req, res).catch((err) => {
    try {
      if (err?.code === "EBADJSON") return send(res, 400, { error: "invalid json" }); // readBody 坏 JSON:客户端请求体问题,不是服务端 500
      send(res, 500, { error: String(err?.message || err) });
    } catch {}
  });
});

async function route(req, res) {
  const url = new URL(req.url, `http://${req.headers.host}`);
  const parts = url.pathname.split("/").filter(Boolean); // ["api","sessions",id,...]

  // CORS preflight
  if (req.method === "OPTIONS") {
    res.writeHead(204, {
      "access-control-allow-origin": "*",
      "access-control-allow-methods": "GET,POST,DELETE,OPTIONS",
      "access-control-allow-headers": "authorization,content-type",
    });
    return res.end();
  }

  if (handleMiscPublic(req, res, url)) return;

  if (!authorized(req, url, TOKEN)) return send(res, 401, { error: "unauthorized" });

  // 全局事件流(需 ?token= 或 header,与其它 /api 一致)
  if (url.pathname === "/api/events" && req.method === "GET") {
    // 重连对齐快照:各会话仍待答的决策卡。全局流没有 seq/回放,断线期间错过的
    // ui_request/ui_resolve 靠这份快照在客户端 reconcile(徽标不丢不多);不带 asks 的旧客户端照旧忽略
    const asks = [];
    for (const [id, e] of core.live) {
      for (const [, h] of e.askBridge?.pending ?? []) {
        asks.push({ id, reqId: h.req.id, title: h.req.title, cwd: e.cwd, path: e.s.sessionFile });
      }
    }
    openSse(req, res, {
      hello: { t: "hello", asks },
      onAttach: () => core.gClients.add(res),
      onDetach: () => core.gClients.delete(res),
    });
    return;
  }

  if (url.pathname === "/api/models" && req.method === "GET") {
    return send(res, 200, { models: await core.chatModels() });
  }

  // skill 列表(输入框 / 联想用):实现收进 skills.mjs(DefaultResourceLoader 同源 + TTL 缓存,失败退回两目录扫描)
  if (await handleSkillsApi(req, res, url, config.defaultCwd)) return;

  if (await handleMiscApi(req, res, url)) return;

  if (await handleUploadApi(req, res, url)) return;

  // 工具结果图片:按 toolCallId 从内存消息现抽(GET messages 只带 imgs 数量不带字节,防响应撑大)
  if (url.pathname.startsWith("/api/toolimg/") && req.method === "GET") {
    const [, , , sessionId, callId, idxStr] = url.pathname.split("/");
    const entry = sessionId ? core.live.get(sessionId) : null;
    if (!entry) return send(res, 404, { error: "session not loaded" });
    const idx = Number.parseInt(idxStr || "0", 10) || 0;
    const hit = pickToolImage(entry.s.messages, callId, idx);
    if (!hit) return send(res, 404, { error: "image not found" });
    res.writeHead(200, {
      "content-type": hit.mime,
      "content-length": hit.buffer.length,
      "cache-control": "private, max-age=86400", // jsonl 里的图不可变,客户端可缓存
    });
    return void res.end(hit.buffer);
  }

  // 工作区列表/置顶/隐藏:实现收进 workspaces.mjs(clear-sessions 留下:要逐出 core.live 会话)
  if (await wsStore.handle(req, res, url)) return;

  // 删除工作区(可批量)的全部本地会话文件;正在运行任务的会话跳过保留,
  // 其余在内存中打开的空闲会话先逐出再删——不逐出会被 liveFiles 挡住删不掉,
  // 目录会带着残余会话在派生列表里复活
  if (url.pathname === "/api/workspaces/clear-sessions" && req.method === "POST") {
    const body = await readBody(req);
    const list = (Array.isArray(body.cwds) ? body.cwds : [body.cwd]).filter(
      (p) => typeof p === "string" && path.isAbsolute(p),
    );
    if (!list.length) return send(res, 400, { error: "cwd/cwds required" });
    const want = new Set();
    for (const c of list) {
      try {
        want.add(await fs.promises.realpath(c));
      } catch {
        want.add(path.resolve(c));
      }
    }
    for (const [id, e] of [...core.live]) {
      if (!e.s?.sessionFile || e.s.isStreaming || !e.cwd) continue;
      let real = null;
      try {
        real = await fs.promises.realpath(e.cwd);
      } catch {}
      if (!real || !want.has(real)) continue;
      // 工作区清理顺带卸载会话:解决卡→断流→dispose→摘表;单个坏会话不阻断批量(swallowDispose 默认 true)
      await unloadEntry(id, e);
    }
    const liveFiles = new Set(
      [...core.live.values()].map((e) => e.s?.sessionFile).filter(Boolean),
    );
    let deleted = 0;
    let skipped = 0;
    for (const c of list) {
      let real = null;
      try {
        real = await fs.promises.realpath(c);
      } catch {
        real = path.resolve(c); // 目录已删:退回字面路径,仍试一次按 slug 找
      }
      let sessions = [];
      try {
        sessions = await SessionManager.list(real);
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
    wsStore.invalidate(); // 会话数变了,派生缓存失效
    return send(res, 200, { ok: true, deleted, skipped });
  }

  // /api/scripts:项目快捷按钮;实现收进 scripts_routes.mjs(运行器+目录监听在那边持有)
  if (await scriptRoutes.handle(req, res, url, parts)) return;

  try {
    // /api/sessions 域全部路由:实现在 session_routes.mjs(core.live 表/锁/broadcast 经 deps 注入;旧别名 /sessions/* 保留)
    if (await sessionRoutes.handle(req, res, url, parts)) return;

    send(res, 404, { error: "not found" });
  } catch (err) {
    // EBADJSON 优先于笼统 500:客户端请求体坏 JSON 是 4xx 语义(外层 catch 同样处理,这里先到)
    if (err?.code === "EBADJSON") return send(res, 400, { error: "invalid json" });
    send(res, 500, { error: String(err?.message || err) });
  }
}

modelRuntime = await ModelRuntime.create().catch((e) => {
  console.error("model runtime failed:", e?.message);
  return null;
});
core.startSweeper(); // live 会话 TTL 回收:30 分钟未用且不在跑、无待答决策 → dispose 断流(客户端断流后按路径自愈重开)
server.listen(config.port, config.host, () => {
  console.log(`PiBuddy server listening on http://${config.host}:${config.port}`);
  console.log(`Token: ${TOKEN}`);
  if (!config.token) {
    console.log("(auto-generated; set PIBUDDY_TOKEN env to fix it across restarts)");
  }
});

for (const sig of ["SIGINT", "SIGTERM"]) {
  process.on(sig, async () => {
    core.settleAndDisposeAll(); // 退出前解决未决决策卡+dispose,工具 Promise 不悬挂到进程死
    // res.write 异步落盘,立即 exit 会把缓冲里的 ui_resolve 截断(手机端收不到摘卡广播);
    // 给 libuv 一轮 flush 时间再退
    setTimeout(() => process.exit(0), 200);
  });
}
