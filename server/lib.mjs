// PiBuddy server 纯工具库（零依赖，可单测）：
//  - createCmdLock: per-key 命令串行链（FIFO，失败不毒化后续）
//  - createInflight: 同 key 在途 Promise 去重（settle 后删除 key）
//  - simplifyMessage: SDK 消息 → 客户端精简结构（index.mjs 增量缓存复用）

// 每个 key 一条 FIFO Promise 链。run(key, fn) 把 fn 追加到链尾，前一个完成
// （无论成败）后才开始执行 fn。fn 若抛错，只影响本次 run 的返回值，
// 不会打断链条。适合把「创建/中止/重排」这类会话命令串行化，防止并发交错。
export function createCmdLock() {
  const chains = new Map(); // key -> Promise（链尾）
  return {
    run(key, fn) {
      const prev = chains.get(key) || Promise.resolve();
      const next = prev.catch(() => {}).then(fn);
      chains.set(key, next);
      next.then(
        () => {},
        () => {},
      ).finally(() => {
        if (chains.get(key) === next) chains.delete(key);
      });
      return next;
    },
    pending(key) {
      return chains.has(key);
    },
  };
}

// 同 key 的在途调用合并：并发调用同一个 key 时只执行一次 fn，
// 所有调用者共享同一个结果/错误。settle 后删除 key，后续调用重新执行。
export function createInflight() {
  const map = new Map(); // key -> Promise
  return {
    run(key, fn) {
      let p = map.get(key);
      if (p) return p;
      p = Promise.resolve().then(fn).finally(() => {
        if (map.get(key) === p) map.delete(key);
      });
      map.set(key, p);
      return p;
    },
    pending(key) {
      return map.has(key);
    },
  };
}

export function extractText(content) {
  if (typeof content === "string") return content;
  if (!Array.isArray(content)) return "";
  return content
    .filter((c) => c.type === "text")
    .map((c) => c.text)
    .join("");
}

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
    if (msg.usage) out.usage = { input: msg.usage.input, cacheRead: msg.usage.cacheRead, cacheWrite: msg.usage.cacheWrite, output: msg.usage.output };
    if (msg.stopReason && msg.stopReason !== "stop" && msg.stopReason !== "toolUse") out.stopReason = msg.stopReason;
    if (msg.errorMessage) out.errorMessage = msg.errorMessage;
    return out;
  }
  if (msg.role === "toolResult") {
    // 不截断:完整结果交给客户端代码块(行内滚动/全屏)展示
    const text = extractText(msg.content);
    return { role: "toolResult", toolCallId: msg.toolCallId, toolName: msg.toolName, text, isError: !!msg.isError, ts: msg.timestamp };
  }
  return null; // system / bashExecution / custom — skipped in minimal client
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
