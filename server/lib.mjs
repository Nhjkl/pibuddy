import os from "node:os";
import path from "node:path";

// PiBuddy server 纯工具库（零依赖，可单测）：
//  - createCmdLock: per-key 命令串行链（FIFO，失败不毒化后续）
//  - createInflight: 同 key 在途 Promise 去重（settle 后删除 key）
//  - simplifyMessage: SDK 消息 → 客户端精简结构（index.mjs 增量缓存复用）
//  - createAskBridge: 决策卡(ask_user)桥的纯逻辑：pending 登记、唯一 settle、24h 兕底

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

// 结束一个会话上的全部 SSE 客户端流并清空登记。会话被卸载(删除/工作区清理/TTL 回收)时
// 必须调:否则其他端对着只剩心跳的僵尸连接假在线,发消息 404、reconnectNow 也 no-op。
// 单个 end 抛错(套接字已坏)不影响其他客户端
export function closeClients(entry) {
  for (const res of entry.clients) {
    try {
      res.end();
    } catch {}
  }
  entry.clients.clear();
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
    return out;
  }
  return null; // system / bashExecution / custom — skipped in minimal client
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

// ---------- 决策卡桥:ask_user / ui.select → pending → 手机点选 → 原工具 Promise 解析 ----------
// 纯逻辑无 IO 依赖,广播器由调用方注入(index.mjs 的 broadcast/gSend),定时器真实 setTimeout。
// 语义(见 docs/prd-decision-card-detailed.md §9/§11):
//  - 一次提问恰好一个终态:选项/自定义 value、取消、24h 兕底、生命周期 dispose 全走同一 settle;
//  - settle 幂等:先查 Map 再删,重入/迟到应答直接丢弃(客户端收 410);
//  - 不设倒计时的卡永不业务超时:ttlMs 仅 24h 资源兕底,按取消解决,不向用户展示;
//  - 模型给了 autoDelaySec(所有选项都能低成本撤销)才有业务倒计时:服务端到期按推荐项应答(auto:true),
//    用户端任何操作先 hold() 撤掉倒计时再从容选择。倒计时由服务端单点驱动,手机退后台/被杀也照常继续。

// 倒计时有效秒数:模型建议值 vs 阅读下限(问题+选项总字数按 18 字/秒 + 1s 决策,夹在 3-10s),取大者,上限 60s。
// 阅读下限保证用户正在看卡时来得及读完——要更多时间碰一下卡片即转手动。
export function askAutoDelaySec(autoDelaySec, title, options) {
  if (!Number.isFinite(autoDelaySec)) return null; // 未设置/非法 = 不倒计时,一直等
  const chars = [String(title ?? ""), ...(options ?? []).map(String)].join("").length;
  const floor = Math.min(10, Math.max(3, Math.ceil(chars / 18) + 1));
  return Math.min(60, Math.max(Math.round(autoDelaySec), floor));
}

export function createAskBridge({ sessionId, broadcast, gSend, ttlMs = 24 * 60 * 60 * 1000, genId, meta }) {
  const pending = new Map(); // reqId -> { req, settle, timer, autoTimer }
  const idOf = genId || (() => globalThis.crypto?.randomUUID?.() ?? `${Date.now()}-${Math.random().toString(36).slice(2)}`);
  // requestAsk 解决为结果对象:{ value, auto? } | { cancelled: true };SDK select 契约(文本/undefined)由调用方映射
  const requestAsk = (title, options, hint, { recommended, autoDelaySec } = {}) =>
    new Promise((resolve) => {
      const opts = (options ?? []).map(String);
      const rec = Number.isInteger(recommended) && recommended >= 0 && recommended < opts.length ? recommended : 0;
      const delay = opts.length ? askAutoDelaySec(autoDelaySec, title, opts) : null;
      const req = {
        id: idOf(),
        kind: "ask",
        title: String(title ?? ""),
        ...(hint ? { message: String(hint) } : {}), // 无 hint 不发 message 字段,不凭空塞 null/undefined
        options: opts,
        allowCustom: true, // 永远允许自定义文本回答
        recommended: rec, // 推荐项索引:卡片高亮 + 倒计时到期的默认选择
        ...(delay != null ? { autoDelaySec: delay, deadline: Date.now() + delay * 1000 } : {}), // 有倒计时才发字段
      };
      const settle = (payload) => {
        if (!pending.has(req.id)) return; // 已应答/已超时/已卸载:后来的应答丢弃,不二次 resolve
        clearTimeout(timer);
        clearTimeout(autoTimer);
        pending.delete(req.id);
        broadcast({ t: "ui_resolve", id: req.id, ...payload }); // 会话流:各端摘卡
        gSend?.({ t: "ui_resolve", id: sessionId, reqId: req.id }); // 全局流:撤后台通知
        resolve(payload.cancelled ? { cancelled: true } : { value: payload.value, ...(payload.auto ? { auto: true } : {}) });
      };
      const timer = setTimeout(() => settle({ cancelled: true }), ttlMs); // 资源兕底,非业务倒计时
      const autoTimer = delay != null ? setTimeout(() => settle({ value: opts[rec], auto: true }), delay * 1000) : null; // 业务倒计时:到期按推荐继续
      pending.set(req.id, { req, settle, timer, autoTimer });
      broadcast({ t: "ui_request", req }); // 会话流:正在看这个会话的客户端出卡片
      gSend?.({ t: "ui_request", id: sessionId, reqId: req.id, title: req.title, ...(meta?.() ?? {}) }); // 全局流:后台提醒;cwd/path 供通知点击回跳(服务器重启后旧 sessionId 失效,靠这两个凭据重开会话)
    });
  return {
    pending, // 快照用:[...pending.values()].map((h) => h.req)
    requestAsk,
    // HTTP 应答入口:终态唯一,返回是否有未决请求被本调用解决(没有 → 调用方回 410)
    respond(reqId, payload) {
      const hit = pending.get(String(reqId ?? ""));
      if (!hit) return false;
      hit.settle(payload);
      return true;
    },
    // 转手动:撤掉业务倒计时(卡继续挂着等用户),各端同步停表;没有未决请求 → false(410:服务端已到期应答)
    hold(reqId) {
      const hit = pending.get(String(reqId ?? ""));
      if (!hit) return false;
      if (hit.autoTimer) {
        clearTimeout(hit.autoTimer);
        hit.autoTimer = null;
        broadcast({ t: "ui_hold", id: String(reqId) });
      }
      return true;
    },
    // 生命周期清理:停止/删除/卸载/退出/TTL 全部按取消解决,不悬挂工具 Promise
    settleAll() {
      for (const [, h] of [...pending]) h.settle({ cancelled: true });
    },
  };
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

// ---------- 会话命名工具 ----------
// 剥掉客户端展开的 <skill …>…</skill> 注入块与其它 XML 标签:标题/预览不展示原始标记
export function stripTitleNoise(raw) {
  return String(raw || "")
    .replace(/<skill\b[^>]*>[\s\S]*?<\/skill\s*>/gi, " ")
    .replace(/<skill\b[^>]*>[\s\S]*$/i, " ") // 只有开头(首轮未完成/被截断)也剥
    .replace(/<\/?[a-zA-Z][^\s>/]{0,40}[^>]*>/g, " ");
}

export function sanitizeTitle(raw) {
  const t = stripTitleNoise(raw)
    .split("\n")[0]
    .replace(/^[\s"'“”«»「」『』:：、,，]+/, "")
    .replace(/[\s"'“”«»「」『』:：、,，。.]+$/, "")
    .trim()
    .slice(0, 24);
  return t || "新会话"; // 全是标签/符号 → 兜底名,不再显示原始 XML
}

// ---------- 附件上传 ----------
// 上传目录:系统临时目录下独占一层(AI 用绝对路径读;48h 清理)
export const UPLOAD_DIR = path.join(os.tmpdir(), "pibuddy");
export const UPLOAD_MAX = 15 * 1024 * 1024;
export const UPLOAD_TTL_MS = 48 * 3600e3;

// 保留扩展名 + 中文等 Unicode(原名对 AI 有信息量);只去掉会让路径出错的部分:
// 路径分隔符 / 控制字符 / 空白(消息里路径按空白切分,bash 里也要引号)。限长防超 NAME_MAX。
export function safeUploadName(raw) {
  let name = String(raw ?? "")
    .trim()
    .replace(/[\\/]/g, "_")
    .replace(/[\u0000-\u001f\u007f]/g, "")
    .replace(/\s+/g, "_")
    .replace(/^[.]+/, "") // 不允许隐藏文件 / ..
    .replace(/^_+|_+$/g, "");
  if (name.length > 120) {
    const ext = path.extname(name).slice(0, 16);
    name = name.slice(0, 120 - ext.length) + ext;
  }
  return name || "file"; // 全是空白/点 → 兜底名(扩展名丢失也无妨,AI 用 file 辨类型)
}

export function uploadMime(name) {
  return (
    {
      ".jpg": "image/jpeg",
      ".jpeg": "image/jpeg",
      ".png": "image/png",
      ".gif": "image/gif",
      ".webp": "image/webp",
      ".bmp": "image/bmp",
      ".pdf": "application/pdf",
      ".txt": "text/plain",
      ".md": "text/markdown",
      ".csv": "text/csv",
      ".json": "application/json",
      ".zip": "application/zip",
      ".mp3": "audio/mpeg",
      ".mp4": "video/mp4",
      ".wav": "audio/wav",
      ".ogg": "audio/ogg",
      ".m4a": "audio/mp4",
    }[path.extname(name).toLowerCase()] || "application/octet-stream"
  );
}
