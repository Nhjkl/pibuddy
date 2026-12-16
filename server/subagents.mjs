// subagents.mjs — 子代理:subagent 工具(inline extension,同 ask_user 装配方式)+ 进程内子会话 + 运行注册表
// 只踩 SDK 稳定面:registerTool / createAgentSession / SessionManager.inMemory。
// 子会话不装任何扩展工厂(无 ask_user/codemode/MCP/子代理自身):防止递归放大与子代理里弹决策卡;
// 工具白名单取 agent frontmatter 的 tools(默认只读四件套),模型/思考等级可由 frontmatter 指定。
// 进度协议:child_begin/child_update/child_end 走父会话 SSE(update 节流 1s);
// 终稿与轨迹随父会话 toolResult 消息的 details.pibuddy 落盘(jsonl),详情路由 live 查注册表、历史查消息。
import fs from "node:fs";
import path from "node:path";
import {
  createAgentSession,
  SessionManager,
  getAgentDir,
} from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";
import { extractText, toolPreview, toolTitle } from "./messages.mjs";
import { makeResourceEnv } from "./resource_env.mjs";
import { isProjectTrusted } from "./trust.mjs";
import { modelId } from "./sessions.mjs";

const MAX_PARALLEL = 8; // 一次调用最多并行子代理数
const MAX_CONCURRENCY = 4; // 实际同时跑的上限
const RESULT_CAP = 50_000; // 回给父模型的合并文本上限
const EVENT_TEXT_CAP = 4_000; // 轨迹单行文本上限
export const EVENT_TOOL_CAP = 2_000; // 轨迹里单个工具的参数/结果文本上限(整条轨迹随父会话 toolResult details 落盘)
const MAX_EVENTS = 400; // 轨迹行数上限(子会话可能跑很久)
const UPDATE_MS = 1_000; // child_update 节流
const KEEP_RUNS = 300; // 注册表里保留的已完成 run 记录数(防长驻进程涨内存)
export const DEFAULT_TOOLS = ["read", "grep", "find", "ls"]; // frontmatter 未写 tools 时的白名单:只读研究

// ---------- 轨迹行纯函数(runChild 与测试共用) ----------
const cap = (s, n = EVENT_TEXT_CAP) => (s.length > n ? `${s.slice(0, n)}…` : s);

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
  } catch {}
  const seen = new Set(); // 已列出(source/name):跨目录同名两条都列,同目录内同名只进一份
  const liveUser = new Set(); // 已启用的用户级名:决定项目级同名是否 shadowed
  const list = [];
  for (const [dir, source] of dirs) {
    let files = [];
    try {
      files = fs.readdirSync(dir).filter((f) => f.endsWith(".md"));
    } catch {
      continue;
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

// ---------- 运行时:注册表 + 工具扩展 ----------
export function createSubagentRuntime({ getModelRuntime }) {
  const runs = new Map(); // runId -> run 记录(含运行中的 child 会话引用)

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

  async function runChild({ meta, task, cwd, parentModel, parentThinking, signal, runId, callId, sessionId, broadcast }) {
    const startedAt = Date.now();
    const run = {
      runId, callId: callId ?? null, sessionId, agent: meta.name, task, status: "running",
      steps: 0, elapsedMs: 0, startedAt, curTool: "", curTitle: "", lastText: "",
      result: "", error: "", events: [], session: null,
    };
    runs.set(runId, run);
    const argsById = new Map(); // toolCallId -> start 事件的 args(end 事件没有,记 preview 时补回)
    let settledAborted = false;
    let lastSent = 0;
    const sendUpdate = (force = false) => {
      const now = Date.now();
      if (!force && now - lastSent < UPDATE_MS) return;
      lastSent = now;
      broadcast({
        t: "child_update", runId, callId: run.callId, steps: run.steps, curTool: run.curTool,
        ...(run.lastText ? { lastText: run.lastText.slice(-120) } : {}),
      });
    };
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
            run.lastText = text;
            if (run.events.length < MAX_EVENTS) run.events.push({ kind: "reply", text: cap(text) });
            sendUpdate();
          }
        } else if (event.type === "agent_settled") {
          settledAborted = event.aborted === true;
        }
      });
      const onAbort = () => {
        try {
          child.clearQueue();
          child.abort();
        } catch {}
      };
      if (signal) {
        if (signal.aborted) onAbort();
        else signal.addEventListener("abort", onAbort, { once: true });
      }
      await child.prompt(task, {});
    } catch (err) {
      run.error = String(err?.message || err);
    }
    run.status = signal?.aborted || settledAborted ? "aborted" : run.error ? "failed" : "completed";
    run.result = cap(finalText(run.session) || "", 20_000);
    run.elapsedMs = Date.now() - startedAt;
    sendUpdate(true);
    broadcast({ t: "child_end", runId, callId: run.callId, status: run.status, steps: run.steps, elapsedMs: run.elapsedMs });
    try {
      await run.session?.dispose();
    } catch {}
    run.session = null; // 释放子会话;轨迹/终稿已在 events/result
    sweep();
    return run;
  }

  const statusZh = { completed: "完成", failed: "失败", aborted: "被中止" };

  function parentText(rs) {
    if (rs.length === 1) {
      const r = rs[0];
      if (r.status === "completed") return r.result || "子代理已完成，但没有产出文本。";
      const head = `子代理 ${r.agent} ${statusZh[r.status] || r.status}${r.error ? `：${r.error}` : ""}`;
      return r.result ? `${head}\n\n部分输出：\n${r.result}` : head;
    }
    const body = rs
      .map((r, i) => `## ${i + 1}. ${r.agent} — ${statusZh[r.status] || r.status}\n${r.result || r.error || "（无输出）"}`)
      .join("\n\n");
    return body.length > RESULT_CAP ? `${body.slice(0, RESULT_CAP)}…` : body;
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
            await Promise.all(
              Array.from({ length: Math.min(MAX_CONCURRENCY, jobs.length) }, async () => {
                while (next < jobs.length) {
                  const i = next++;
                  const meta = byName.get(jobs[i].agent);
                  const runId = globalThis.crypto?.randomUUID?.() ?? `${Date.now()}-${i}-${Math.random().toString(36).slice(2)}`;
                  // 预检:父已中止时排队任务不再建子会话/广播(否则空转构建 + UI 闪出幽灵胶囊)
                  if (signal?.aborted) {
                    results[i] = { runId, agent: meta.name, task: jobs[i].task, status: "aborted", steps: 0, elapsedMs: 0, result: "", events: [] };
                    continue;
                  }
                  broadcast({ t: "child_begin", callId: toolCallId, runId, agent: meta.name, task: cap(jobs[i].task, 2_000) });
                  results[i] = await runChild({
                    meta, task: jobs[i].task, cwd,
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
        } catch {}
      },
    };
  }

  function liteRun(r) {
    return {
      runId: r.runId, agent: r.agent, task: r.task, status: r.status,
      steps: r.steps, elapsedMs: r.elapsedMs, result: r.result, events: r.events,
    };
  }

  return {
    makeExtension,
    // 路由/卸载用:live 查找与中止
    findRun(sessionId, runId) {
      const r = runs.get(String(runId));
      return r && r.sessionId === sessionId ? r : null;
    },
    runSnapshot(r) {
      return {
        runId: r.runId, agent: r.agent, task: r.task, status: r.status,
        steps: r.steps,
        elapsedMs: r.status === "running" ? Date.now() - r.startedAt : r.elapsedMs,
        curTool: r.curTool, curTitle: r.curTitle,
        result: r.result, events: r.events,
      };
    },
    abortRun(sessionId, runId) {
      const r = findRun(sessionId, runId);
      if (!r || r.status !== "running" || !r.session) return false;
      try {
        r.session.clearQueue();
        r.session.abort();
      } catch {}
      return true;
    },
    // 统一卸载/父会话中止时:该会话所有在跑子代理一并中止(工具 Promise 随 prompt 解析返回)
    abortBySession(sessionId) {
      for (const r of runs.values()) {
        if (r.sessionId === sessionId && r.status === "running" && r.session) {
          try {
            r.session.clearQueue();
            r.session.abort();
          } catch {}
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
