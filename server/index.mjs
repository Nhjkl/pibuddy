#!/usr/bin/env node
/**
 * PiBuddy server — Pi SDK 之上的最小后端。
 * 本文件只是组装根:读配置 → 建 core → 逐域挂路由 → listen。各域一个 *.mjs,自带头注释;
 * API 表在 README.md,机制在 PROJECT_MEMORY.md。所有 /api/* 要 `Authorization: Bearer <token>`。
 */
import http from "node:http";
import path from "node:path";
import { randomBytes } from "node:crypto";
import { SessionManager, ModelRuntime } from "@earendil-works/pi-coding-agent";
import { send, authorized, openSse } from "./http.mjs";
import { pickToolImage, tailSnippet } from "./messages.mjs";
import { sanitizeTitle, lastUserPrompt } from "./naming.mjs";
import { handleUploadApi } from "./upload.mjs";
import { handleMiscPublic, handleMiscApi } from "./misc_routes.mjs";
import { createSkills, syncSkillsToSessions, flushDirtySkills } from "./skills.mjs";
import { createExtensions } from "./extensions.mjs";
import { createPackages } from "./packages.mjs";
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
// 跨域回调要用的 live/gSend 由 core 创建,故 wsStore/scriptRoutes 声明在前、赋值在 core 之后(回调只在事件时才触发)
let wsStore;
let scriptRoutes;
const hooks = {
  onSessionCreated: () => wsStore.invalidate(),
  onSettled: (entry, id) => {
    scriptRoutes.settled(entry.cwd);
    if (entry.skillsDirty) {
      // 进会话 cmdLock 补刷,避免与紧接着到达的 prompt 并发 reload 撞车
      core.cmdLock.run(id, () => (core.live.get(id) === entry ? flushDirtySkills(entry) : false)).catch(() => {});
    }
  },
};
const core = createSessionCore({ config, getModelRuntime: () => modelRuntime, hooks });
wsStore = createWorkspaces({ live: core.live, tempCwd: config.tempCwd, unloadEntry: core.unloadEntry });
// 项目脚本(.agents/scripts 规范):运行器+目录监听收进 scripts_routes.mjs;变了走全局通道 scripts_changed
scriptRoutes = createScriptsRoutes({ gSend: core.gSend, defaultCwd: config.defaultCwd, disableScripts: config.disableScripts });
const handleSkillsApi = createSkills({
  defaultCwd: config.defaultCwd,
  gSend: core.gSend, // 启停后走全局通道 skills_changed,客户端联想列表自动重拉
  // 空闲活会话立即 reload;正在跑/压缩的记 skillsDirty,等 agent_settled 后在 onSettled 里补刷
  onSkillsChanged: (cwd, { global } = {}) => syncSkillsToSessions(core.live, cwd, { global, cmdLock: core.cmdLock }),
});
const handleExtensionsApi = createExtensions({ defaultCwd: config.defaultCwd });
// Pi 包列表 / 更新(P2a):更新会换掉包内 skill 与扩展,结束后与启停同一条路——活会话 reload + skills_changed
const packages = createPackages({
  defaultCwd: config.defaultCwd,
  gSend: core.gSend, // 进度事件走全局通道 package_progress
  onChanged: async (cwd) => {
    handleSkillsApi.clearCache();
    handleExtensionsApi.clearCache();
    await syncSkillsToSessions(core.live, cwd, { global: true, cmdLock: core.cmdLock });
    core.gSend({ t: "skills_changed", cwd });
  },
});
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
        asks.push({
          id,
          reqId: h.req.id,
          title: h.req.title,
          options: h.req.options,
          recommended: h.req.recommended,
          ...(h.req.message ? { message: h.req.message } : {}),
          ...(h.req.deadline != null ? { deadline: h.req.deadline } : {}),
          cwd: e.cwd,
          path: e.s.sessionFile,
        });
      }
    }
    openSse(req, res, {
      hello: { t: "hello", asks },
      onAttach: () => core.gClients.add(res),
      onDetach: () => core.gClients.delete(res),
    });
    return;
  }

  // 轻量运行态快照(供手机桌面小组件独立刷新):零磁盘 IO,只读内存 live 表与未决决策卡完整选项
  if (url.pathname === "/api/status" && req.method === "GET") {
    const pickName = (e) => {
      const explicit = sanitizeTitle(e.sm?.getSessionName?.() || "");
      if (explicit) return explicit;
      const entries = e.sm?.getEntries?.() || [];
      for (let i = entries.length - 1; i >= 0; i--) {
        const m = entries[i]?.type === "message" ? entries[i].message : null;
        if (!m || m.role !== "user") continue;
        const raw = typeof m.content === "string"
          ? m.content
          : Array.isArray(m.content)
            ? m.content.filter((c) => c?.type === "text").map((c) => c.text || "").join(" ")
            : "";
        const cleaned = sanitizeTitle(raw.replace(/\[附件\]\s+\/\S+/g, "").trim());
        if (cleaned) return cleaned.length > 36 ? `${cleaned.slice(0, 36)}…` : cleaned;
      }
      return "";
    };
    const running = [];
    const asks = [];
    const recent = [];
    for (const [id, e] of core.live) {
      const name = pickName(e);
      const lastUser = lastUserPrompt(e.s.messages);
      const isRun = Boolean(e.s.isStreaming || e.prompting);
      const hasAsk = (e.askBridge?.pending?.size ?? 0) > 0;
      if (isRun) {
        // lastUser:用户最后一条指令(小组件列表行按它显示);name 是会话标题,仅作兜底
        // startedAt = 本轮起点(ms,0 = 未知);tool = 正在执行的工具标题(空 = 模型思考中),toolAt = 该工具开始时刻
        // snippet = 本轮 AI 最新文本片段(无工具时卡片直接显示在写什么);queued = 排队中的后续指令条数
        running.push({
          id, name, lastUser, cwd: e.cwd, path: e.s.sessionFile,
          startedAt: e.runStartedAt || 0,
          tool: e.toolActive > 0 && e.tool ? e.tool.title : "",
          toolAt: e.tool?.at || 0,
          snippet: tailSnippet(e.curText) || e.lastAnswer || "",
          queued: e.s.pendingMessageCount || 0,
        });
      } else if (!hasAsk && (name || lastUser)) {
        recent.push({
          id,
          name,
          lastUser,
          cwd: e.cwd,
          path: e.s.sessionFile,
          updatedAt: e.settledAt || e.used || 0,
          settledAt: e.settledAt || 0,
          aborted: Boolean(e.lastAborted),
          answer: e.lastAnswer || "",
        });
      }
      for (const [, h] of e.askBridge?.pending ?? []) {
        asks.push({ id, name, cwd: e.cwd, path: e.s.sessionFile, req: h.req });
      }
    }
    recent.sort((a, b) => (b.updatedAt || 0) - (a.updatedAt || 0));
    return send(res, 200, { running: running.length, sessions: running, asks, recent: recent.slice(0, 6), ts: Date.now() });
  }

  if (url.pathname === "/api/models" && req.method === "GET") {
    return send(res, 200, { models: await core.chatModels() });
  }

  // skill 列表(输入框 / 联想用):实现在 skills.mjs
  if (await handleSkillsApi(req, res, url)) return;

  // 插件(扩展)列表(设置页):实现在 extensions.mjs
  if (await handleExtensionsApi(req, res, url)) return;

  // Pi 包列表 / 更新(P2a):实现在 packages.mjs
  if (await packages.handle(req, res, url)) return;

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

  // 工作区列表/置顶/隐藏/清空会话:实现在 workspaces.mjs
  if (await wsStore.handle(req, res, url)) return;

  // /api/scripts:项目快捷按钮;实现在 scripts_routes.mjs(运行器+目录监听在那边持有)
  if (await scriptRoutes.handle(req, res, url, parts)) return;

  // /api/sessions 域全部路由:实现在 session_routes.mjs(core.live 表/锁/broadcast 经 deps 注入);
  // 抛错统一交给 createServer 的外层 catch(EBADJSON → 400,其余 500)
  if (await sessionRoutes.handle(req, res, url, parts)) return;

  send(res, 404, { error: "not found" });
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
