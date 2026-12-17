// messages.mjs — SDK 消息 → 客户端精简结构:extractText/toolPreview/toolTitle/simplifyMessage/
// createSimplifyCache/pickToolImage;简洁模式过滤 liteAssistant/liteEvent/liteMessages;
// 插话框架 steerFrame/STEER_MARK/stripSteerFrame(主聊天与子代理共用,主聊天交付时按 framed 比对、
// 回显/落盘剥回原文)。
// 纯逻辑,零依赖;不懂 SSE、不懂会话生命周期。

export function extractText(content) {
  if (typeof content === "string") return content;
  if (!Array.isArray(content)) return "";
  return content
    .filter((c) => c.type === "text")
    .map((c) => c.text)
    .join("");
}

// ---------- 插话框架 ----------

export const STEER_MARK = "[用户中途插话 · 不是新任务]";

// 插话框架:指令 3 行在前,STEER_MARK 紧贴原文收尾。
// 指令在前:整段不以 / 开头,SDK 不会把它当扩展命令/skill 展开,交付文本与入队文本逐字一致(交付比对的前提);
// marker 紧贴原文:stripSteerFrame 取 marker 之后去掉一个前导 \n 即得原文,原文内再出现 marker 也不影响(indexOf 认首个)
// 先定义再导出:subagents.mjs 转发导出同名,裸 function 声明才能被模块依赖扫描认作本地定义
function steerFrame(text) {
  return (
    "下面是用户在你执行任务途中发来的消息。\n" +
    "若是问题:先用 2–3 句直接回答;若是指示:按指示调整做法。\n" +
    "然后在同一轮继续执行原任务——不要收尾、不要总结、不要因为这条消息结束,除非用户明确要求停止。\n" +
    STEER_MARK + "\n" + text
  );
}

// 剥插话框架还原文:非 string / 无 marker 原样返回(旧会话原文、普通首轮 prompt 从这里原样通过)
export function stripSteerFrame(text) {
  if (typeof text !== "string") return text;
  const i = text.indexOf(STEER_MARK);
  if (i < 0) return text;
  let raw = text.slice(i + STEER_MARK.length);
  if (raw.startsWith("\n")) raw = raw.slice(1);
  return raw;
}

export { steerFrame };

export function toolPreview(tc) {
  let preview = "";
  try {
    const args = tc.arguments ?? {};
    const keys = Object.keys(args);
    // 单字符串参数(command/query/path 等)直接用值,比 JSON 包裹可读;不截断,客户端代码块完整展示
    preview = keys.length === 1 && typeof args[keys[0]] === "string" ? args[keys[0]] : JSON.stringify(args);
  } catch {}
  return preview;
}

function toolCallInfo(tc) {
  return { id: tc.id, name: tc.name, preview: toolPreview(tc) };
}

// SDK 消息 → 精简 JSON(发给手机端)。纯函数;createSimplifyCache 按消息对象同一性复用它的输出。
export function simplifyMessage(msg) {
  if (msg.role === "user") return { role: "user", text: extractText(msg.content), ts: msg.timestamp };
  if (msg.role === "assistant") {
    const blocks = Array.isArray(msg.content) ? msg.content : [];
    const toolCalls = blocks.filter((c) => c.type === "toolCall").map(toolCallInfo);
    const thinking = blocks.filter((c) => c.type === "thinking").map((c) => c.thinking).join("");
    const out = {
      role: "assistant",
      text: extractText(msg.content),
      toolCalls,
      ts: msg.timestamp,
    };
    if (thinking) out.thinking = thinking;
    // 模型耗时:客户端算历史折叠条的收敛用时(timestamp 只是轮起点,末轮会被漏掉)
    if (typeof msg.durationMs === "number") out.durationMs = msg.durationMs;
    if (msg.usage) out.usage = { input: msg.usage.input, cacheRead: msg.usage.cacheRead, cacheWrite: msg.usage.cacheWrite, output: msg.usage.output };
    if (msg.stopReason && msg.stopReason !== "stop" && msg.stopReason !== "toolUse") out.stopReason = msg.stopReason;
    if (msg.errorMessage) out.errorMessage = msg.errorMessage;
    return out;
  }
  if (msg.role === "toolResult") {
    // 不截断:完整结果交给客户端代码块(行内滚动/全屏)展示
    const text = extractText(msg.content);
    const out = { role: "toolResult", toolCallId: msg.toolCallId, toolName: msg.toolName, text, isError: !!msg.isError, ts: msg.timestamp };
    // 图片只报数量,字节按需走 /api/toolimg(内联 base64 会撑爆 GET messages 响应)
    const imgs = countToolImages(msg);
    if (imgs > 0) out.imgs = imgs;
    // 子代理只带状态摘要;任务原文/轨迹/终稿走 /api/sessions/:id/children/:runId 按需取
    const child = childRunsSummary(msg);
    if (child) out.child = child;
    return out;
  }
  return null; // system / bashExecution / custom — skipped in minimal client
}

// 简洁模式:只留答案。无字且无中止说明的 assistant(只有工具调用/被掐断在开口前)整条不要,
// 其余去掉 toolCalls/thinking —— 必须返回新对象:缓存按同一性复用 simplifyMessage 的输出,不能原地改
export function liteAssistant(m) {
  if (!m || (!m.text && !m.stopReason && !m.errorMessage)) return null;
  const { toolCalls, thinking, ...rest } = m;
  return rest;
}

/// 事件流的简洁过滤:思考增量/工具事件/工具结果返回 null(整条不发);带文本的 assistant 去掉过程。
/// thinking 的等级变化事件(无 text)要放行:客户端的思考等级选择器靠它
export function liteEvent(obj) {
  const t = obj.t;
  if (t === "thinking" && obj.text !== undefined) return null;
  if (t === "tool_begin" || t === "toolResult") return null;
  if (t !== "assistant" || !obj.message) return obj;
  const m = liteAssistant(obj.message);
  return m ? { ...obj, message: m } : null;
}

/// 快照的简洁过滤:丢 toolResult 与空 assistant(user 原样)
export function liteMessages(list) {
  return list.flatMap((m) => {
    if (m?.role === "toolResult") return [];
    if (m?.role === "assistant") return liteAssistant(m) ? [liteAssistant(m)] : [];
    return [m];
  });
}

// 子代理结果摘要(task 截到 200 字,够顶部引用卡用;全文在 details.pibuddy,走详情路由)
function childRunsSummary(msg) {
  const runs = msg.details?.pibuddy?.runs;
  if (!Array.isArray(runs) || !runs.length) return null;
  return {
    runs: runs.map((r) => ({
      runId: String(r.runId ?? ""),
      agent: String(r.agent ?? ""),
      status: String(r.status ?? ""),
      steps: r.steps | 0,
      elapsedMs: r.elapsedMs | 0,
      task: String(r.task ?? "").slice(0, 200),
    })),
  };
}

/// toolResult 消息里 image 块的数量
function countToolImages(msg) {
  const blocks = Array.isArray(msg.content) ? msg.content : [];
  return blocks.filter((c) => c?.type === "image").length;
}

/// 按 toolCallId 从消息列表抽第 idx 张工具结果图。
/// 返回 { buffer, mime } 或 null(会话无此调用/无图/越界)。 mime: 块自带 mimeType 优先,否则魔数判定
export function pickToolImage(messages, toolCallId, idx = 0) {
  for (const m of messages) {
    if (m?.role !== "toolResult" || m.toolCallId !== toolCallId) continue;
    const blocks = Array.isArray(m.content) ? m.content : [];
    const b = blocks.filter((c) => c?.type === "image")[idx];
    if (!b || typeof b.data !== "string") return null;
    const buffer = Buffer.from(b.data, "base64");
    const mime =
      b.mimeType ||
      (buffer[0] === 0xff && buffer[1] === 0xd8
        ? "image/jpeg"
        : buffer[0] === 0x89 && buffer[1] === 0x50
          ? "image/png"
          : buffer[0] === 0x47 && buffer[1] === 0x49
            ? "image/gif"
            : "image/png");
    return { buffer, mime };
  }
  return null;
}

// 增量简化缓存工厂:返回 simplify(messages) → 精简数组。
// 稳定消息(除流式尾条)按源对象同一性逐位复用上次输出,长历史反复 GET
// 从 O(N) 次深简化降为 O(N) 次引用比较 + 每次只真简化尾条 O(1)。
// 尾条永不过缓存(流式期间高频变化);返回数组是新数组,调用方可自由 filter。
export function createSimplifyCache() {
  const cache = { src: [], out: [] };
  return (messages) => {
    let reuse = 0;
    const lim = Math.min(cache.src.length, messages.length - 1);
    while (reuse < lim && cache.src[reuse] === messages[reuse]) reuse++;
    if (reuse < cache.src.length) {
      cache.src.length = reuse;
      cache.out.length = reuse;
    }
    for (let i = cache.src.length; i < messages.length - 1; i++) {
      cache.src.push(messages[i]);
      cache.out.push(simplifyMessage(messages[i]));
    }
    const out = messages.length ? [...cache.out, simplifyMessage(messages[messages.length - 1])] : [];
    return out.filter(Boolean);
  };
}


export function toolTitle(tc) {
  const a = tc?.arguments || {};
  const first = (s) => String(s ?? "").split("\n")[0].slice(0, 80);
  if (tc.name === "subagent") {
    // 行内展示只带 agent 名/并行数:label(subagent)由客户端工具名渲染补齐
    if (Array.isArray(a.tasks) && a.tasks.length) return `${a.tasks.length} 个并行`;
    return String(a.agent || "");
  }
  if (a.command) return first(a.command);
  if (a.path || a.file_path) return `${tc.name}: ${a.path || a.file_path}`;
  if (a.pattern) return `${tc.name}: ${a.pattern}`;
  if (a.query) return `${tc.name}: ${a.query}`;
  return tc.name || "tool";
}

// 剥离 markdown 装饰压成干净单行文本(桌面小组件 / 通知栏直读摘要共用)
function stripMarkdownToLine(raw) {
  if (!raw || typeof raw !== "string") return "";
  return raw
    .replace(/```[\s\S]*?```/g, (m) => {
      // 纯代码回复压成首行片段而非整块删除,避免摘要变空
      const body = m.replace(/^```[^\n]*\n?/, "").replace(/```$/, "").trim();
      return body ? ` ${body.split("\n")[0]} ` : " ";
    })
    .replace(/^#{1,6}\s+/gm, "")
    .replace(/\[([^\]]+)\]\([^)]+\)/g, "$1")
    .replace(/[*_`~>]+/g, "")
    .replace(/\s+/g, " ")
    .trim();
}

export function compactSummary(raw, maxLen = 120) {
  const cleaned = stripMarkdownToLine(raw);
  if (!cleaned) return "";
  return cleaned.length > maxLen ? `${cleaned.slice(0, maxLen)}…` : cleaned;
}

// 流式输出尾部片段:小组件每次轮询看到模型最新在写的那段话
export function tailSnippet(raw, maxLen = 96) {
  const cleaned = stripMarkdownToLine(raw);
  if (!cleaned) return "";
  if (cleaned.length <= maxLen) return cleaned;
  let tail = cleaned.slice(-maxLen);
  const cut = tail.search(/[\s，。；、,.;]/);
  if (cut > 0 && cut < 20) tail = tail.slice(cut + 1);
  return `…${tail.trimStart()}`;
}

// 从会话内存消息末尾提取最近一条非空 assistant 文本摘要(打开历史会话时初始化 lastAnswer)
export function lastAssistantAnswer(messages, maxLen = 120) {
  if (!Array.isArray(messages)) return "";
  for (let i = messages.length - 1; i >= 0; i--) {
    const m = messages[i];
    if (m?.role !== "assistant") continue;
    const s = compactSummary(extractText(m.content), maxLen);
    if (s) return s;
  }
  return "";
}
