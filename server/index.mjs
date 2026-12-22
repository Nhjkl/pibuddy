#!/usr/bin/env node
/**
 * PiBuddy server — Pi SDK 之上的最小后端。
 * 本文件只是组装根:读配置 → 建 core → 逐域挂路由 → listen。各域一个 *.mjs,自带头注释;
 * API 表在 README.md,机制在 PROJECT_MEMORY.md。所有 /api/* 要 `Authorization: Bearer <token>`。
 */
import http from "node:http";
import fs from "node:fs";
import path from "node:path";
import { randomBytes } from "node:crypto";
import { SessionManager, ModelRuntime } from "@earendil-works/pi-coding-agent";
import { send, authorized, openSse } from "./http.mjs";
import { handleUploadApi } from "./upload.mjs";
import { handleMiscPublic, handleMiscApi } from "./misc_routes.mjs";
import { createStatusApi } from "./status.mjs";
import { createSkills, syncSkillsToSessions, flushDirtySkills } from "./skills.mjs";
import { createAgentDefs } from "./agent_defs.mjs";
import { createExtensions } from "./extensions.mjs";
import { createWorkspaces } from "./workspaces.mjs";
import { createWorktrees } from "./worktrees.mjs";
import { createSessionRoutes } from "./session_routes.mjs";
import { createSessionCore } from "./sessions.mjs";
import { createSubagentRuntime } from "./subagents.mjs";
import { loadConfig } from "./config.mjs";

// systemd 环境下 PATH 只有 /usr/bin:/bin,stdio MCP(如 npx 启动的 zai-mcp-server)会 spawn 失败;把 node 自带 bin(npx 同目录)补进去
process.env.PATH = path.dirname(process.execPath) + ":" + (process.env.PATH || "");

// ---------- 组装根:配置 → 会话核心 → 各域路由 ----------
const config = loadConfig();
const TOKEN = config.token || randomBytes(16).toString("hex");
let modelRuntime = null; // loaded at listen() below
// 跨域回调要用的 live/gSend 由 core 创建,故 wsStore 声明在前、赋值在 core 之后(回调只在事件时才触发)
let wsStore;
const hooks = {
  onSessionCreated: () => wsStore.invalidate(),
  onSettled: (entry, id) => {
    if (entry.skillsDirty) {
      // 进会话 cmdLock 补刷,避免与紧接着到达的 prompt 并发 reload 撞车
      core.cmdLock.run(id, () => (core.live.get(id) === entry ? flushDirtySkills(entry) : false)).catch(() => {});
    }
  },
};
// git worktree 工作区(建/列/删/合):闭包晚绑定,core 声明在后、请求期才求值;
// occupiedSession 与 workspaces 派生 running 同口径(在跑 prompt 的活会话),realpath 归一后判 cwd 包含;
// sessionStats/invalidateWs 同样晚绑定(wsStore 在下方才赋值):前者取工作区派生的会话计数供
// list 折叠组显示,后者在 remove/rename 落盘后作废工作区派生缓存
const worktrees = createWorktrees({
  getLive: () => core.live,
  sessionStats: () => wsStore.stats(),
  invalidateWs: () => wsStore.invalidate(),
  occupied: (p) => core.subagents.isPathBusy(p),
  occupiedSession: async (cwd) => {
    let base;
    try {
      base = await fs.promises.realpath(cwd);
    } catch {
      return false;
    }
    for (const e of core.live.values()) {
      if (!e?.s?.isStreaming || typeof e?.cwd !== "string" || !e.cwd) continue;
      const real = await fs.promises.realpath(e.cwd).catch(() => null);
      if (real && (real === base || real.startsWith(base + path.sep))) return true;
    }
    return false;
  },
});
const core = createSessionCore({ config, getModelRuntime: () => modelRuntime, hooks, subagents: createSubagentRuntime({ getModelRuntime: () => modelRuntime, worktrees }) });
// /api/status 运行态快照(小组件轮询)与 /api/toolimg 工具图片:实现在 status.mjs
const statusApi = createStatusApi({ live: core.live });
wsStore = createWorkspaces({ live: core.live, tempCwd: config.tempCwd });
const handleSkillsApi = createSkills({
  defaultCwd: config.defaultCwd,
  gSend: core.gSend, // 启停后走全局通道 skills_changed,客户端联想列表自动重拉
  // 空闲活会话立即 reload;正在跑/压缩的记 skillsDirty,等 agent_settled 后在 onSettled 里补刷
  onSkillsChanged: (cwd, { global } = {}) => syncSkillsToSessions(core.live, cwd, { global, cmdLock: core.cmdLock }),
});
const handleExtensionsApi = createExtensions({ defaultCwd: config.defaultCwd });
// 子代理定义管理:写 agents/*.md 纯文件,写后 resetAgentCache 即生效(运行时名册每次现查,活会话无需 reload)
const handleAgentsApi = createAgentDefs({ defaultCwd: config.defaultCwd, gSend: core.gSend });
// /api/sessions 域路由:基础设施(live 表/命令锁/openSession/runPrompt/broadcast)注入,路由层纯委托
const sessionRoutes = createSessionRoutes({
  live: core.live, cmdLock: core.cmdLock, openSession: core.open, runPrompt: core.runPrompt,
  chatModels: core.chatModels, getModelRuntime: () => modelRuntime,
  broadcast: core.broadcast, gSend: core.gSend, touch: core.touch,
  defaultCwd: config.defaultCwd,
  sessionList: (cwd) => SessionManager.list(cwd),
  simplifiedMessages: core.simplifiedMessages,
  unloadEntry: core.unloadEntry,
  subagents: core.subagents,
  invalidateWorkspaces: () => wsStore.invalidate(),
});
const server = http.createServer((req, res) => {
  // 兜底:任何路由抛错(含原 try 块之前的转发段)都必须回包,不能挂着请求让客户端干等超时
  route(req, res).catch((err) => {
    try {
      if (err?.code === "EBADJSON") return send(res, 400, { error: "invalid json" }); // readBody 坏 JSON:客户端请求体问题,不是服务端 500
      send(res, 500, { error: String(err?.message || err) });
    } catch {
      // 连接已断,兜底回包也写不进去:无从补救
    }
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
        // 与 /api/status 同形:带整个 req 对象,客户端只解析一种形状
        asks.push({ id, reqId: h.req.id, req: h.req, cwd: e.cwd, path: e.s.sessionFile });
      }
    }
    openSse(req, res, {
      hello: { t: "hello", asks },
      onAttach: () => core.gClients.add(res),
      onDetach: () => core.gClients.delete(res),
    });
    return;
  }

  // 轻量运行态快照(小组件轮询)与工具结果图片:实现在 status.mjs
  if (statusApi(req, res, url)) return;

  if (url.pathname === "/api/models" && req.method === "GET") {
    return send(res, 200, { models: await core.chatModels() });
  }

  // skill 列表(输入框 / 联想用):实现在 skills.mjs
  if (await handleSkillsApi(req, res, url)) return;

  // 子代理定义管理(设置页):实现在 agent_defs.mjs
  if (await handleAgentsApi(req, res, url)) return;

  // 插件(扩展)列表(设置页):实现在 extensions.mjs
  if (await handleExtensionsApi(req, res, url)) return;

  if (await handleMiscApi(req, res, url, { skills: handleSkillsApi.overview, extensions: handleExtensionsApi.overview, agents: handleAgentsApi.overview })) return;

  if (await handleUploadApi(req, res, url)) return;

  // 工作区列表/置顶/隐藏/清空会话:实现在 workspaces.mjs
  if (await wsStore.handle(req, res, url)) return;

  // git worktree 工作区(建/列/删):实现在 worktrees.mjs
  if (await worktrees.handle(req, res, url)) return;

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
