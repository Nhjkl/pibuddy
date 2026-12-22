// subagents.mjs — 子代理:subagent 工具(inline extension,同 ask_user 装配方式)+ 进程内子会话 + 运行注册表
// 只踩 SDK 稳定面:registerTool / createAgentSession / SessionManager.inMemory。
// 子会话不装任何扩展工厂(无 ask_user/codemode/MCP/子代理自身):防止递归放大与子代理里弹决策卡;
// 工具白名单取 agent frontmatter 的 tools(默认只读四件套),模型/思考等级可由 frontmatter 指定。
// 进度协议:child_begin(phase:"preparing",worktree 规划前广播)/child_update/child_end 走父会话 SSE(update 节流 1s);
// 终稿与轨迹随父会话 toolResult 消息的 details.pibuddy 落盘(jsonl),详情路由 live 查注册表、历史查消息。
// 插话交付按 frame 里的插话 id 判定(steer_delivery.mjs 账本),不按全文比对:正文被改也认得住。
import fs from "node:fs";
import path from "node:path";
import {
  createAgentSession,
  SessionManager,
  getAgentDir,
} from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";
import { extractText, toolPreview, toolTitle, SUBAGENT_TASK_MAX } from "./messages.mjs";
import { createSteerLedger } from "./steer_delivery.mjs";
import { slugify } from "./worktrees.mjs";
import { makeResourceEnv } from "./resource_env.mjs";
import { isProjectTrusted } from "./trust.mjs";
import { modelId } from "./sessions.mjs";

const MAX_PARALLEL = 8; // 一次调用最多并行子代理数
const MAX_CONCURRENCY = 4; // 实际同时跑的上限
export const RESULT_CAP = 50_000; // 回给父模型的合并文本上限
export const EVENT_TEXT_CAP = 4_000; // 轨迹单行文本上限
export const EVENT_TOOL_CAP = 2_000; // 轨迹里单个工具的参数/结果文本上限(整条轨迹随父会话 toolResult details 落盘)
const MAX_EVENTS = 400; // 轨迹行数上限(子会话可能跑很久)
const UPDATE_MS = 1_000; // child_update 节流
const KEEP_RUNS = 300; // 注册表里保留的已完成 run 记录数(防长驻进程涨内存)
export const DEFAULT_TOOLS = ["read", "grep", "find", "ls"]; // frontmatter 未写 tools 时的白名单:只读研究
export const STEER_CAP = 2_000; // 单条插话文本上限(路由校验与轨迹行截断同源)

// ---------- 轨迹行纯函数(runChild 与测试共用) ----------
const cap = (s, n = EVENT_TEXT_CAP) => (s.length > n ? `${s.slice(0, n)}…` : s);

// 插话框架定义在 steer_delivery.mjs(messages.mjs 转发):主聊天与子代理共用同一框架/账本,这里再导出保持既有 import 面
export { steerFrame } from "./steer_delivery.mjs";

// 一次工具调用 → 轨迹行:title 单行摘要;preview(参数)与 result(文本结果)给详情页展开用,超长截断。
// args 只在 tool_execution_start 事件里有,end 事件经 argsById 补回
export function toolEvent({ name, args, result, isError, durationMs }) {
  const e = {
    kind: "tool",
    name: String(name ?? ""),
    title: toolTitle({ name, arguments: args }),
    isError: !!isError,
    ...(durationMs != null ? { durMs: Math.round(durationMs) } : {}),
  };
  const preview = toolPreview({ arguments: args });
  if (preview) e.preview = cap(preview, EVENT_TOOL_CAP);
  const text = extractText(result?.content ?? result);
  if (text) e.result = cap(text, EVENT_TOOL_CAP);
  return e;
}

// assistant 消息 → { text, thinking }:思考块与正文分开记,轨迹各占一行
export function assistantParts(message) {
  const blocks = Array.isArray(message?.content) ? message.content : [];
  const thinking = blocks.filter((b) => b?.type === "thinking").map((b) => b.thinking ?? "").join("");
  return { text: extractText(message?.content).trim(), thinking };
}

// assistant 正文落轨迹行;插话已送达(run.steerAnswerDue)时这条 reply 带 steer:true,客户端据此把
// 该行渲染成「插话的回答」而不是普通回复。一条插话最多标一条回复,标记即清——
// 两条插话被同一轮回答合并只标一次,可接受;轨迹满时行照丢、标记照清。lastText 照旧更新。
export function applyReply(run, text) {
  run.lastText = text;
  const line = { kind: "reply", text: cap(text), ...(run.steerAnswerDue ? { steer: true } : {}) };
  run.steerAnswerDue = false;
  if (run.events.length < MAX_EVENTS) run.events.push(line);
}

// 插话送达判定:SDK 对首轮 prompt / ask_user 应答等非插话 user 消息也发 message_end(role user),
// 只认 message 正文 frame 里的插话 id 与账本队首一致的(steerRun 入队时已生成 id)——一致才由账本
// shift + 置位 steerAnswerDue(由 applyReply 消费),不匹配一律不动标记
export function steerDelivered(run, message) {
  if (run.steeringQueue?.deliver(message) == null) return false;
  run.steerAnswerDue = true;
  return true;
}

// ---------- 终稿汇总(runChild 与测试共用) ----------
const statusZh = { completed: "完成", failed: "失败", aborted: "被中止" };

// 有插话记录的 run 在文本尾部带插话摘要;completed 的再提示「可能只是中途汇报」,由父模型决定是否重派。
// notes 为空时返回空串,输出与无插话形态逐字节一致
function noteSuffix(r) {
  if (!r.notes?.length) return "";
  let s = `\n\n（用户中途插话 ${r.notes.length} 条：${r.notes.map((x) => cap(x, SUBAGENT_TASK_MAX)).join(" / ")}）`;
  if (r.status === "completed") s += "子代理在回答插话后结束，结果可能只是中途汇报。";
  return s;
}

// 合并文本回给父模型;单 run 直接给结果,多 run 用 ## 分节
export function parentText(rs) {
  if (rs.length === 1) {
    const r = rs[0];
    if (r.status === "completed") return (r.result || "子代理已完成，但没有产出文本。") + noteSuffix(r);
    const head = `子代理 ${r.agent} ${statusZh[r.status] || r.status}${r.error ? `：${r.error}` : ""}`;
    const body = r.result ? `${head}\n\n部分输出：\n${r.result}` : head;
    return body + noteSuffix(r);
  }
  // 多 run 按段预算切 RESULT_CAP:各段 header 与插话后缀先预留,剩余预算均分给各段 result(截断标记算在段内);
  // 后缀永远保住——满载时中间段被截可接受,末尾 run 的插话摘要/中途汇报提示不能被整体截断吃掉
  const headers = rs.map((r, i) => `## ${i + 1}. ${r.agent} — ${statusZh[r.status] || r.status}\n`);
  const suffixes = rs.map((r) => noteSuffix(r));
  const overhead =
    headers.reduce((n, h) => n + h.length, 0) +
    suffixes.reduce((n, s) => n + s.length, 0) +
    "\n\n".repeat(rs.length - 1).length;
  const budget = Math.max(0, Math.floor((RESULT_CAP - overhead) / rs.length) - 1);
  return rs
    .map((r, i) => headers[i] + cap(r.result || r.error || "（无输出）", budget) + suffixes[i])
    .join("\n\n");
}

// ---------- agent 发现与 frontmatter ----------
// 简化行式解析(只认 key: value 与 "- item" 列表),兼容 name/description/tools/model/thinking/
// enabled/readonly/disallowed_tools 等常见写法;列在 disallowed 里的从白名单剔除。
export function parseAgentMeta(raw, source) {
  const text = String(raw ?? "");
  const m = /^---\r?\n([\s\S]*?)\r?\n---/.exec(text);
  const meta = {
    name: "",
    description: "",
    tools: null, // null = 用 DEFAULT_TOOLS
    model: "",
    thinking: "",
    readonly: false,
    enabled: true,
    body: "", // frontmatter 之后的正文(运行时不消费,管理页详情用)
    source,
  };
  if (!m) {
    if (source) meta.name = path.basename(source, ".md");
    meta.body = text;
    return meta;
  }
  meta.body = text.slice(m[0].length).replace(/^\r?\n/, "");
  let listKey = null;
  for (const line of m[1].split(/\r?\n/)) {
    const li = /^\s*-\s+(.+)$/.exec(line);
    if (li && listKey) {
      meta[listKey].push(li[1].trim());
      continue;
    }
    const kv = /^([A-Za-z_][\w-]*)\s*:\s*(.*)$/.exec(line);
    if (!kv) {
      listKey = null;
      continue;
    }
    const key = kv[1].toLowerCase().replace(/-/g, "_");
    const val = kv[2].trim().replace(/^["']|["']$/g, "");
    const isFalse = /^(false|no|0)$/i.test(val);
    if (key === "tools" || key === "allowed_tools" || key === "disallowed_tools") {
      listKey = key;
      meta[key] = val ? val.split(/[,\s]+/).map((s) => s.trim()).filter(Boolean) : [];
    } else {
      listKey = null;
      if (key === "name") meta.name = val;
      else if (key === "description") meta.description = val;
      else if (key === "model") meta.model = val;
      else if (key === "thinking" || key === "thinking_level") meta.thinking = val;
      else if (key === "enabled") meta.enabled = !isFalse;
      else if (key === "readonly" || key === "read_only") meta.readonly = !isFalse;
    }
  }
  if (!meta.name && source) meta.name = path.basename(source, ".md");
  // 白名单解析收口在这里:显式 tools 优先,否则默认只读;disallowed 一律剔除;
  // readonly 的 agent 强制回到只读四件套(不管 tools 写了什么)
  let base = Array.isArray(meta.tools) && meta.tools.length ? meta.tools : DEFAULT_TOOLS;
  const banned = Array.isArray(meta.disallowed_tools) ? meta.disallowed_tools : [];
  base = base.filter((t) => !banned.includes(t));
  if (meta.readonly) base = base.filter((t) => DEFAULT_TOOLS.includes(t));
  meta.tools = base.length ? base : DEFAULT_TOOLS.filter((t) => !banned.includes(t));
  if (!meta.tools.length) meta.tools = ["read"];
  return meta;
}

const LIST_TTL_MS = 5_000;
let listCache = { at: 0, key: "", list: [] };

/// 全量定义(管理页用):含 enabled:false;项目级同名被「已启用的用户级」遮住时标 shadowed(仍返回)。
/// 遮蔽语义与运行时一致:用户级禁用项不进名册也不遮蔽(项目级同名仍可用);同名后者不覆盖前者。
/// 无缓存,现扫现回——管理页每次打开都要看到磁盘上的最新状态。
export function listAgentDefs(cwd, agentDir = getAgentDir()) {
  const dirs = [[path.join(agentDir, "agents"), "user"]];
  try {
    if (cwd && isProjectTrusted(cwd, agentDir)) dirs.push([path.join(cwd, ".pi", "agents"), "project"]);
  } catch {
    // trust 判定异常:按未信任处理,项目级目录不进扫描
  }
  const seen = new Set(); // 已列出(source/name):跨目录同名两条都列,同目录内同名只进一份
  const liveUser = new Set(); // 已启用的用户级名:决定项目级同名是否 shadowed
  const list = [];
  for (const [dir, source] of dirs) {
    let files = [];
    try {
      files = fs.readdirSync(dir).filter((f) => f.endsWith(".md"));
    } catch {
      continue; // 目录不存在/不可读:该级为空
    }
    for (const f of files) {
      let raw;
      try {
        raw = fs.readFileSync(path.join(dir, f), "utf8");
      } catch {
        continue;
      }
      const meta = parseAgentMeta(raw, path.join(dir, f));
      const key = `${source}/${meta.name}`;
      if (!meta.name || seen.has(key)) continue;
      seen.add(key);
      meta.origin = source;
      // 用户级启用的同名把项目级标为 shadowed;两条都返回——被遮蔽的文件也要能在管理页编辑/删除
      meta.shadowed = source === "project" && liveUser.has(meta.name);
      if (source === "user" && meta.enabled) liveUser.add(meta.name);
      list.push(meta);
    }
  }
  return list;
}

/// 运行时名册:listAgentDefs 滤掉禁用与被遮蔽;5s TTL 缓存(测试用 resetAgentCache 清)
export function listAgents(cwd, agentDir = getAgentDir()) {
  const key = `${agentDir}|${cwd || ""}`;
  const now = Date.now();
  if (listCache.key === key && now - listCache.at < LIST_TTL_MS) return listCache.list;
  const list = listAgentDefs(cwd, agentDir).filter((a) => a.enabled && !a.shadowed);
  listCache = { at: now, key, list };
  return list;
}

export function resetAgentCache() {
  listCache = { at: 0, key: "", list: [] };
}

// ---------- worktree 派工(纯函数,execute 与测试共用) ----------
// 单个 job 的 worktree 规划:enabled=false 直通父 cwd(不建);enabled=true 在 cwd 建
// 独立 worktree(名取 slugify(task)),父 cwd 是 repo 子目录时 childCwd 镜像到 worktree 内同相对路径。
// create 抛错/worktrees 未注入 → 带 error 文本(给父模型读,可自行降级为不带 worktree 重试),不抛异常炸流程
export async function planWorktree({ worktrees, enabled, task, cwd }) {
  if (!enabled) return { childCwd: cwd };
  const create = async (name) => {
    // 不传 name 时服务端生成自动名 wt-tmp-<4hex>(待定名,跑完自动定名),传 name 时用 slug
    const wt = await worktrees.create({ repo: cwd, ...(name ? { name } : {}) });
    return { wt, childCwd: wt.rel ? path.join(wt.path, wt.rel) : wt.path };
  };
  try {
    if (!worktrees) throw new Error("worktree 功能未启用");
    return await create(slugify(task));
  } catch (err) {
    // CJK 任务 slugify 后极易同名:409/already exists 时换服务端自动名(不传 name)重试一次,
    // 重试再失败才回错误文本(非碰撞错误不重试,如实回传)
    if (err?.status === 409 || /already exists/i.test(String(err?.message ?? err))) {
      try {
        return await create(undefined);
      } catch (retryErr) {
        return { error: `subagent: worktree 创建失败：${String(retryErr?.message || retryErr)}。可去掉 worktree 参数重试。` };
      }
    }
    return { error: `subagent: worktree 创建失败：${String(err?.message || err)}。可去掉 worktree 参数重试。` };
  }
}

// 路径占用判定(纯函数):任一运行中的 run 落在 p(或其子路径)下 → 占用,worktree 移除检查用。
// runs 为运行注册表 Map(也兼容记录数组);只看 status==="running" 且带 cwd 的记录
export function isPathBusy(runs, p) {
  const prefix = p + path.sep;
  const it = typeof runs?.values === "function" ? runs.values() : runs;
  for (const r of it) {
    if (r?.status !== "running" || typeof r.cwd !== "string" || !r.cwd) continue;
    if (r.cwd === p || r.cwd.startsWith(prefix)) return true;
  }
  return false;
}

// ---------- 运行时:注册表 + 工具扩展 ----------
export function createSubagentRuntime({ getModelRuntime, worktrees }) {
  const runs = new Map(); // runId -> run 记录(含运行中的 child 会话引用)
  // worktree 派工计数(路径 → {count,hint}):共享同树的并行子代理全归零才自动定名,
  // hint 记首个进场的 task(多任务同树时取第一笔,不取最后一笔)
  const wtRuns = new Map();

  function resolveModel(id) {
    const rt = getModelRuntime();
    if (!rt || !id) return undefined;
    const all = rt.getModels?.() ?? [];
    return all.find((m) => modelId(m) === id) ?? all.find((m) => m.id === id) ?? undefined;
  }

  function sweep() {
    if (runs.size <= KEEP_RUNS) return;
    const done = [...runs.values()].filter((r) => r.status !== "running").sort((a, b) => a.startedAt - b.startedAt);
    for (const r of done.slice(0, runs.size - KEEP_RUNS)) runs.delete(r.runId);
  }

  function finalText(session) {
    const msgs = session?.messages ?? [];
    for (let i = msgs.length - 1; i >= 0; i--) {
      const m = msgs[i];
      if (m?.role !== "assistant") continue;
      const t = extractText(m.content).trim();
      if (t) return t;
    }
    return "";
  }

  // worktree 计数收敛(runChild 退出路径统一走,finally 保证不泄漏):count--;
  // 归零时删槽位,且终态 completed 才 fire-and-forget 自动定名(不 await、异常吞:
  // 定名失败静默保留 tmp 名,绝不影响子代理收尾)
  function finishWtRun(worktree, run) {
    if (!worktree) return;
    const slot = wtRuns.get(worktree.path);
    if (!slot) return;
    slot.count -= 1;
    if (slot.count > 0) return;
    wtRuns.delete(worktree.path);
    if (run.status === "completed" && typeof worktrees?.maybeAutoRename === "function") {
      Promise.resolve(worktrees.maybeAutoRename(worktree, slot.hint)).catch(() => {});
    }
  }

  async function runChild({ meta, task, cwd, worktree = null, parentModel, parentThinking, signal, runId, callId, sessionId, broadcast }) {
    const startedAt = Date.now();
    const run = {
      runId, callId: callId ?? null, sessionId, agent: meta.name, task, status: "running",
      cwd, worktree: worktree ? { name: worktree.name, path: worktree.path, branch: worktree.branch } : null,
      steps: 0, elapsedMs: 0, startedAt, curTool: "", curTitle: "", lastText: "",
      result: "", error: "", events: [], notes: [], steerAnswerDue: false, steeringQueue: createSteerLedger(), session: null,
    };
    runs.set(runId, run);
    // 共享同树的并行子代理计数:入口 count++,首个 task 记为定名 hint(归零才改,中途不改名)
    if (worktree) {
      const slot = wtRuns.get(worktree.path);
      if (slot) slot.count += 1;
      else wtRuns.set(worktree.path, { count: 1, hint: task });
    }
    const argsById = new Map(); // toolCallId -> start 事件的 args(end 事件没有,记 preview 时补回)
    let settledAborted = false;
    let lastSent = 0;
    const sendUpdate = (force = false) => {
      const now = Date.now();
      if (!force && now - lastSent < UPDATE_MS) return;
      lastSent = now;
      // update/end 与 begin 一样带 agent/task:重连后快照重建的工具行不重放 child_begin,
      // 客户端要靠这些帧补挂/回填运行记录(否则出现空名字空任务的记录)
      broadcast({
        t: "child_update", runId, callId: run.callId, steps: run.steps, curTool: run.curTool,
        steers: run.notes.length, agent: run.agent, task: cap(run.task, 2_000),
        ...(run.lastText ? { lastText: run.lastText.slice(-120) } : {}),
        ...(run.worktree ? { worktree: run.worktree } : {}),
      });
    };
    run.ping = () => sendUpdate(true); // 插话后绕过节流立即推;steerRun 经 run.ping 调用
    try {
      const opts = {
        cwd,
        modelRuntime: getModelRuntime() || undefined,
        sessionManager: SessionManager.inMemory(cwd),
        tools: meta.tools,
      };
      const model = meta.model ? resolveModel(meta.model) : parentModel;
      if (model) opts.model = model;
      const thinking = meta.thinking || parentThinking || undefined;
      if (thinking) opts.thinkingLevel = thinking;
      // 子会话资源环境:不装扩展/模板/主题/上下文文件;信任随父会话(父已做过信任决策,子不再问)
      const { settingsManager, resourceLoader } = makeResourceEnv(cwd, {
        noExtensions: true, noPromptTemplates: true, noThemes: true, noContextFiles: true,
      });
      opts.settingsManager = settingsManager;
      opts.resourceLoader = resourceLoader;
      await resourceLoader.reload();
      ({ session: run.session } = await createAgentSession(opts));
      const child = run.session;
      child.subscribe((event) => {
        if (event.type === "tool_execution_start") {
          argsById.set(event.toolCallId, event.args);
          run.curTool = event.toolName || "";
          run.curTitle = toolTitle({ name: event.toolName, arguments: event.args });
          sendUpdate();
        } else if (event.type === "tool_execution_end") {
          run.steps += 1;
          const args = argsById.get(event.toolCallId); // 先取再删,不让 Map 越攒越大
          argsById.delete(event.toolCallId);
          if (run.events.length < MAX_EVENTS)
            run.events.push(toolEvent({
              name: event.toolName, args,
              result: event.result, isError: event.isError, durationMs: event.durationMs,
            }));
          run.curTool = "";
          run.curTitle = "";
          sendUpdate();
        } else if (event.type === "message_end" && event.message?.role === "assistant") {
          const { text, thinking } = assistantParts(event.message);
          if (thinking && run.events.length < MAX_EVENTS) run.events.push({ kind: "think", text: cap(thinking) });
          if (text) {
            applyReply(run, text);
            sendUpdate();
          }
        } else if (event.type === "message_end" && event.message?.role === "user") {
          // 首轮 prompt / ask_user 应答等非插话 user 消息也会走到这里:只认与队首入队插话文本
          // 一致的(steer 真正交付时 SDK 才回发这条 message_end),置位由 applyReply 消费——
          // 下一条 assistant 正文带 steer:true,再往后不带;不匹配一律不置位
          steerDelivered(run, event.message);
        } else if (event.type === "agent_settled") {
          settledAborted = event.aborted === true;
        }
      });
      const onAbort = () => {
        try {
          child.clearQueue();
          child.abort();
        } catch (err) {
          // clearQueue/abort 失败=中止没送达,子代理继续跑完而用户以为已停
          console.warn("子代理中止失败:", err?.message ?? err);
        }
      };
      if (signal) {
        if (signal.aborted) onAbort();
        else signal.addEventListener("abort", onAbort, { once: true });
      }
      await child.prompt(task, {});
    } catch (err) {
      run.error = String(err?.message || err);
    }
    try {
      run.status = signal?.aborted || settledAborted ? "aborted" : run.error ? "failed" : "completed";
      run.result = cap(finalText(run.session) || "", 20_000);
      run.elapsedMs = Date.now() - startedAt;
      sendUpdate(true);
      broadcast({ t: "child_end", runId, callId: run.callId, status: run.status, steps: run.steps, elapsedMs: run.elapsedMs, agent: run.agent, task: cap(run.task, 2_000) });
      try {
        await run.session?.dispose();
      } catch (err) {
        // dispose 失败=子会话资源泄漏;轨迹/终稿已落,只补记日志
        console.warn("子会话 dispose 失败:", err?.message ?? err);
      }
      run.session = null; // 释放子会话;轨迹/终稿已在 events/result
      run.steeringQueue.clear(); // 收尾/中止后队列作废,残留文本不再被后续 user 消息误匹配
    } finally {
      finishWtRun(worktree, run); // 所有退出路径都要收敛计数(含 broadcast 报错这类中途抛出)
    }
    sweep();
    return run;
  }

  function makeExtension({ broadcast, getSessionId }) {
    return {
      name: "pibuddy-subagent",
      factory: (pi) => {
        pi.registerTool({
          name: "subagent",
          label: "Subagent",
          description:
            "Delegate a focused subtask to a named subagent. Subagents are defined as markdown files (frontmatter with name/description/tools/model) and run as isolated read-only-capable sessions; only their final answer comes back. Call with `agent` + `task` for one, or `tasks` to run several in parallel (max 8, 4 at a time). Call with NO parameters to list the available subagents. The task must be fully self-contained: subagents share the filesystem and project but not your conversation context.",
          promptSnippet: "subagent: delegate self-contained subtasks to named subagents from agents/*.md",
          promptGuidelines: [
            "subagent tasks must be self-contained: restate the goal, relevant paths, and what to return — the subagent cannot see your conversation. Prefer one focused subagent per concern; use `tasks` only when the pieces are independent (they run in parallel).",
            "Do not call subagent with no parameters more than once: the roster does not change mid-session. If the wanted subagent is missing, do the work yourself instead of retrying.",
          ],
          parameters: Type.Object({
            agent: Type.Optional(Type.String({ minLength: 1, description: "Subagent name (from agents/*.md frontmatter). Required in single mode." })),
            task: Type.Optional(Type.String({ minLength: 1, maxLength: 20_000, description: "Self-contained instructions for the subagent. Required in single mode." })),
            tasks: Type.Optional(
              Type.Array(
                Type.Object({ agent: Type.String(), task: Type.String() }, { required: ["agent", "task"] }),
                { maxItems: MAX_PARALLEL, description: `Run several subagents in parallel (max ${MAX_PARALLEL}, ${MAX_CONCURRENCY} at a time).` },
              ),
            ),
            worktree: Type.Optional(Type.Boolean({ description: "在新建的独立 git worktree 里运行本子代理（并行 tasks 时每个任务各自一个 worktree）。需要父会话 cwd 是 git 仓库。" })),
          }),
          executionMode: "sequential", // 一次一个调用:并行任务走 tasks 参数,由服务端限流
          async execute(toolCallId, params, signal, onUpdate, ctx) {
            const cwd = ctx.cwd;
            const jobs = params.tasks?.length
              ? params.tasks.map((t) => ({ agent: String(t.agent ?? "").trim(), task: String(t.task ?? "").trim() }))
              : [{ agent: String(params.agent ?? "").trim(), task: String(params.task ?? "").trim() }];
            // 无参调用 = 名册查询:不报错,直接回可用列表
            if (!jobs[0].agent && !jobs[0].task) {
              const roster = listAgents(cwd);
              if (!roster.length) return { content: [{ type: "text", text: "当前没有可用的子代理（未找到 agents/*.md 定义）。" }] };
              return {
                content: [{
                  type: "text",
                  text: roster.map((a) => `- ${a.name}${a.description ? `：${a.description}` : ""}`).join("\n"),
                }],
              };
            }
            if (jobs.length > MAX_PARALLEL) return { content: [{ type: "text", text: `subagent: tasks 最多 ${MAX_PARALLEL} 个。` }] };
            for (const j of jobs) {
              if (!j.agent || !j.task) return { content: [{ type: "text", text: "subagent: agent 与 task 都必填（并行模式在 tasks 里逐项给出）。" }] };
            }
            const roster = listAgents(cwd);
            const byName = new Map(roster.map((a) => [a.name, a]));
            const missing = jobs.filter((j) => !byName.has(j.agent));
            if (missing.length) {
              const names = roster.map((a) => a.name).join(", ") || "（无）";
              return { content: [{ type: "text", text: `找不到子代理：${missing.map((m) => m.agent).join(", ")}。可用：${names}。` }] };
            }
            const results = new Array(jobs.length);
            let next = 0;
            // worktree 派工开关:只看显式 worktree===true;worktrees 未注入时 planWorktree 回错误文本
            // (fail-loud:静默降级到父 cwd 会让 agent 以为已隔离,实际与父会话同目录)
            const enabled = params.worktree === true;
            await Promise.all(
              Array.from({ length: Math.min(MAX_CONCURRENCY, jobs.length) }, async () => {
                while (next < jobs.length) {
                  const i = next++;
                  const meta = byName.get(jobs[i].agent);
                  const runId = globalThis.crypto?.randomUUID?.() ?? `${Date.now()}-${i}-${Math.random().toString(36).slice(2)}`;
                  // 预检:父已中止时排队任务不再建子会话/广播(否则空转构建 + UI 闪出幽灵胶囊)
                  if (signal?.aborted) {
                    results[i] = { runId, agent: meta.name, task: jobs[i].task, status: "aborted", steps: 0, elapsedMs: 0, result: "", events: [], cwd, worktree: null, notes: [] };
                    continue;
                  }
                  // 预备态:planWorktree 可能耗时数秒,先登记 stub 并广播 child_begin(preparing),
                  // 客户端立即有子代理行可显;worktree 字段留空,由 runChild 前的首帧 child_update 补齐
                  const startedAt = Date.now();
                  const stub = {
                    runId, callId: toolCallId, sessionId: getSessionId?.() ?? "", agent: meta.name, task: jobs[i].task,
                    status: "preparing", cwd, worktree: null, steps: 0, elapsedMs: 0, startedAt,
                    curTool: "", curTitle: "", lastText: "", result: "", error: "", events: [], notes: [],
                    steerAnswerDue: false, steeringQueue: createSteerLedger(), session: null,
                  };
                  runs.set(runId, stub);
                  broadcast({ t: "child_begin", callId: toolCallId, runId, agent: meta.name, task: cap(jobs[i].task, 2_000), phase: "preparing" });
                  // worktree 逐 job 规划:失败的只废该 job(伪 failed 记录回错误文本),不影响其余并行 job
                  const plan = await planWorktree({ worktrees, enabled, task: jobs[i].task, cwd });
                  if (plan.error) {
                    const elapsedMs = Date.now() - startedAt;
                    Object.assign(stub, { status: "failed", error: plan.error, elapsedMs });
                    broadcast({ t: "child_end", runId, callId: toolCallId, status: "failed", steps: 0, elapsedMs, agent: meta.name, task: cap(jobs[i].task, 2_000) });
                    results[i] = { runId, agent: meta.name, task: jobs[i].task, status: "failed", error: plan.error, steps: 0, elapsedMs, result: "", events: [], notes: [], cwd, worktree: null };
                    continue;
                  }
                  // top 仅供自动定名(maybeAutoRename 免 resolveTop)随 runChild 走;
                  // 广播帧仍投影 name/path/branch(客户端形状不变,勿泄漏仓库绝对路径)
                  const wtInfo = plan.wt ? { name: plan.wt.name, path: plan.wt.path, branch: plan.wt.branch, top: plan.wt.top } : null;
                  // 强制一帧 update:客户端 preparing→running,并在此拿到 worktree(begin 不带)
                  broadcast({
                    t: "child_update", runId, callId: toolCallId, steps: 0, curTool: "", steers: 0,
                    agent: meta.name, task: cap(jobs[i].task, 2_000),
                    ...(wtInfo ? { worktree: { name: wtInfo.name, path: wtInfo.path, branch: wtInfo.branch } } : {}),
                  });
                  results[i] = await runChild({
                    meta, task: jobs[i].task, cwd: plan.childCwd, worktree: wtInfo,
                    parentModel: ctx.model, parentThinking: ctx.thinkingLevel,
                    signal, runId, callId: toolCallId, sessionId: getSessionId?.() ?? "", broadcast,
                  });
                }
              }),
            );
            return { content: [{ type: "text", text: parentText(results) }], details: { pibuddy: { runs: results.map(liteRun) } } };
          },
        });
        // 失败/被中止的子代理在父会话里标红(toolResult.isError),轨迹与终稿不受影响。
        // SDK 钩子约定:事件字段是 event.details(无 .result),且浅拷贝传入——必须用返回值
        // { isError: true } 修改,原地赋值不生效
        try {
          pi.on?.("tool_result", (event) => {
            const rs = event?.details?.pibuddy?.runs;
            if (Array.isArray(rs) && rs.some((r) => r.status !== "completed")) return { isError: true };
          });
        } catch (err) {
          // 注册失败=失败轮不再标红(toolResult.isError),用户看不出异常
          console.warn("subagent tool_result 钩子注册失败:", err?.message ?? err);
        }
      },
    };
  }

  function liteRun(r) {
    return {
      runId: r.runId, agent: r.agent, task: r.task, status: r.status,
      steps: r.steps, elapsedMs: r.elapsedMs, result: r.result, events: r.events, notes: r.notes,
      // 失败记录才有值,其余恒空串(详情页错误占位直接读它)
      error: r.error ?? "",
      cwd: r.cwd,
      worktree: r.worktree ?? null,
    };
  }

  function findRun(sessionId, runId) {
    const r = runs.get(String(runId));
    return r && r.sessionId === sessionId ? r : null;
  }

  // 运行中插话(steer 语义):先入账本(push 生成 id 并包框架),再送子会话队列(当前工具结束、
  // 下一次模型调用前交付);成功后立即落轨迹行并广播;不动父会话队列。返回 {ok,code?,error?,queued?}
  async function steerRun(sessionId, runId, text) {
    const r = findRun(sessionId, runId);
    if (!r) return { ok: false, code: 404 };
    if (r.status !== "running" || !r.session) return { ok: false, code: 409 };
    const framed = r.steeringQueue.push(text); // 先入账本:送达按 frame 里的 id 判定,入队/送达间隙不影响
    try {
      await r.session.steer(framed);
    } catch (err) {
      r.steeringQueue.dropLast(framed); // steer 抛错 framed 永不交付,留在队首会死挡后续插话的比对
      return { ok: false, code: 400, error: String(err?.message || err) };
    }
    // steer 的 await 期间 run 可能收尾(session 置 null、status 离开 running),回来再守一次:收尾的不记插话;
    // 若 message_end 已先行把 framed 交付掉,dropLast 发现末位不是它,无副作用
    if (!r.session || r.status !== "running") {
      r.steeringQueue.dropLast(framed);
      return { ok: false, code: 409 };
    }
    r.notes.push(text); // 原文(不带框架),父摘要按它裁剪
    // 轨迹行立即落,不等 SDK 的 user message_end(那条是带框架的文本,不适合直接展示)
    if (r.events.length < MAX_EVENTS) r.events.push({ kind: "user", text: cap(text, STEER_CAP) });
    r.ping?.();
    return { ok: true, queued: r.session.pendingMessageCount };
  }

  return {
    makeExtension,
    // 路由/卸载用:live 查找、插话与中止
    findRun,
    // 终稿汇总统一走模块作用域 parentText(带 notes 插话摘要);导出供测试断言 runtime 内无同名遮蔽
    parentText,
    runSnapshot(r) {
      return {
        runId: r.runId, agent: r.agent, task: r.task, status: r.status,
        steps: r.steps,
        elapsedMs: r.status === "running" ? Date.now() - r.startedAt : r.elapsedMs,
        curTool: r.curTool, curTitle: r.curTitle,
        result: r.result, events: r.events,
        // 失败记录才有值,其余恒空串(详情页错误占位直接读它)
        error: r.error ?? "",
        notes: r.notes, pending: r.session?.pendingMessageCount ?? 0,
        // 重连后详情快照也带分支标识(与历史 findHistoricalRun 回传的 jsonl 原始记录一致)
        worktree: r.worktree ?? null,
      };
    },
    steerRun,
    // worktree 移除的占用检查:该路径上有进行中 worker → true(委托模块级纯函数,runs Map 闭包内)
    isPathBusy(p) {
      return isPathBusy(runs, p);
    },
    abortRun(sessionId, runId) {
      const r = findRun(sessionId, runId);
      if (!r || r.status !== "running" || !r.session) return false;
      try {
        r.session.clearQueue();
        r.session.abort();
      } catch (err) {
        // 中止没送达:子代理继续跑,而用户以为已停
        console.warn("子代理中止失败:", err?.message ?? err);
      }
      return true;
    },
    // 统一卸载/父会话中止时:该会话所有在跑子代理一并中止(工具 Promise 随 prompt 解析返回)
    abortBySession(sessionId) {
      for (const r of runs.values()) {
        if (r.sessionId === sessionId && r.status === "running" && r.session) {
          try {
            r.session.clearQueue();
            r.session.abort();
          } catch (err) {
            // 父会话卸载连带中止失败:子代理脱管继续跑,记日志
            console.warn("子代理中止失败:", err?.message ?? err);
          }
        }
      }
    },
  };
}

// 历史重建:从父会话消息里找带此 runId 的 toolResult details
export function findHistoricalRun(messages, runId) {
  for (const m of messages) {
    if (m?.role !== "toolResult") continue;
    const rs = m.details?.pibuddy?.runs;
    if (Array.isArray(rs)) {
      const hit = rs.find((r) => r.runId === runId);
      if (hit) return hit;
    }
  }
  return null;
}
