// naming.mjs — 会话命名与列表预览
// stripTitleNoise/sanitizeTitle/lastMessagePreview 为纯逻辑;autoName 会开一次性 in-memory
// 小会话(与会话同模型、零工具)生成 ≤16 字标题,依赖经 makeAutoName({getModelRuntime,broadcast,gSend}) 注入,不碰会话表/SSE 全局。

import fs from "node:fs";
import { extractText } from "./messages.mjs";
import { createAgentSession, SessionManager, DefaultResourceLoader, SettingsManager, getAgentDir } from "@earendil-works/pi-coding-agent";
import { isProjectTrusted } from "./trust.mjs";

// ---------- 会话命名工具 ----------
// 剥掉客户端展开的 <skill …>…</skill> 注入块与 <think> 推理块(闭合块整块丢,含内文);
// 未闭合的 <skill …>(首轮被截断)只剥标签本身,其后文本当用户问题保留;
// 其余 XML 标签只剥标记不吞内文:标题/预览不展示原始标记,也不误吞正文
export function stripTitleNoise(raw) {
  return String(raw || "")
    .replace(/<skill\b[^>]*>[\s\S]*?<\/skill\s*>/gi, " ")
    .replace(/<think\b[^>]*>[\s\S]*?<\/think\s*>/gi, " ")
    .replace(/<skill\b[^>]*>/gi, " ") // 只有开头未闭合:标签是标记,其后是正文
    .replace(/<\/?[a-zA-Z][^\s>/]{0,40}[^>]*>/g, " ");
}

export function sanitizeTitle(raw) {
  // 取首个非空行:skill 块剥掉后首行常只剩空白,不能因此掉进兜底名
  const first =
    String(stripTitleNoise(raw) ?? "")
      .split("\n")
      .map((l) => l.trim())
      .find(Boolean) ?? "";
  const t = first
    .replace(/^[\s"'\u201c\u201d\u00ab\u00bb\u300c\u300d\u300e\u300f:\uff1a\u3001,\uff0c]+/, "")
    .replace(/[\s"'\u201c\u201d\u00ab\u00bb\u300c\u300d\u300e\u300f:\uff1a\u3001,\uff0c\u3002.?!?\uff01\u2026]+$/, "")
    .trim()
    .slice(0, 24);
  return t || "新会话"; // 全是标签/符号 → 兜底名,不显示原始 XML
}

// 会话最后一条用户指令(桌面小组件列表行按它显示,不按标题):倒序找首条有正文的用户消息,
// 剥 skill/think 噪声与 `[附件] 路径`、压平换行,限 max 字;没有(刚建尚未发首条)返回 ""
export function lastUserPrompt(messages, max = 40) {
  if (!Array.isArray(messages)) return "";
  for (let i = messages.length - 1; i >= 0; i--) {
    const m = messages[i];
    if (!m || m.role !== "user") continue;
    const cleaned = stripTitleNoise(extractText(m.content ?? ""))
      .replace(/\[附件\]\s+\/\S+/g, "")
      .replace(/\s+/g, " ")
      .trim();
    if (!cleaned) continue;
    return cleaned.length > max ? `${cleaned.slice(0, max)}…` : cleaned;
  }
  return "";
}

// 读 jsonl 尾部(最多 bytes 字节)并逐行解析,返回 { size, entries }:entries 按文件顺序(旧→新)。
// 首行可能从半行开始,解析失败自然丢弃;pre 为原始行的子串预过滤(免整段 JSON.parse),不要则传 null
export async function readTail(fh, bytes, pre = null) {
  const size = (await fh.stat()).size;
  const len = Math.min(size, bytes);
  const buf = Buffer.alloc(len);
  await fh.read(buf, 0, len, size - len);
  const entries = [];
  for (const line of buf.toString("utf8").split("\n")) {
    if (!line || (pre && !line.includes(pre))) continue;
    try {
      entries.push(JSON.parse(line));
    } catch {}
  }
  return { size, entries };
}

// 列表预览:读会话 jsonl 尾部最近一条消息,限 60 字(轻量,每次列表调 50 次内可接受)
export async function lastMessagePreview(file) {
  try {
    const fh = await fs.promises.open(file, "r");
    try {
      const { entries } = await readTail(fh, 8192);
      for (let i = entries.length - 1; i >= 0; i--) {
        const e = entries[i];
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

// 未读凭据:读 jsonl 尾部最后一个 pibuddy:settled 标记行(agent_settled 时落盘),返回 { at, aborted };
// 没有/读不到返回 { at: 0 } = 从没在 PiBuddy 里跑完过。标记行可能被后续消息推出尾部窗口,窗口取 64KB 够宽:
// 收尾后若用户又聊了一长串,说明这个「新结果」已经被看过,过期与否不影响正确性(客户端以 seen 比对)
export async function lastSettledAt(file) {
  try {
    const fh = await fs.promises.open(file, "r");
    try {
      const { entries } = await readTail(fh, 65536, "pibuddy:settled");
      for (let i = entries.length - 1; i >= 0; i--) {
        const e = entries[i];
        if (e?.type === "custom" && e.customType === "pibuddy:settled") {
          return { at: typeof e.data?.at === "number" ? e.data.at : 0, aborted: e.data?.aborted === true };
        }
      }
    } finally {
      await fh.close();
    }
  } catch {}
  return { at: 0, aborted: false };
}

// ---------- 会话自动命名 ----------
// 首轮 agent_settled 后,用一次性 in-memory 会话(与会话同模型、零工具)生成 ≤16 字标题,
// appendSessionInfo 写入原生 session_info 条目(pi CLI 与列表接口都能读到),整个生命周期只命名一次
export function makeAutoName({ getModelRuntime, broadcast, gSend }) {
  return async function autoName(entry, id) {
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
      // 纯文本问答,不装配任何工具;noExtensions 排除用户扩展——扩展的 before_provider_request
      // 钩子在 session_start 前处于未初始化状态(pi-redact 此时不放行请求),而命名会话不调
      // bindExtensions,session_start 永不触发,带扩展的钩子会把请求体整个换掉导致 400
      const loader = new DefaultResourceLoader({
        cwd: entry.cwd,
        agentDir: getAgentDir(),
        settingsManager: SettingsManager.create(entry.cwd, getAgentDir(), { projectTrusted: isProjectTrusted(entry.cwd, getAgentDir()) }),
        noExtensions: true,
      });
      await loader.reload();
      tmp = (await createAgentSession({
        cwd: entry.cwd,
        modelRuntime: getModelRuntime() || undefined,
        sessionManager: tmpSm,
        noTools: "all",
        resourceLoader: loader,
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
      if (!out.trim()) return; // 模型没回文本(请求失败/被掐):不落「新会话」兜底名,列表退回 firstMessage,下次收尾可重试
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
  };
}
