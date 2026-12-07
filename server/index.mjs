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
import os from "node:os";
import path from "node:path";
import { randomBytes, randomUUID } from "node:crypto";
import { createAgentSession, SessionManager, ModelRuntime, DefaultResourceLoader, getAgentDir, createCodemodeExtension, createToolSearchExtension, createMcpExtension } from "@earendil-works/pi-coding-agent";
import { createCmdLock, createInflight } from "./concurrency.mjs";
import { simplifyMessage, extractText, toolPreview, toolTitle, pickToolImage, createSimplifyCache } from "./messages.mjs";
import { makeUiContext, settleAllPendingUi, makeAskUserExtension } from "./ask_user.mjs";
import { send, authorized, readBody, readRaw, closeClients } from "./http.mjs";
import { handleUploadApi } from "./upload.mjs";
import { handleMiscPublic, handleMiscApi } from "./misc_routes.mjs";
import { makeAutoName, sanitizeTitle, lastMessagePreview } from "./naming.mjs";
import { handleSkillsApi } from "./skills.mjs";
import { createWorkspaces } from "./workspaces.mjs";
import { createScriptsRoutes } from "./scripts_routes.mjs";
const HOST = process.env.PIBUDDY_HOST || "0.0.0.0";
// systemd 环境下 PATH 只有 /usr/bin:/bin,stdio MCP(如 npx 启动的 zai-mcp-server)会 spawn 失败;把 node 自带 bin(npx 同目录)补进去
process.env.PATH = path.dirname(process.execPath) + ":" + (process.env.PATH || "");

const PORT = Number(process.env.PIBUDDY_PORT || 8788);
const TOKEN = process.env.PIBUDDY_TOKEN || randomBytes(16).toString("hex");
const DEFAULT_CWD = process.env.PIBUDDY_HOME || process.env.HOME;
// 临时会话工作目录(与客户端 ChatController.tempCwd 同值):/tmp 下独占一层,不和系统临时目录里的杂项混在一起
const TEMP_CWD = path.join(os.tmpdir(), "pibuddy-scratch");

// id -> { s: AgentSession, clients: Set<ServerResponse>, cwd, naming, seq, used, askBridge }
const live = new Map();
const cmdLock = createCmdLock(); // 会话级命令串行:发送/中止/撤回排队按到达顺序互斥执行,防交错
const openInflight = createInflight(); // 同一文件的 openSession 在途去重:并发重连/懒创建只建一次
// 项目脚本(.agents/scripts 规范):运行器+目录监听收进 scripts_routes.mjs;变了走全局通道 scripts_changed,客户端自动刷新按钮菜单
const scriptRoutes = createScriptsRoutes({ gSend, defaultCwd: DEFAULT_CWD });
// 工作区派生+置顶/隐藏偏好收进 workspaces.mjs;live 只读注入(统计运行中会话)
const wsStore = createWorkspaces({ live, tempCwd: TEMP_CWD });
// live 会话 TTL 回收:30 分钟未用且不在跑、无待答决策 → dispose 并断开 SSE(客户端感知断流后 _tryRevive 按路径自愈重开)
const IDLE_TTL = 30 * 60_000;
const sessionSweeper = setInterval(() => {
  const now = Date.now();
  for (const [id, e] of live) {
    // 有待答决策卡的会话不回收:用户可能挂着问题离开半天,卡没了 AI 就永远等不到答案
    if (e.s.isStreaming || e.askBridge?.pending.size || now - (e.used || 0) < IDLE_TTL) continue;
    live.delete(id);
    closeClients(e);
    e.s.dispose()?.catch(() => {}); // SDK dispose() 返回 undefined(非 promise),?. 防炸——此前曾把进程崩死
  }
}, 5 * 60_000);
sessionSweeper.unref?.();
// 全局事件流客户端(后台会话完成通知等,与具体会话无关)
const gClients = new Set();

function gSend(obj) {
  const line = `data: ${JSON.stringify(obj)}\n\n`;
  for (const res of gClients) res.write(line);
}

let modelRuntime = null; // loaded at listen() below

// ---------- helpers ----------

// 增量 simplify 缓存:稳定消息(除流式尾条)按源对象同一性复用上次的输出,算法见 messages.createSimplifyCache
function simplifiedMessages(entry) {
  entry._simplify ||= createSimplifyCache();
  return entry._simplify(entry.s.messages);
}

function sseSend(entry, obj) {
  obj.seq = ++entry.seq; // 会话级事件序号:客户端以 lastSeq 为门,快照已含的旧事件直接丢弃,重连重放免疫
  const line = `data: ${JSON.stringify(obj)}\n\n`;
  for (const res of entry.clients) res.write(line);
}

let modelList = null; // memoized authed chat models [{id,name,provider,cw}] (cw=contextWindow)

async function chatModels() {
  if (!modelRuntime) return [];
  if (!modelList) {
    const avail = await modelRuntime.getAvailableOfType("chat").catch(() => []);
    modelList = avail.map((m) => ({
      id: (typeof m.provider === "string" ? m.provider : m.provider?.id ?? "") + "/" + m.id,
      name: m.name,
      provider: typeof m.provider === "string" ? m.provider : m.provider?.id ?? "",
      cw: m.contextWindow,
    }));
  }
  return modelList;
}

function broadcast(id, obj) {
  const entry = live.get(id);
  if (entry) sseSend(entry, obj);
}

function touch(entry) {
  entry.used = Date.now(); // TTL 回收计时点:读写会话都续命
}

// ---------- 会话自动命名 ----------
// 实现收进 naming.mjs;此处建同名注入实例(modelRuntime 惰性取,broadcast/gSend 引用本文件的)
const autoName = makeAutoName({ getModelRuntime: () => modelRuntime, broadcast, gSend });

// ---------- session lifecycle ----------
async function openSessionUncached({ cwd, path }) {
  // 同一文件已在内存(重连/复活场景)→ 复用原会话,避免双开会话导致 abort 失效、流断供
  if (path) {
    for (const [id, e] of live) {
      if (e.s.sessionFile === path) {
        touch(e);
        return { id, cwd: e.cwd, sessionFile: path, running: e.s.isStreaming };
      }
    }
  }
  const workdir = cwd || DEFAULT_CWD;
  // /tmp 重启即清空:临时工作目录按需重建(只建这一处,不为客户端传入的任意 cwd 建目录)
  if (workdir === TEMP_CWD) await fs.promises.mkdir(workdir, { recursive: true });
  const opts = { cwd: workdir, modelRuntime: modelRuntime || undefined };
  const sm = path ? SessionManager.open(path) : SessionManager.create(workdir);
  opts.sessionManager = sm;
  // MCP:SDK 默认不带 MCP/codemode/tool_search 扩展,这里装配后读 ~/.pi/agent/mcp.json。
  // 每会话独立 loader+实例:MCP 扩展内部状态是会话级的,共享实例会互踩;代价是每个在内存会话各持一套连接
  opts.resourceLoader = new DefaultResourceLoader({
    cwd: workdir,
    agentDir: getAgentDir(),
    extensionFactories: [makeAskUserExtension(), createCodemodeExtension({ mode: "on" }), createToolSearchExtension(), createMcpExtension()],
  });
  await opts.resourceLoader.reload();

  const { session } = await createAgentSession(opts);
  const id = session.sessionId;
  const entry = { s: session, sm, clients: new Set(), cwd: workdir, naming: false, seq: 0, used: Date.now() };
  // mode:"rpc" 必须显式声明,否则 hasUI=false,ask_user 会被静默吞掉(默认 print 模式的坑);
  // uiContext 把工具里的 ctx.ui.select 接到 SSE 决策卡,空 {} 则 MCP 的 select 也会无声消失
  await session.bindExtensions({ uiContext: makeUiContext(entry, id, { broadcast, gSend }), mode: "rpc" }); // 触发 session_start,后台连接 MCP 服务器(首个 prompt 最多等 10s 直连工具)
  live.set(id, entry);
  wsStore.invalidate(); // 新会话文件落盘:工作区派生缓存失效

  session.subscribe((event) => {
    if (event.type === "message_update") {
      const e = event.assistantMessageEvent;
      if (e?.type === "text_delta") broadcast(id, { t: "delta", text: e.delta });
      else if (e?.type === "thinking_delta" && e.delta) broadcast(id, { t: "thinking", text: e.delta });
      else if (e?.type === "toolcall_end") {
        const tc = e.toolCall || {};
        broadcast(id, { t: "tool_begin", id: tc.id, name: tc.name || "", title: toolTitle(tc), preview: toolPreview(tc) });
      }
    } else if (event.type === "message_end") {
      const m = event.message ? simplifyMessage(event.message) : null;
      if (m?.role === "assistant")
        broadcast(id, {
          t: "assistant",
          message: m,
          usage: m.usage ? { input: m.usage.input, cacheRead: m.usage.cacheRead, cacheWrite: m.usage.cacheWrite, output: m.usage.output } : undefined,
        });
      else if (m?.role === "toolResult") broadcast(id, { t: "toolResult", message: m });
      else if (m?.role === "user")
        // 用户消息回显:SDK 落盘的最终文本(/skill: 已展开成 <skill> 块),客户端据此把
        // 发出时落的原文气泡对齐成与重载后一致(发出即见 skill 折叠)
        broadcast(id, { t: "user", message: m });
    } else if (event.type === "thinking_level_changed") {
      broadcast(id, { t: "thinking", level: event.level, levels: session.getAvailableThinkingLevels() });
    } else if (event.type === "queue_update") {
      // 排队变化:followUp 里每弹一条,客户端就把最早"排队中"的气泡转为运行
      broadcast(id, { t: "queue", n: event.followUp?.length ?? 0 });
    } else if (event.type === "agent_settled") {
      broadcast(id, { t: "done" });
      // 全局通道:让不在看这个会话的客户端也知道;带 cwd/name 免客户端反查(打开中/已回收的会话拿不到名字),
      // path 供客户端站内通知「查看」回跳(服务器重启后旧 id 失效,path 是可靠凭据)
      gSend({ t: "task_done", id, cwd: entry.cwd, name: entry.sm?.getSessionName?.() || "", path: entry.s.sessionFile });
      scriptRoutes.settled(entry.cwd); // AI 可能刚写了 .agents/scripts:签名变了才广播
      autoName(entry, id).catch(() => {}); // 异步命名,失败不影响主流程
    }
  });

  return { id, cwd: workdir, sessionFile: session.sessionFile, running: false };
}

// openSession 在途去重:同一文件并发重开/同 cwd 并发懒创建只建一次,后来者共享同一结果
// (原实现两次并发 POST 可双开会话:第二个 id 抢走客户端的 sessionId,第一个变孤儿且 abort 打不到它)
function openSession({ cwd, path }) {
  return openInflight.run(path ? `p:${path}` : `c:${cwd || DEFAULT_CWD}`, () => openSessionUncached({ cwd, path }));
}

async function runPrompt(id, text, steer = false) {
  const entry = live.get(id);
  if (!entry) throw new Error("session not loaded");
  touch(entry);
  broadcast(id, { t: "busy", v: true }); // 轮次真开始:不依赖 hello 时序,客户端终止键靠它
  const mode = steer && entry.s.isStreaming ? "steer" : "followUp"; // 空闲时插话降级为普通发送
  try {
    await entry.s.prompt(text, { streamingBehavior: mode }); // 忙时排队/插话,当前轮结束后接着跑
  } catch (err) {
    broadcast(id, { t: "error", message: String(err?.message || err) });
  }
  // "done" is emitted by agent_settled
}

// ---------- skill 列表:实现收进 skills.mjs(DefaultResourceLoader 同源 + TTL 缓存 + 在途去重) ----------

// ---------- HTTP ----------
const server = http.createServer((req, res) => {
  // 兜底:任何路由抛错(含原 try 块之前的转发段)都必须回包,不能挂着请求让客户端干等超时
  route(req, res).catch((err) => {
    try {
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
    res.writeHead(200, {
      "content-type": "text/event-stream",
      "cache-control": "no-cache",
      connection: "keep-alive",
      "access-control-allow-origin": "*",
    });
    // 重连对齐快照:各会话仍待答的决策卡。全局流没有 seq/回放,断线期间错过的
    // ui_request/ui_resolve 靠这份快照在客户端 reconcile(徽标不丢不多);不带 asks 的旧客户端照旧忽略
    const asks = [];
    for (const [id, e] of live) {
      for (const [, h] of e.askBridge?.pending ?? []) {
        asks.push({ id, reqId: h.req.id, title: h.req.title, cwd: e.cwd, path: e.s.sessionFile });
      }
    }
    res.write(`data: ${JSON.stringify({ t: "hello", asks })}\n\n`);
    gClients.add(res);
    const hb = setInterval(() => res.write(": hb\n\n"), 15000);
    req.on("close", () => {
      clearInterval(hb);
      gClients.delete(res);
    });
    return;
  }

  if (url.pathname === "/api/models" && req.method === "GET") {
    return send(res, 200, { models: await chatModels() });
  }

  // skill 列表(输入框 / 联想用):实现收进 skills.mjs(DefaultResourceLoader 同源 + TTL 缓存,失败退回两目录扫描)
  if (await handleSkillsApi(req, res, url, DEFAULT_CWD)) return;

  if (await handleMiscApi(req, res, url)) return;

  if (await handleUploadApi(req, res, url)) return;

  // 工具结果图片:按 toolCallId 从内存消息现抽(GET messages 只带 imgs 数量不带字节,防响应撑大)
  if (url.pathname.startsWith("/api/toolimg/") && req.method === "GET") {
    const [, , , sessionId, callId, idxStr] = url.pathname.split("/");
    const entry = sessionId ? live.get(sessionId) : null;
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

  // 工作区列表/置顶/隐藏:实现收进 workspaces.mjs(clear-sessions 留下:要逐出 live 会话)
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
    for (const [id, e] of [...live]) {
      if (!e.s?.sessionFile || e.s.isStreaming || !e.cwd) continue;
      let real = null;
      try {
        real = await fs.promises.realpath(e.cwd);
      } catch {}
      if (!real || !want.has(real)) continue;
      settleAllPendingUi(e); // 工作区清理顺带卸载会话:先解决未决决策卡
      closeClients(e); // 再断流:正在看这些会话的客户端立刻走重连阶梯,而非对着僵尸连接假在线
      try {
        await e.s.dispose();
      } catch {}
      live.delete(id);
    }
    const liveFiles = new Set(
      [...live.values()].map((e) => e.s?.sessionFile).filter(Boolean),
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
    // /api/sessions
    if (parts[0] === "sessions" || parts[0] === "api" && parts[1] === "sessions") {
      const idx = parts[0] === "api" ? 2 : 1;
      const id = parts[idx];

      if (!id && req.method === "GET") {
        const cwd = url.searchParams.get("cwd") || DEFAULT_CWD;
        const list = await SessionManager.list(cwd);
        const runningPaths = new Set([...live.values()].filter((e) => e.s.isStreaming).map((e) => e.s.sessionFile));
        const raw = list
          .sort((a, b) => b.modified - a.modified)
          .slice(0, 50)
          .map((s) => ({
            id: s.id,
            name: s.name ? sanitizeTitle(s.name) : sanitizeTitle(s.firstMessage),
            path: s.path,
            cwd: s.cwd,
            modified: s.modified,
            messageCount: s.messageCount,
            running: runningPaths.has(s.path),
          }));
        await Promise.all(raw.map(async (s) => { s.preview = await lastMessagePreview(s.path); })); // 尾部消息预览,并发读
        return send(res, 200, { sessions: raw });
      }

      if (!id && req.method === "POST") {
        const body = await readBody(req);
        const info = await openSession({ cwd: body.cwd, path: body.path });
        return send(res, 200, info);
      }

      if (id) {
        const entry = live.get(id);
        const sub = parts[idx + 1];

        // 重命名:加载中的走 appendSessionInfo(与 autoName 同机制);
        // 未加载的向 jsonl 追加 session_info 行(pi CLI 同样读最新一条)
        if (sub === "rename" && req.method === "POST") {
          const body = await readBody(req);
          const name = sanitizeTitle(String(body?.name || ""));
          if (entry) {
            entry.sm.appendSessionInfo(name);
            broadcast(id, { t: "session_name", name });
            gSend({ t: "session_name", id, name });
            return send(res, 200, { ok: true, name });
          }
          const file = url.searchParams.get("path") || String(body?.path || "");
          if (!file || !fs.existsSync(file)) return send(res, 404, { error: "session file not found" });
          try {
            const fh = await fs.promises.open(file, "r+");
            try {
              const size = (await fh.stat()).size;
              const tail = Buffer.alloc(Math.min(size, 4096));
              await fh.read(tail, 0, tail.length, size - tail.length);
              let lastId = null;
              for (const line of tail.toString("utf8").split("\n").filter(Boolean)) {
                try {
                  const e = JSON.parse(line);
                  if (e?.id && e.type !== "session") lastId = e.id;
                } catch {}
              }
              const info = {
                type: "session_info",
                id: "rn" + randomUUID().slice(0, 8),
                ...(lastId ? { parentId: lastId } : {}),
                timestamp: new Date().toISOString(),
                name,
              };
              let needsNl = size > 0;
              if (needsNl) {
                const lastByte = Buffer.alloc(1);
                await fh.read(lastByte, 0, 1, size - 1);
                needsNl = lastByte[0] !== 0x0a;
              }
              await fh.appendFile((needsNl ? "\n" : "") + JSON.stringify(info) + "\n");
            } finally {
              await fh.close();
            }
            gSend({ t: "session_name", id, name });
            return send(res, 200, { ok: true, name });
          } catch (e) {
            return send(res, 500, { error: `rename failed: ${e?.message || e}` });
          }
        }

        if (sub === "events" && req.method === "GET") {
          if (!entry) return send(res, 404, { error: "session not loaded" });
          touch(entry);
          res.writeHead(200, {
            "content-type": "text/event-stream",
            "cache-control": "no-cache",
            connection: "keep-alive",
            "access-control-allow-origin": "*",
          });
          res.write(`data: ${JSON.stringify({ t: "hello", id, busy: entry.s.isStreaming, queued: entry.s.pendingMessageCount, lastSeq: entry.seq })}\n\n`);
          entry.clients.add(res);
          // 心跳即活跃:还连着收心跳的客户端算"在用",TTL sweeper 不回收它(断开后恢复 30 min 计时);
          // 否则挂机查看的会话每 30 min 被强制断流 → 客户端 revive → 整段 transcript 重建
          const hb = setInterval(() => {
            touch(entry);
            res.write(": hb\n\n");
          }, 15000);
          req.on("close", () => {
            clearInterval(hb);
            entry.clients.delete(res);
          });
          return;
        }

        if (!sub && req.method === "DELETE") {
          const delFile = url.searchParams.get("file") === "1";
          if (entry) {
            settleAllPendingUi(entry); // 卸载前解决未决决策卡,别让工具 Promise 吊死
            closeClients(entry); // 先断流再 dispose:其他端立刻走重连阶梯(404 → revive → 文件已删 → 清场)
            await entry.s.dispose();
            live.delete(id);
          } else if (!delFile) {
            return send(res, 404, { error: "session not loaded" });
          }
          if (delFile) {
            // 只删 SessionManager 登记过的文件，避免任意路径删除
            const cwd = url.searchParams.get("cwd") || DEFAULT_CWD;
            const hit = (await SessionManager.list(cwd)).find((s) => s.id === id);
            if (!hit) return send(res, 404, { error: "session file not found" });
            await fs.promises.rm(hit.path, { force: true });
            wsStore.invalidate(); // 会话文件已删:工作区派生缓存失效
          }
          return send(res, 200, { ok: true });
        }

        if (!entry) return send(res, 404, { error: "session not loaded (POST /api/sessions {path}) to load" });

        if (sub === "messages" && req.method === "GET") {
          touch(entry);
          // 读序:seq → pendingUi → 返回。pendingUi 在 seq 之后读,窗口内的 ui_request 会从
          // SSE buffer 重放(seq>lastSeq),快照重复项由客户端按 reqId 去重;反向顺序会丢卡
          const lastSeq = entry.seq;
          // 先取消息再取 seq:seq>lastSeq 的事件都可安全重放;当前流式半截消息由 message_end 全量覆盖自愈
          const messages = simplifiedMessages(entry);
          const pendingUi = [...(entry.askBridge?.pending.values() ?? [])].map((h) => h.req); // 断线重连恢复未决决策卡
          return send(res, 200, { messages, lastSeq, running: entry.s.isStreaming, queued: entry.s.pendingMessageCount, pendingUi });
        }

        // 决策卡应答:选项/自定义 {id,value} 或取消 {id,cancelled:true} 或转手动 {id,manual:true};不存在的 reqId 返 410(已超时/已应答/会话已重开)
        if (sub === "ui_response" && req.method === "POST") {
          const body = await readBody(req);
          const reqId = String(body.id ?? "");
          if (body.manual === true) {
            // 转手动:只撤业务倒计时,卡继续挂着;服务端已到期应答 → 410,客户端静默等 ui_resolve
            if (body.value !== undefined || body.cancelled !== undefined) return send(res, 400, { error: "manual cannot be combined with value or cancelled" });
            if (!entry.askBridge?.hold(reqId)) return send(res, 410, { error: "request expired or already answered" });
            return send(res, 200, { ok: true });
          }
          const cancelled = body.cancelled === true;
          const value = typeof body.value === "string" ? body.value.trim() : "";
          if (cancelled && value) return send(res, 400, { error: "cancelled and value are mutually exclusive" });
          if (!cancelled && !value) return send(res, 400, { error: "value (1-1000 chars) or cancelled:true required" });
          if (!cancelled && value.length > 1000) return send(res, 400, { error: "value too long (max 1000 chars)" });
          const hit = entry.askBridge?.pending.get(reqId);
          if (!hit) return send(res, 410, { error: "request expired or already answered" });
          touch(entry);
          const auto = body.auto === true; // 客户端倒计时到点的兜底应答(服务端通常已先到期,这里落 410)
          hit.settle(cancelled ? { cancelled: true } : auto ? { value, auto: true } : { value }); // 唯一 settle:后续重复应答自然落到 410
          return send(res, 200, { ok: true });
        }

        if (sub === "message" && req.method === "POST") {
          const body = await readBody(req);
          if (!body.text?.trim()) return send(res, 400, { error: "text required" });
          const steer = body.steer === true;
          touch(entry);
          // 锁内同步完成「判队/发起」:与 abort/撤回串行防交错;prompt 轮次本身不持锁,abort 仍可随时插队
          const { queued } = await cmdLock.run(id, () => {
            const e2 = live.get(id);
            if (!e2) throw new Error("session not loaded");
            const q = !steer && e2.s.isStreaming; // 发送时正在跑→这条会排队(followUp);插话不排队
            runPrompt(id, body.text, steer); // async; results arrive via SSE
            return { queued: q };
          });
          return send(res, 200, { ok: true, queued });
        }

        if (sub === "model" && req.method === "GET") {
          const m = entry.s.model;
          return send(res, 200, { id: m ? (typeof m.provider === "string" ? m.provider : m.provider?.id ?? "") + "/" + m.id : null });
        }

        if (sub === "model" && req.method === "POST") {
          const body = await readBody(req);
          const m = (await chatModels()).find((x) => x.id === body.id);
          if (!m) return send(res, 400, { error: "unknown model" });
          touch(entry);
          const full = modelRuntime.getAllModels().find((x) => (typeof x.provider === "string" ? x.provider : x.provider?.id ?? "") + "/" + x.id === body.id);
          await entry.s.setModel(full);
          broadcast(id, { t: "model", id: m.id, name: m.name });
          return send(res, 200, { id: m.id });
        }

        if (sub === "thinking" && req.method === "GET") {
          touch(entry);
          return send(res, 200, { level: entry.s.thinkingLevel, levels: entry.s.getAvailableThinkingLevels() });
        }

        if (sub === "thinking" && req.method === "POST") {
          const body = await readBody(req);
          const levels = entry.s.getAvailableThinkingLevels();
          if (!levels.includes(body.level)) return send(res, 400, { error: "invalid thinking level", levels });
          touch(entry);
          entry.s.setThinkingLevel(body.level);
          return send(res, 200, { level: entry.s.thinkingLevel, levels });
        }

        if (sub === "abort" && req.method === "POST") {
          touch(entry);
          // 锁内串行:摘队列→停当前轮→重排续跑。与并发发送互斥,防「消息在 abort 与重排之间插队/被误停」
          const { requeued } = await cmdLock.run(id, async () => {
            const q = entry.s.clearQueue();
            settleAllPendingUi(entry); // 同步解决挂着的提问(按取消):必须在 abort 前完成,否则模型可能在取消后、中止前继续跑
            await entry.s.abort();
            for (const t of q.followUp) runPrompt(id, t);
            return { requeued: q.followUp.length };
          });
          return send(res, 200, { ok: true, requeued });
        }

        if (sub === "queue" && req.method === "DELETE") {
          touch(entry);
          // 撤回第 index 条排队消息:整体摘下→剔除→剩余原样重排(不动当前流式轮);锁内串行防交错
          const idx = Number(url.searchParams.get("index") ?? -1);
          const out = await cmdLock.run(id, async () => {
            const q = entry.s.clearQueue();
            const requeue = () => {
              if (entry.s.isStreaming) {
                for (const t of q.steering) entry.s.steer(t);
                for (const t of q.followUp) entry.s.followUp(t);
              } else {
                for (const t of [...q.steering, ...q.followUp]) runPrompt(id, t); // 竞态:已空闲则逐条重跑
              }
            };
            if (idx < 0 || idx >= q.followUp.length) {
              requeue(); // 越界:不丢消息,原样放回
              return { status: 400, body: { error: "index out of range" } };
            }
            const removed = q.followUp[idx];
            q.followUp = q.followUp.filter((_, i) => i !== idx);
            requeue();
            return { status: 200, body: { ok: true, removed } };
          });
          return send(res, out.status, out.body);
        }
      }
    }

    send(res, 404, { error: "not found" });
  } catch (err) {
    send(res, 500, { error: String(err?.message || err) });
  }
}

modelRuntime = await ModelRuntime.create().catch((e) => {
  console.error("model runtime failed:", e?.message);
  return null;
});
server.listen(PORT, HOST, () => {
  console.log(`PiBuddy server listening on http://${HOST}:${PORT}`);
  console.log(`Token: ${TOKEN}`);
  if (!process.env.PIBUDDY_TOKEN) {
    console.log("(auto-generated; set PIBUDDY_TOKEN env to fix it across restarts)");
  }
});

for (const sig of ["SIGINT", "SIGTERM"]) {
  process.on(sig, async () => {
    for (const [, e] of live) {
      settleAllPendingUi(e); // 退出前解决未决决策卡,工具 Promise 不悬挂到进程死
      e.s.dispose();
    }
    // res.write 异步落盘,立即 exit 会把缓冲里的 ui_resolve 截断(手机端收不到摘卡广播);
    // 给 libuv 一轮 flush 时间再退
    setTimeout(() => process.exit(0), 200);
  });
}
