// sessions.mjs — 会话核心:live 表 / 打开会话 / SSE 广播 / TTL 回收 / 统一卸载
// 纯会话域,不含 HTTP 路由;modelRuntime 由组装根经 getModelRuntime() 注入(惰性);
// 跨域回调经 hooks 注入(onSessionCreated/onSettled),避免 core↔workspaces/scripts 循环依赖。
import fs from "node:fs";
import {
  createAgentSession,
  SessionManager,
  getAgentDir,
  createCodemodeExtension,
  createToolSearchExtension,
  createMcpExtension,
} from "@earendil-works/pi-coding-agent";
import { createCmdLock, createInflight, createTtlCache } from "./concurrency.mjs";
import { createSimplifyCache, simplifyMessage, extractText, toolPreview, toolTitle, compactSummary, lastAssistantAnswer } from "./messages.mjs";
import { createSteerLedger, steerIdOf } from "./steer_delivery.mjs";
import { makeUiContext, settleAllPendingUi, makeAskUserExtension } from "./ask_user.mjs";
import { closeClients, broadcastSeq } from "./http.mjs";
import { makeAutoName } from "./naming.mjs";
import { makeResourceEnv } from "./resource_env.mjs";

// 插话交付判定:message_end(role user) 对首轮 prompt 等非插话 user 消息也会发,只认 frame 里的
// 插话 id 与账本队首一致的。入队时 createSteerLedger.push 已生成 id 并嵌进 frame(steer_delivery.mjs),
// SDK 落盘与回传的都是 framed 全文,id 行随之原样回来。命中:账本 shift + 返回原文,m.steer/m.text=raw
// (随 user 广播下发,回显给客户端的是发出时原文)+ steers 账本 + jsonl 落 pibuddy:steer custom 条目
// 存 { id, text: raw }(此刻 SDK 刚写完 user 消息条目——那条存的是 framed 全文,重载历史时
// simplifiedMessages 按 id 回标);不命中一律不动队列不落盘
export function deliverSteer(entry, message, m) {
  const id = steerIdOf(extractText(message?.content));
  const raw = entry.steeringQueue?.deliver(message);
  if (raw == null) return false;
  m.steer = true;
  m.text = raw;
  (entry.steers ??= []).push({ id, text: raw });
  try {
    entry.sm?.appendCustomEntry?.("pibuddy:steer", { id, text: raw });
  } catch (e) {
    // 写 jsonl 失败=这条插话没进轨迹,重载后少一条,用户不知情
    console.warn("插话落盘失败:", e?.message ?? e);
  }
  return true;
}

// provider 可能是字符串或 {id} 对象:统一折成 "provider/id" 全局模型 id(chatModels 与会话 model GET/POST 共用)
export function modelId(m) {
  return (typeof m.provider === "string" ? m.provider : m.provider?.id ?? "") + "/" + m.id;
}

export function createSessionCore({ config, getModelRuntime, hooks = {}, subagents }) {
  const { defaultCwd, tempCwd, idleTtlMs, sweepIntervalMs } = config;

  // id -> { s: AgentSession, clients: Set<ServerResponse>, cwd, naming, seq, used, askBridge }
  const live = new Map();
  const cmdLock = createCmdLock(); // 会话级命令串行:发送/中止/撤回排队按到达顺序互斥执行,防交错
  const openInflight = createInflight(); // 同一文件的 openSession 在途去重:并发重连/懒创建只建一次

  const gClients = new Set();

  function gSend(obj) {
    const line = `data: ${JSON.stringify(obj)}\n\n`;
    // per-client try/catch:一个死连接的 write 报错不能中断后面所有客户端的投递;
    // 失败即摘除(与 openSse onDetach 同步),不做 destroy(与 broadcastSeq 保持一致)
    for (const res of gClients) {
      try {
        res.write(line);
      } catch {
        gClients.delete(res);
      }
    }
  }

  // 插话历史账本:sm 拿不到/异常时按无插话处理。custom 条目在 branch 上按交付顺序排列,与 user
  // 消息条目交错;新条目存 { id, text },旧会话条目只有 text——回标时带 id 的按 id 认,无 id 的按文本顺序
  function loadSteerTexts(entry) {
    try {
      const items = [];
      for (const e of entry.sm?.getBranch?.() ?? []) {
        if (e?.type !== "custom" || e.customType !== "pibuddy:steer") continue;
        const d = e.data;
        if (typeof d?.text !== "string") continue;
        items.push(typeof d.id === "string" && d.id ? { id: d.id, text: d.text } : { text: d.text });
      }
      return items;
    } catch {
      return [];
    }
  }

  function simplifiedMessages(entry) {
    entry._simplify ||= createSimplifyCache();
    const out = entry._simplify(entry.s.messages);
    const ledger = (entry.steers ??= loadSteerTexts(entry));
    const legacy = ledger.filter((it) => !it.id); // 旧会话条目(无 id):只参与文本顺序回标
    let k = 0;
    for (const m of out) {
      if (m?.role !== "user") continue;
      const id = steerIdOf(m.text);
      if (id) {
        const hit = ledger.find((it) => it.id === id);
        if (hit) {
          m.steer = true;
          m.text = hit.text; // 剥壳写回缓存对象:下次调用 steerIdOf 认不出 marker,标记已持久,幂等
        }
        continue; // 有 id 但账本对不上(已 clear/异常):不回标也不吃游标
      }
      // 旧会话兼容:账本与消息都是原文,按文本顺序对齐(同一文本多次插话按序消费);不命中不动 k
      if (legacy[k]?.text === m.text) {
        m.steer = true;
        k++;
      }
    }
    return out;
  }


  // 模型列表缓存 60s:加 key/改模型配置后最多一分钟生效,不用重启服务
  const modelCache = createTtlCache(60_000);

  async function chatModels() {
    if (!getModelRuntime()) return [];
    return modelCache.get("models", async () => {
      const avail = await getModelRuntime().getAvailableOfType("chat").catch(() => []);
      return avail.map((m) => ({
        id: modelId(m),
        name: m.name,
        provider: typeof m.provider === "string" ? m.provider : m.provider?.id ?? "",
        cw: m.contextWindow,
      }));
    });
  }

  function broadcast(id, obj) {
    const entry = live.get(id);
    if (entry) broadcastSeq(entry, obj); // seq 门:客户端以 lastSeq 丢快照已含的旧事件
  }

  function touch(entry) {
    entry.used = Date.now(); // TTL 回收计时点:读写会话都续命
  }

  // ---------- 会话自动命名 ----------
  // 实现收进 naming.mjs;此处建同名注入实例(modelRuntime 惰性取)
  const autoName = makeAutoName({ getModelRuntime });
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
    const workdir = cwd || defaultCwd;
    // /tmp 重启即清空:临时工作目录按需重建(只建这一处,不为客户端传入的任意 cwd 建目录)
    if (workdir === tempCwd) await fs.promises.mkdir(workdir, { recursive: true });
    const opts = { cwd: workdir, modelRuntime: (getModelRuntime() || undefined) };
    const sm = path ? SessionManager.open(path) : SessionManager.create(workdir);
    opts.sessionManager = sm;
    // 项目信任与终端 pi 同口径(resource_env.mjs 统一构造):未信任的项目不加载它的 packages/扩展/MCP 配置;
    // 之后用户信任了,技能同步时会把这份 settingsManager 翻成已信任再 reload。
    // MCP:SDK 默认不带 MCP/codemode/tool_search 扩展,这里装配后读 ~/.pi/agent/mcp.json。
    // 每会话独立 loader+实例:MCP 扩展内部状态是会话级的,共享实例会互踩;代价是每个在内存会话各持一套连接
    const { settingsManager, resourceLoader } = makeResourceEnv(workdir, {
      extensionFactories: [
        makeAskUserExtension(),
        createCodemodeExtension({ mode: "on" }),
        createToolSearchExtension(),
        createMcpExtension(),
        // 子代理工具:subagents 由组装根注入(null = 未启用);sessionId 惰性取(此处 id 未初始化),
        // 子会话独立建,不进 live 表
        ...(subagents ? [subagents.makeExtension({ broadcast: (o) => broadcast(id, o), getSessionId: () => id })] : []),
      ],
    });
    opts.resourceLoader = resourceLoader;
    await resourceLoader.reload();

    const { session } = await createAgentSession(opts);
    const id = session.sessionId;
    // runStartedAt/tool/toolActive/curText/lastAnswer 只喂 /api/status(桌面小组件实时进度与完成摘要):
    // 本轮起点在 runPrompt 记;toolActive 按工具调用/返回计数,全部返回后清空(此时模型在思考)
    const entry = {
      s: session, sm, settingsManager, clients: new Set(), cwd: workdir,
      naming: false, prompting: false, settledAt: 0, lastAborted: false, seq: 0, used: Date.now(),
      runStartedAt: 0, tool: null, toolActive: 0,
      curText: "", lastAnswer: lastAssistantAnswer(session.messages),
    };
    // mode:"rpc" 必须显式声明,否则 hasUI=false,ask_user 会被静默吞掉(默认 print 模式的坑);
    // uiContext 把工具里的 ctx.ui.select 接到 SSE 决策卡,空 {} 则 MCP 的 select 也会无声消失
    await session.bindExtensions({ uiContext: makeUiContext(entry, id, { broadcast, gSend }), mode: "rpc" }); // 触发 session_start,后台连接 MCP 服务器(首个 prompt 最多等 10s 直连工具)
    live.set(id, entry);
    hooks.onSessionCreated?.(); // 新会话文件落盘:工作区派生缓存失效

    session.subscribe((event) => {
      if (event.type === "message_update") {
        const e = event.assistantMessageEvent;
        if (e?.type === "text_delta") {
          if (e.delta) entry.curText = (entry.curText + e.delta).slice(-400);
          broadcast(id, { t: "delta", text: e.delta });
        } else if (e?.type === "thinking_delta" && e.delta) broadcast(id, { t: "thinking", text: e.delta });
        else if (e?.type === "toolcall_end") {
          const tc = e.toolCall || {};
          entry.toolActive += 1;
          entry.tool = { title: toolTitle(tc), name: tc.name || "", at: Date.now() };
          broadcast(id, { t: "tool_begin", id: tc.id, name: tc.name || "", title: toolTitle(tc), preview: toolPreview(tc) });
        }
      } else if (event.type === "message_end") {
        const m = event.message ? simplifyMessage(event.message) : null;
        if (m?.role === "assistant") {
          const sum = compactSummary(m.text);
          if (sum) entry.lastAnswer = sum;
          entry.curText = "";
          broadcast(id, {
            t: "assistant",
            message: m,
            usage: m.usage ? { input: m.usage.input, cacheRead: m.usage.cacheRead, cacheWrite: m.usage.cacheWrite, output: m.usage.output } : undefined,
          });
        } else if (m?.role === "toolResult") {
          broadcast(id, { t: "toolResult", message: m });
          entry.toolActive = Math.max(0, entry.toolActive - 1);
          if (entry.toolActive === 0) entry.tool = null;
        }
        else if (m?.role === "user") {
          // 用户消息回显:SDK 落盘的最终文本(/skill: 已展开成 <skill> 块),客户端据此把
          // 发出时落的原文气泡对齐成与重载后一致(发出即见 skill 折叠)
          deliverSteer(entry, event.message, m);
          broadcast(id, { t: "user", message: m });
        }
      } else if (event.type === "thinking_level_changed") {
        broadcast(id, { t: "think_level", level: event.level, levels: session.getAvailableThinkingLevels() });
      } else if (event.type === "queue_update") {
        // n=followUp 队列长度:客户端按它把最早"排队中"的气泡转为运行(旧客户端兼容,语义不变);
        // s=steering 队列长度(待送达插话数),插话在 SDK 真正交付(message_start role user)后
        // SDK 会再发一次 queue_update,这里随之归 0
        broadcast(id, { t: "queue", n: event.followUp?.length ?? 0, s: event.steering?.length ?? 0 });
      } else if (event.type === "agent_settled") {
        // 收尾凭据:落盘到 jsonl 尾部(custom 行),客户端冷启动拿列表里的 settledAt 对比本地 seen
        // 账本,补出「App 关着时完成的任务」;aborted 随行记录中止状态
        const settled = { aborted: event.aborted === true, at: Date.now() };
        entry.prompting = false;
        entry.settledAt = settled.at;
        entry.lastAborted = settled.aborted;
        entry.steeringQueue?.clear(); // 轮次结束:未送达的插话不会再交付,账本作废防跨轮误标
        entry.runStartedAt = 0; // 中止时工具可能不返回:计数在这里兜底清零
        entry.toolActive = 0;
        entry.tool = null;
        if (!entry.lastAnswer && entry.curText) entry.lastAnswer = compactSummary(entry.curText);
        entry.curText = "";
        // 会话流的 done 也带 at/aborted:正在看这个会话的客户端据此推进 seen(与标记行同源),
        // 否则切走后的下一次扫描会把亲眼看着跑完的会话再报成未读;旧客户端忽略多余字段
        broadcast(id, { t: "done", ...settled });
        try {
          entry.sm?.appendCustomEntry?.("pibuddy:settled", settled);
        } catch (e) {
          // settled 标记落盘失败:轨迹少这条,重载后该轮收尾状态丢失(当下客户端已收到 done 广播)
          console.warn("settled 标记落盘失败:", e?.message ?? e);
        }
        // 全局通道:让不在看这个会话的客户端也知道;带 cwd/name 免客户端反查(打开中/已回收的会话拿不到名字),
        // path 供客户端站内通知回跳(服务器重启后旧 id 失效,path 是可靠凭据),
        // aborted 供客户端把被中止的轮次标为「已中止」(旧客户端忽略);at 与标记行同一时钟,推进客户端 seen 账本
        gSend({ t: "task_done", id, cwd: entry.cwd, name: entry.sm?.getSessionName?.() || "", path: entry.s.sessionFile, ...settled });
        hooks.onSettled?.(entry, id); // 会话收尾钩子(如延迟补刷 dirty skills)
        autoName(entry, id).catch(() => {}); // 异步命名,失败不影响主流程
      }
    });

    return { id, cwd: workdir, sessionFile: session.sessionFile, running: false };
  }

  // openSession 在途去重:同一文件并发重开/同 cwd 并发懒创建只建一次,后来者共享同一结果
  // (原实现两次并发 POST 可双开会话:第二个 id 抢走客户端的 sessionId,第一个变孤儿且 abort 打不到它)
  function openSession({ cwd, path }) {
    return openInflight.run(path ? `p:${path}` : `c:${cwd || defaultCwd}`, () => openSessionUncached({ cwd, path }));
  }

  async function runPrompt(id, text, steer = false) {
    const entry = live.get(id);
    if (!entry) throw new Error("session not loaded");
    touch(entry);
    entry.prompting = true; // 同步标记运行态:消除 prompt() 异步拉起前 /api/status 瞬时读到 running=0 的竞态
    if (!entry.s.isStreaming) {
      // 空闲时发起才算新一轮;忙时追加的 followUp/steer 不重置起点和当前轮摘要
      entry.runStartedAt = Date.now();
      entry.curText = "";
      entry.lastAnswer = "";
    }
    broadcast(id, { t: "busy", v: true }); // 轮次真开始:不依赖 hello 时序,客户端终止键靠它
    const mode = steer && entry.s.isStreaming ? "steer" : "followUp"; // 空闲时插话降级为普通发送
    // 待交付插话账本:入队时 push 生成 id 并包框架、返回 framed——SDK 收到、落盘的都是 framed 全文,
    // 交付时按 frame 里的 id 与队首比对;回显与落盘的原文由账本给出。只在真以 steer 模式入队时记
    const q = mode === "steer" ? (entry.steeringQueue ||= createSteerLedger()) : entry.steeringQueue;
    const framed = mode === "steer" ? q.push(text) : text;
    try {
      await entry.s.prompt(framed, { streamingBehavior: mode }); // 忙时排队/插话,当前轮结束后接着跑
    } catch (err) {
      entry.prompting = false;
      // prompt 抛错(如 compaction 进行中)时 framed 永不交付,留在队首会死挡后续插话的比对:仍居末位则摘除
      if (mode === "steer") q.dropLast(framed);
      broadcast(id, { t: "error", message: String(err?.message || err) });
    }
    // "done" is emitted by agent_settled

  }

  // ---------- 统一卸载 / 回收 ----------
  // settle → 断流 → dispose → 摘表,四步一处。swallowDispose=false 时 dispose 抛错向上传
  // (DELETE 语义:出错 500 且不摘表);true 吞掉继续(后台回收不能被单个坏会话的 dispose 失败打断)
  async function unloadEntry(id, entry, { swallowDispose = true } = {}) {
    subagents?.abortBySession(id); // 在跑的子代理随父会话一起中止(工具 Promise 随 prompt 解析收尾)
    settleAllPendingUi(entry); // 先解决未决决策卡,别让工具 Promise 吊死
    closeClients(entry); // 先断流再 dispose:其他端立刻走重连阶梯,而非对着僵尸连接假在线
    try {
      await entry.s.dispose();
    } catch (e) {
      if (!swallowDispose) throw e;
    }
    live.delete(id);
  }

  function startSweeper() {
    const t = setInterval(() => {
      const now = Date.now();
      for (const [id, e] of live) {
        // 有待答决策卡的会话不回收:用户可能挂着问题离开半天,卡没了 AI 就永远等不到答案
        if (e.s.isStreaming || e.askBridge?.pending.size || now - (e.used || 0) < idleTtlMs) continue;
        unloadEntry(id, e); // 不 await:回收在后台完成,错不吞在定时器里就成未捕获异常
      }
    }, sweepIntervalMs);
    t.unref?.();
    return t;
  }

  // 进程退出前:解决未决决策卡 + dispose(工具 Promise 不悬挂到进程死)
  function settleAndDisposeAll() {
    for (const [, e] of live) {
      settleAllPendingUi(e);
      e.s.dispose();
    }
  }

  return {
    live, cmdLock, gClients,
    gSend, broadcast, touch, simplifiedMessages, chatModels,
    open: openSession, runPrompt, unloadEntry, startSweeper, settleAndDisposeAll,
    subagents, // 透传给 session_routes 的 /children 路由;不透传则详情/中止接口永远 404
  };
}
