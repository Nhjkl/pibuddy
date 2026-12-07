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
import { createAgentSession, SessionManager, ModelRuntime, DefaultResourceLoader, getAgentDir, loadSkillsFromDir, createCodemodeExtension, createToolSearchExtension, createMcpExtension } from "@earendil-works/pi-coding-agent";
import { createCmdLock, createInflight, simplifyMessage, extractText, toolPreview, pickToolImage, createSimplifyCache, createAskBridge, closeClients, sanitizeTitle, stripTitleNoise, UPLOAD_DIR, UPLOAD_MAX, UPLOAD_TTL_MS, safeUploadName, uploadMime } from "./lib.mjs";
import { Type } from "typebox"; // ask_user 参数 schema(与 SDK 同一 typebox)
import { scanScripts, describeScripts, resolveOutputFile, createScriptRunner, createScriptsWatcher } from "./project_scripts.mjs";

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
// 项目脚本(.agents/scripts 规范):运行器 + 目录监听;变了走全局通道 scripts_changed,客户端自动刷新按钮菜单
const scriptRunner = createScriptRunner({ runsDir: path.join(os.tmpdir(), "pibuddy", "runs") });
const scriptsWatcher = createScriptsWatcher((cwd) => gSend({ t: "scripts_changed", cwd }));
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
function send(res, code, obj) {
  const body = JSON.stringify(obj);
  res.writeHead(code, {
    "content-type": "application/json; charset=utf-8",
    "access-control-allow-origin": "*",
  });
  res.end(body);
}

function authorized(req, url) {
  // EventSource (H5 client) cannot set headers — accept ?token= as well
  return req.headers.authorization === `Bearer ${TOKEN}` || url.searchParams.get("token") === TOKEN;
}

function readBody(req, limit = 1024 * 1024) {
  return new Promise((resolve, reject) => {
    let data = "";
    req.on("data", (c) => {
      data += c;
      if (data.length > limit) {
        reject(new Error("payload too large"));
        req.destroy();
        return;
      }
    });
    req.on("end", () => {
      try {
        resolve(data ? JSON.parse(data) : {});
      } catch {
        resolve({});
      }
    });
    req.on("error", reject);
  });
}

function readRaw(req, limit) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    req.on("data", (c) => {
      size += c.length;
      if (size > limit) {
        reject(new Error("payload too large"));
        req.destroy();
        return;
      }
      chunks.push(c);
    });
    req.on("end", () => resolve(Buffer.concat(chunks)));
    req.on("error", reject);
  });
}

function toolTitle(tc) {
  const a = tc?.arguments || {};
  const first = (s) => String(s ?? "").split("\n")[0].slice(0, 80);
  if (a.command) return first(a.command);
  if (a.path || a.file_path) return `${tc.name}: ${a.path || a.file_path}`;
  if (a.pattern) return `${tc.name}: ${a.pattern}`;
  if (a.query) return `${tc.name}: ${a.query}`;
  return tc.name || "tool";
}

// 增量 simplify 缓存:稳定消息(除流式尾条)按源对象同一性复用上次的输出,算法见 lib.createSimplifyCache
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
// 首轮 agent_settled 后,用一次性 in-memory 会话(与会话同模型、零工具)生成 ≤16 字标题,
// appendSessionInfo 写入原生 session_info 条目(pi CLI 与列表接口都能读到),整个生命周期只命名一次


// 列表预览:读会话 jsonl 尾部最近一条消息,限 60 字(轻量,每次列表调 50 次内可接受)
async function lastMessagePreview(file) {
  try {
    const fh = await fs.promises.open(file, "r");
    try {
      const size = (await fh.stat()).size;
      const len = Math.min(size, 8192);
      const buf = Buffer.alloc(len);
      await fh.read(buf, 0, len, size - len);
      const lines = buf.toString("utf8").split("\n").filter(Boolean);
      for (let i = lines.length - 1; i >= 0; i--) {
        let e;
        try {
          e = JSON.parse(lines[i]);
        } catch {
          continue;
        }
        if (e?.type !== "message" || !e.message) continue;
        const text = extractText(e.message.content ?? "").replace(/\s+/g, " ").trim();
        if (!text) continue;
        return stripTitleNoise(text).trim().slice(0, 60);
      }
    } finally {
      await fh.close();
    }
  } catch {}
  return "";
}

async function autoName(entry, id) {
  if (entry.naming || !entry.sm) return;
  try {
    if (entry.sm.getSessionName()) return; // 已有名字(重开的老会话/已命名)→ 跳过
  } catch {}
  entry.naming = true;
  let tmp = null;
  try {
    let userText = "";
    let replyText = "";
    for (const e of entry.sm.getEntries()) {
      if (e.type !== "message" || !e.message) continue;
      const text = extractText(e.message.content ?? "");
      if (!text) continue;
      if (!userText && e.message.role === "user") userText = text;
      if (e.message.role === "assistant") replyText = text; // 不断覆盖,留最后一轮回复
    }
    if (!userText) return;

    const tmpSm = SessionManager.inMemory(entry.cwd);
    tmp = (await createAgentSession({
      cwd: entry.cwd,
      modelRuntime: modelRuntime || undefined,
      sessionManager: tmpSm,
      noTools: "all", // 纯文本问答,不装配任何工具
    })).session;
    if (entry.s.model) await tmp.setModel(entry.s.model); // 与会话同模型,免维护"小模型"配置
    let out = "";
    tmp.subscribe((ev) => {
      if (ev.type === "message_end" && ev.message?.role === "assistant") out += extractText(ev.message.content ?? "");
    });
    await Promise.race([
      tmp.prompt(
        `用不超过16个字的简体中文标题概括这次对话的用户意图。只输出标题本身:不要引号、句号、"标题:"之类前缀、任何解释或换行。\n\n<用户消息>\n${userText.slice(0, 500)}\n</用户消息>\n<助手回复>\n${replyText.slice(0, 500)}\n</助手回复>`,
      ),
      new Promise((_, rej) => setTimeout(() => rej(new Error("naming timeout")), 30000)),
    ]);
    const title = sanitizeTitle(out);
    if (!title) return;
    entry.sm.appendSessionInfo(title);
    broadcast(id, { t: "session_name", name: title }); // 会话流:在看这个会话的客户端可即时感知
    gSend({ t: "session_name", id, name: title }); // 全局流:开着的会话列表可即时刷新(客户端暂未处理,忽略无害)
  } catch {
    // 生成失败静默跳过:列表会退回 firstMessage 展示
  } finally {
    entry.naming = false;
    if (tmp) tmp.dispose()?.catch(() => {}); // 同上:dispose() 可能返回 undefined
  }
}

// ---------- 决策卡桥:ask_user 的真分叉提问转 SSE 卡片,在手机上点选 ----------
// 默认永不业务超时;24h 仅为资源兜底(Map/Promise 不悬挂),按取消解决。
// 模型显式传 autoDelaySec(仅限可低成本撤销的决策)时才有服务端倒计时,到点按推荐项自动应答;客户端 {manual:true} 可撤掉倒计时。
const UI_ASK_TTL_MS = 24 * 60 * 60 * 1000;

function makeUiContext(entry, id) {
  const bridge = createAskBridge({
    sessionId: id,
    ttlMs: UI_ASK_TTL_MS,
    broadcast: (obj) => broadcast(id, obj),
    gSend,
    meta: () => ({ cwd: entry.cwd, path: entry.s.sessionFile }), // 通知回跳凭据,广播时才取(值在会话建后才完整)
  });
  entry.askBridge = bridge; // 快照/应答/生命周期都从这里取
  return new Proxy(
    {
      // 只桥 select → ask 卡(单选+自定义);confirm/input 不桥接:PiBuddy 没有工具审批,也没有多问表单
      // SDK 契约 select:解决为文本或 undefined(取消);倒计时/推荐等完整结果走下面的 selectAsk
      select: (title, options, opts) => bridge.requestAsk(title, options, opts?.hint, opts).then((r) => (r.cancelled ? undefined : r.value)),
      // 完整结果 { value, auto? } | { cancelled: true }。必须挂在本对象上:runner 用 {...ui} 展开 uiContext,
      // 只有自有属性能透传到工具里的 ctx.ui(Proxy 的 get 兜底不算)
      selectAsk: (title, options, opts) => bridge.requestAsk(title, options, opts?.hint, opts),
      notify: (message, type) => broadcast(id, { t: "ui_notify", message: String(message ?? ""), type: type ?? "info" }),
    },
    { get: (t, p) => (p in t ? t[p] : () => {}) }, // confirm/editor/custom/setStatus 等终端方法一律 no-op
  );
}

function settleAllPendingUi(entry) {
  entry.askBridge?.settleAll();
}

// 进程内 ask_user 扩展:只在真正分叉点把选择权交给人。不写 ~/.pi 扩展文件,不污染全局目录
function makeAskUserExtension() {
  return {
    name: "pibuddy-ask-user",
    factory: (pi) => {
      pi.registerTool({
        name: "ask_user",
        label: "Ask user",
        description:
          "Ask the user ONE decision question with 2-4 mutually exclusive options when the work reaches a real fork that changes the outcome. The user taps one option or types a custom answer in the PiBuddy app; the answer comes back as text. Set `recommended` to the option you advise; set `autoDelaySec` only when every option is cheap to undo so the user's silence means 'go with your recommendation' after a short countdown.",
        promptSnippet: "ask_user: put a real decision fork in front of the user as tappable options",
        // 注意:guidelines 平铺进 <rules>,每条必须自带 ask_user 名字,不能写 "use this tool when..."
        promptGuidelines: [
          "Use ask_user only at a real fork: the choice changes architecture/data/product outcome, an action is irreversible or costly and the right choice is unclear, or required information cannot be inferred from context. Do not use ask_user for naming, formatting, or details you can decide yourself.",
          "ask_user asks exactly ONE question with 2-4 short, mutually exclusive options (each within 12 Chinese characters / 40 chars). Never split one topic into multiple ask_user calls.",
          "ask_user options must be written in full so each one is understandable on its own (the card wraps long text, never truncates). Put the option you recommend in `recommended` and explain why in one `hint` sentence.",
          "Set ask_user `autoDelaySec` (about 3) ONLY when every option is cheap to undo or redo (picking an approach, a config value, whether to add a step). Leave it unset for anything irreversible or costly (deleting data, publishing, spending money, breaking changes) so the card waits for the user.",
          "Never use ask_user for tool approval or permission (allow/deny of bash/edit/write); such approval does not exist in PiBuddy.",
          "If ask_user returns no answer (user cancelled), do not immediately repeat the same question: adopt a safe default and state the assumption, or explain what is still missing. If it says the choice was auto-selected, the user did not respond yet, so keep going and mention the assumption.",
        ],
        parameters: Type.Object({
          question: Type.String({ minLength: 1, maxLength: 200, description: "The single question to answer. Self-contained, 1-200 chars." }),
          options: Type.Array(Type.String({ minLength: 1, maxLength: 40 }), { minItems: 2, maxItems: 4, description: "2-4 mutually exclusive options, each 1-40 chars, written in full." }),
          hint: Type.Optional(Type.String({ maxLength: 300, description: "Optional background for the question (not a second question), max 300 chars. One sentence on why you lean to an option." })),
          recommended: Type.Optional(Type.Integer({ minimum: 0, maximum: 3, description: "0-based index of the option you advise. Defaults to 0." })),
          autoDelaySec: Type.Optional(Type.Integer({ minimum: 2, maximum: 60, description: "Countdown seconds before the recommended option is taken automatically. Only set when every option is cheap to undo; omit to wait indefinitely." })),
        }),
        executionMode: "sequential", // 一次只挂一张卡:并行调用会让用户同时面对多个分叉
        async execute(toolCallId, params, signal, onUpdate, ctx) {
          // schema 已管类型/数量/长度;这里再防 trim 后空白与重复选项,不给半合法卡片
          const question = String(params.question ?? "").trim();
          const options = (Array.isArray(params.options) ? params.options : []).map((o) => String(o ?? "").trim()).filter(Boolean);
          const hint = params.hint ? String(params.hint).trim() : "";
          if (!question || question.length > 200) throw new Error("ask_user: question must be 1-200 characters after trim");
          if (options.length < 2 || options.length > 4) throw new Error("ask_user: options must contain 2-4 non-empty items");
          if (options.some((o) => o.length > 40)) throw new Error("ask_user: each option must be at most 40 characters");
          if (new Set(options).size !== options.length) throw new Error("ask_user: options must not repeat");
          if (hint.length > 300) throw new Error("ask_user: hint must be at most 300 characters");
          if (signal?.aborted) return { content: [{ type: "text", text: "ask_user cancelled: the task was stopped before the question was shown." }], details: { cancelled: true } };
          const recommended = params.recommended ?? 0;
          if (!Number.isInteger(recommended) || recommended < 0 || recommended >= options.length) throw new Error(`ask_user: recommended must be an index into options (0-${options.length - 1})`);
          const autoDelaySec = params.autoDelaySec;
          if (autoDelaySec !== undefined && (!Number.isInteger(autoDelaySec) || autoDelaySec < 2 || autoDelaySec > 60)) throw new Error("ask_user: autoDelaySec must be an integer between 2 and 60");
          const uiOpts = { ...(hint ? { hint } : {}), recommended, ...(autoDelaySec !== undefined ? { autoDelaySec } : {}) };
          // selectAsk 拿完整结果(含 auto 标记);没有时(非本服务端的 uiContext)退回 SDK 契约 select
          const pick =
            typeof ctx.ui?.selectAsk === "function"
              ? await ctx.ui.selectAsk(question, options, uiOpts)
              : await ctx.ui.select(question, options, uiOpts).then((v) => (v === undefined ? { cancelled: true } : { value: v }));
          if (pick.cancelled)
            return {
              content: [{ type: "text", text: "用户取消了这次选择，没有给出答案。不要立即用 ask_user 重复同一问题；如有安全默认方案可自行采用并说明假设，或说明还缺什么信息。" }],
              details: { cancelled: true },
            };
          if (pick.auto)
            return {
              content: [{ type: "text", text: `用户未操作，已按推荐自动选择：${pick.value}。这是用户没有及时回应时的默认选择，按它继续并说明这一假设。` }],
              details: { answer: pick.value, auto: true, recommended },
            };
          return { content: [{ type: "text", text: `用户选择了：${pick.value}` }], details: { answer: pick.value, recommended } };
        },
      });
    },
  };
}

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
  await session.bindExtensions({ uiContext: makeUiContext(entry, id), mode: "rpc" }); // 触发 session_start,后台连接 MCP 服务器(首个 prompt 最多等 10s 直连工具)
  live.set(id, entry);
  wsCache = null; // 新会话文件落盘:工作区派生缓存失效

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
      scriptsWatcher.settled(entry.cwd); // AI 可能刚写了 .agents/scripts:签名变了才广播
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

// ---------- skill 列表:与真实会话同源(DefaultResourceLoader),cwd 级 TTL 缓存 + 在途去重 ----------
const SKILL_TTL = 60_000;
const skillCache = new Map(); // cwd -> { at, skills }
const skillInflight = new Map(); // cwd -> Promise(防并发重扫)
async function listSkillsFull(cwd) {
  const hit = skillCache.get(cwd);
  if (hit && Date.now() - hit.at < SKILL_TTL) return hit.skills;
  const pending = skillInflight.get(cwd);
  if (pending) return pending;
  const job = (async () => {
    const loader = new DefaultResourceLoader({
      cwd,
      agentDir: getAgentDir(),
      // 不加载扩展/模板/主题/上下文文件:都进不了 skill 列表,白费工夫
      noExtensions: true,
      noPromptTemplates: true,
      noThemes: true,
      noContextFiles: true,
    });
    await loader.reload();
    return loader.getSkills().skills.map((s) => ({
      name: s.name,
      description: s.description,
      source: s.sourceInfo?.scope === "project" ? "project" : "global", // 客户端徽标只认 project/global
      path: s.filePath,
      disableModelInvocation: !!s.disableModelInvocation,
    }));
  })();
  skillInflight.set(cwd, job);
  try {
    const skills = await job;
    skillCache.set(cwd, { at: Date.now(), skills });
    return skills;
  } catch {
    return null; // 调用方退回纯文件扫描
  } finally {
    skillInflight.delete(cwd);
  }
}

// ---------- workspaces(工作区列表:会话文件派生 + 置顶偏好) ----------
const WORKSPACE_PREFS = path.join(getAgentDir(), "pibuddy-workspaces.json");
let wsCache = null; // { at, items } — 派生结果缓存 30s;openSession/删会话时置 null 失效

// 置顶/偏好:~/.pi/agent/pibuddy-workspaces.json,原子写 0600;读不到或损坏视为空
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
// 目录不存在/不可进直接不返回,/tmp 与临时目录排除)。「最近用过」=「最近有会话」,不落盘
async function deriveWorkspaces() {
  if (wsCache && Date.now() - wsCache.at < 30e3) return wsCache.items;
  const rootsDir = path.join(getAgentDir(), "sessions");
  let dirs = [];
  try {
    dirs = (await fs.promises.readdir(rootsDir, { withFileTypes: true })).filter((d) => d.isDirectory());
  } catch {
    return [];
  }
  const excluded = new Set([path.resolve(TEMP_CWD), "/tmp"]);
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
          await fs.promises.access(real, fs.constants.R_OK | fs.constants.X_OK);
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

  if (url.pathname === "/api/health") return send(res, 200, { ok: true });

  // APK 下载:免 token(手机浏览器直接下),目录白名单防路径穿越
  if (url.pathname.startsWith("/dl/")) {
    const name = url.pathname.slice(4);
    const file = path.join(import.meta.dirname, "dl", path.basename(name));
    if (!/^[-.A-Za-z0-9]+$/.test(name) || !fs.existsSync(file)) return send(res, 404, { error: "not found" });
    res.writeHead(200, { "content-type": name.endsWith(".apk") ? "application/vnd.android.package-archive" : "application/octet-stream", "content-length": fs.statSync(file).size });
    return fs.createReadStream(file).pipe(res);
  }

  if (!authorized(req, url)) return send(res, 401, { error: "unauthorized" });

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

  // skill 列表(输入框 / 联想用):与真实会话同源,用 DefaultResourceLoader 取全量——
  // 纯扫 ~/.pi/agent/skills + 项目 .pi/skills 会漏掉 ~/.agents/skills、祖先目录 .agents/skills、package 自带 skill 等。
  // 不传 extensionFactories(MCP/codemode/tool_search 只贡献工具不贡献 skill),cwd 级 TTL 缓存避免每请求重扫;
  // 失败退回旧的两目录纯文件扫描——联想是锦上添花,不能挂。prompt() 内部默认展开 /skill:name
  if ((url.pathname === "/api/skills" || url.pathname === "/skills") && req.method === "GET") {
    const cwd = url.searchParams.get("cwd") || DEFAULT_CWD;
    let skills = await listSkillsFull(cwd);
    if (!skills) {
      const scan = (dir, source) => {
        try {
          return loadSkillsFromDir({ dir, source }).skills;
        } catch {
          return []; // 目录不存在/不可读即空,不报错
        }
      };
      const all = [...scan(path.join(getAgentDir(), "skills"), "global"), ...scan(path.join(cwd, ".pi", "skills"), "project")];
      const byName = new Map();
      for (const s of all) byName.set(s.name, s);
      skills = [...byName.values()].map((s) => ({
        name: s.name,
        description: s.description,
        source: s.source === "project" ? "project" : "global",
        path: s.filePath,
        disableModelInvocation: !!s.disableModelInvocation,
      }));
    }
    return send(res, 200, { skills });
  }

  // 最新版本:扫 dl 目录文件名取最大 semver,发新版只需 cp 新 APK 进来
  const DL_DIR = path.join(import.meta.dirname, "dl");
  if (url.pathname === "/api/version" && req.method === "GET") {
    try {
      const fsMod = fs.promises;
      const files = (await fsMod.readdir(DL_DIR)).filter((f) => /^PiBuddy-v(\d+\.\d+\.\d+)\.apk$/.test(f));
      let best = null;
      for (const f of files) {
        const v = f.match(/^PiBuddy-v(\d+\.\d+\.\d+)\.apk$/)[1].split(".").map(Number);
        if (!best || v[0] * 1e6 + v[1] * 1e3 + v[2] > best.k) best = { v, k: v[0] * 1e6 + v[1] * 1e3 + v[2], f };
      }
      if (!best) return send(res, 200, { latest: null });
      const size = (await fsMod.stat(path.join(DL_DIR, best.f))).size;
      return send(res, 200, { latest: best.v.join("."), apk: best.f, size });
    } catch {
      return send(res, 200, { latest: null });
    }
  }

  // MCP 服务器列表(设置页展示):直接读 ~/.pi/agent/mcp.json
  if (url.pathname === "/api/mcp" && req.method === "GET") {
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
    return send(res, 200, { servers: list });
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

  // 附件上传(图片 / 任意文件):存临时目录返回绝对路径,消息里以路径引用
  // (图片 AI 用 read 工具直接看;其它文件 AI 按扩展名选工具:pdftotext / unzip / read …)
  if (url.pathname === "/api/upload" && req.method === "POST") {
    const name = safeUploadName(url.searchParams.get("name"));
    await fs.promises.mkdir(UPLOAD_DIR, { recursive: true });
    // 顺手清理 48h 前的旧附件,防临时目录无限膨胀
    for (const f of await fs.promises.readdir(UPLOAD_DIR)) {
      const p = path.join(UPLOAD_DIR, f);
      const st = await fs.promises.stat(p).catch(() => null);
      if (st?.isFile() && Date.now() - st.mtimeMs > UPLOAD_TTL_MS) await fs.promises.rm(p, { force: true });
    }
    const buf = await readRaw(req, UPLOAD_MAX);
    const id = `${Date.now().toString(36)}${randomBytes(3).toString("hex")}`;
    const file = path.join(UPLOAD_DIR, `${id}-${name}`);
    await fs.promises.writeFile(file, buf, { flag: "wx" });
    return send(res, 200, { path: file, size: buf.length, name });
  }

  // 回显已上传的附件(仅限上传目录内,防任意文件读取):图片内联,其它类型按下载处理
  if (url.pathname === "/api/file" && req.method === "GET") {
    const base = path.basename(url.searchParams.get("path") || "");
    const file = path.resolve(UPLOAD_DIR, base);
    const mime = uploadMime(file);
    if (!file.startsWith(UPLOAD_DIR + path.sep) || !fs.existsSync(file) || !fs.statSync(file).isFile()) {
      return send(res, 404, { error: "not found" });
    }
    const inline = mime.startsWith("image/");
    res.writeHead(200, {
      "content-type": mime,
      "content-length": fs.statSync(file).size,
      "content-disposition": inline ? "inline" : `attachment; filename*=UTF-8''${encodeURIComponent(base)}`,
    });
    return fs.createReadStream(file).pipe(res);
  }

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
        await fs.promises.access(real, fs.constants.R_OK | fs.constants.X_OK);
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
    return send(res, 200, { home: os.homedir(), pins: prefs.pins, hidden: prefs.hidden, workspaces: items });
  }

  // 置顶/取消置顶工作区(存偏好文件,手机/网页共用一台服务器即同步)
  if (url.pathname === "/api/workspaces/pin" && req.method === "POST") {
    const body = await readBody(req);
    const cwd = path.resolve(typeof body.cwd === "string" ? body.cwd : "");
    if (!path.isAbsolute(cwd)) return send(res, 400, { error: "cwd must be absolute" });
    const prefs = await readWorkspacePrefs();
    const pins = prefs.pins.filter((p) => p !== cwd);
    if (body.pinned !== false) pins.unshift(cwd); // 最近置顶在前
    if (pins.length > 50) pins.length = 50;
    await writeWorkspacePrefs({ version: 1, pins, hidden: prefs.hidden });
    return send(res, 200, { ok: true, pins, hidden: prefs.hidden });
  }

  // 隐藏/恢复工作区条目(不动会话文件)。cwd 单个或 cwds 数组;隐藏时顺带移出置顶
  if (url.pathname === "/api/workspaces/hide" && req.method === "POST") {
    const body = await readBody(req);
    const list = (Array.isArray(body.cwds) ? body.cwds : [body.cwd])
      .filter((p) => typeof p === "string" && path.isAbsolute(p))
      .map((p) => path.resolve(p));
    if (!list.length) return send(res, 400, { error: "cwd/cwds required" });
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
    return send(res, 200, { ok: true, pins: prefs.pins, hidden });
  }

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
    wsCache = null; // 会话数变了,派生缓存失效
    return send(res, 200, { ok: true, deleted, skipped });
  }

  // /api/scripts:项目快捷按钮(.agents/scripts 规范)
  //   GET  /api/scripts?cwd=                    → {scripts, generatePrompt, regeneratePrompt, dir, root}
  //   POST /api/scripts/run?cwd=&id=           → {runId};body {params?: string[], confirm?: bool};4xx 为 confirm/running/缺参数
  //   GET  /api/scripts/runs/:runId            → 附着到运行(SSE,先补快照)
  //   POST /api/scripts/runs/:runId/abort      → 停止
  //   GET  /api/scripts/file?cwd=&path=        → 下载 @output 白名单内的产物
  if (parts[0] === "api" && parts[1] === "scripts") {
    const cwd = url.searchParams.get("cwd") || DEFAULT_CWD;
    if (parts[2] === "run" && req.method === "POST") {
      const body = await readBody(req).catch(() => ({}));
      const script = scanScripts(cwd).scripts.find((s) => s.id === url.searchParams.get("id"));
      if (!script) return send(res, 404, { error: "脚本不存在" });
      if (script.type !== "run") return send(res, 400, { error: "该按钮不在服务端运行" });
      const running = scriptRunner.active().find((r) => r.script.file === script.file);
      if (running) return send(res, 409, { error: "running", runId: running.id });
      const params = (Array.isArray(body.params) ? body.params : []).map((v) => String(v ?? "")).slice(0, script.params.length);
      const missing = script.params.find((p, i) => p.required && !(params[i] ?? p.default ?? "").trim());
      if (missing) return send(res, 400, { error: "缺少必填参数", param: missing.name });
      if (script.confirm && body.confirm !== true) return send(res, 400, { error: "confirm", message: script.confirm });
      const args = script.params.map((p, i) => params[i] ?? p.default ?? "");
      const run = scriptRunner.start(script, args, cwd);
      return send(res, 200, { runId: run.id }); // 客户端再 GET runs/:id 附着推流(hello 带快照,不丢行)
    }
    if (parts[2] === "file" && req.method === "GET") {
      const r = resolveOutputFile(cwd, url.searchParams.get("path"));
      if (!r) return send(res, 404, { error: "不在 @output 白名单内" });
      res.setHeader("content-type", "application/octet-stream");
      res.setHeader("content-disposition", `attachment; filename="${path.basename(r.file)}"`);
      return fs.createReadStream(r.file).on("error", () => res.end()).pipe(res);
    }
    if (parts[2] === "runs" && parts[3]) {
      const run = scriptRunner.get(parts[3]);
      if (!run) return send(res, 404, { error: "运行记录不存在" });
      if (parts[4] === "abort" && req.method === "POST") {
        scriptRunner.abort(run);
        // 带上快照:客户端点「停止」时若运行其实已结束(流断过),拿快照直接收尾,不会卡在运行中
        return send(res, 200, { ok: true, run: scriptRunner.snapshot(run) });
      }
      if (!parts[4] && req.method === "GET") return scriptRunner.attach(run, req, res);
    }
    if (!parts[2] && req.method === "GET") {
      const d = describeScripts(cwd, scriptRunner);
      scriptsWatcher.watch(d.dirs.map((x) => x.dir));
      return send(res, 200, d);
    }
  }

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
            wsCache = null; // 会话文件已删:工作区派生缓存失效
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
