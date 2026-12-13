// status.mjs — 旁路读取:/api/status 运行态快照(桌面小组件轮询)与 /api/toolimg 工具结果图片。
// 零磁盘 IO,只读内存 live 表;会话名口径与列表接口同一份(naming.mjs 的 sessionTitle)。
import { send } from "./http.mjs";
import { pickToolImage, tailSnippet } from "./messages.mjs";
import { sessionTitle, lastUserPrompt } from "./naming.mjs";

export function createStatusApi({ live }) {
  // 运行中的会话(进度条/工具/排队)、待答决策卡(可快速应答)、最近收尾的会话(结果摘要)
  function handleStatus(req, res) {
    const running = [];
    const asks = [];
    const recent = [];
    for (const [id, e] of live) {
      const name = sessionTitle(e);
      const lastUser = lastUserPrompt(e.s.messages);
      const isRun = Boolean(e.s.isStreaming || e.prompting); // prompting 盖住 runPrompt 拉起 prompt() 前的瞬窗
      const hasAsk = (e.askBridge?.pending?.size ?? 0) > 0;
      if (isRun) {
        // lastUser:用户最后一条指令(小组件列表行按它显示);name 是会话标题,仅作兜底
        // startedAt = 本轮起点(ms,0 = 未知);tool = 正在执行的工具标题(空 = 模型思考中),toolAt = 该工具开始时刻
        // snippet = 本轮 AI 最新文本片段(无工具时卡片直接显示在写什么);queued = 排队中的后续指令条数
        running.push({
          id, name, lastUser, cwd: e.cwd, path: e.s.sessionFile,
          startedAt: e.runStartedAt || 0,
          tool: e.toolActive > 0 && e.tool ? e.tool.title : "",
          toolAt: e.tool?.at || 0,
          snippet: tailSnippet(e.curText) || e.lastAnswer || "",
          queued: e.s.pendingMessageCount || 0,
        });
      } else if (!hasAsk && (name || lastUser)) {
        recent.push({
          id,
          name,
          lastUser,
          cwd: e.cwd,
          path: e.s.sessionFile,
          updatedAt: e.settledAt || e.used || 0,
          settledAt: e.settledAt || 0,
          aborted: Boolean(e.lastAborted),
          answer: e.lastAnswer || "",
        });
      }
      for (const [, h] of e.askBridge?.pending ?? []) {
        asks.push({ id, name, cwd: e.cwd, path: e.s.sessionFile, req: h.req });
      }
    }
    recent.sort((a, b) => (b.updatedAt || 0) - (a.updatedAt || 0));
    return send(res, 200, { running: running.length, sessions: running, asks, recent: recent.slice(0, 6), ts: Date.now() });
  }

  // 工具结果图片:按 toolCallId 从内存消息现抽(GET messages 只带 imgs 数量不带字节,防响应撑大)
  function handleToolImg(req, res, url) {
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
    res.end(hit.buffer);
  }

  return function handleStatusApi(req, res, url) {
    if (url.pathname === "/api/status" && req.method === "GET") {
      handleStatus(req, res);
      return true;
    }
    if (url.pathname.startsWith("/api/toolimg/") && req.method === "GET") {
      handleToolImg(req, res, url);
      return true;
    }
    return false;
  };
}
