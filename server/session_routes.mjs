// session_routes.mjs — /api/sessions 域全部路由(列表/创建 + :id 下子路由)
// 纯路由层:不含会话基础设施;live 表、命令锁、openSession/runPrompt、SSE 广播等由 index 经 deps 注入。
// 只认带 /api 前缀的路径;未命中的 sessions 路径返回 false,由入口统一 404。
import fs from "node:fs";
import { randomUUID } from "node:crypto";
import { send, readBody, openSse } from "./http.mjs";
import { liteMessages, stripSteerFrame } from "./messages.mjs";
import { createSteerLedger } from "./steer_delivery.mjs";
import { findHistoricalRun, STEER_CAP } from "./subagents.mjs";
import { modelId } from "./sessions.mjs";
import { settleAllPendingUi, UI_VALUE_MAX } from "./ask_user.mjs";
import { sanitizeTitle, readSessionTail, readTail } from "./naming.mjs";

const SESSION_LIST_MAX = 50; // 列表接口回包上限:控制响应体,更老的会话不随列表下发
const TAIL_BYTES = 4096; // 尾部读取字节数:够取最后一条消息预览与收尾凭据,不必整读大文件

// 摘下的队列原样续跑:在跑→steering/followUp 各回原通道;空闲→逐条 runPrompt(含 steering,
// 否则插话时中止会丢掉插话内容——abort 只重排 followUp 是旧写法的坑)。纯函数(runPrompt 注入),导出给测试。
// 三处调用必须 .catch 吞错:并发 DELETE 卸载(unloadEntry 不走 cmdLock)可在重排执行中途 dispose 会话,
// steer/followUp/runPrompt 对已 dispose 的会话会 reject——卸载竞态下重排失败已无意义,
// 但 unhandled rejection 会崩整个 Node 进程,故不能裸调
export function requeue(entry, id, q, runPrompt) {
  if (entry.s.isStreaming) {
    // SDK 队列里存的是 framed 全文(runPrompt 入队即包框架),交付按 frame 里的 id 走,插话账本须同步重建:
    // abort 路径上 agent_settled 已清空账本;撤回路径账本里还是同一批未交付文本,覆盖式重建避免副本死挡比对
    entry.steeringQueue = (entry.steeringQueue ?? createSteerLedger()).rebuild(q.steering);
    for (const t of q.steering) entry.s.steer(t).catch(() => {});
    for (const t of q.followUp) entry.s.followUp(t).catch(() => {});
  } else {
    // 竞态:已空闲则逐条重跑。空闲续跑没有插话语境:steering 项剥壳降级为普通发送,落原文;followUp 原样
    for (const t of q.steering) runPrompt(id, stripSteerFrame(t)).catch(() => {});
    for (const t of q.followUp) runPrompt(id, t).catch(() => {});
  }
}

export function createSessionRoutes(deps) {
  const {
    live, cmdLock, openSession, runPrompt, chatModels, getModelRuntime,
    broadcast, gSend, touch, defaultCwd,
    sessionList, // (cwd) => SessionManager.list(cwd),注入以便测试替换
    simplifiedMessages, unloadEntry, // 统一卸载:解决卡→断流→dispose→摘表
    invalidateWorkspaces, // 会话文件增删后工作区派生缓存失效
    subagents, // 子代理运行注册表(makeExtension/findRun/abortRun),未启用时为 null
  } = deps;

  return {
    async handle(req, res, url, parts) {
      if (parts[0] !== "api" || parts[1] !== "sessions") return false;
      const id = parts[2];

      if (!id && req.method === "GET") {
        const cwd = url.searchParams.get("cwd") || defaultCwd;
        const list = await sessionList(cwd);
        const runningPaths = new Set([...live.values()].filter((e) => e.s.isStreaming).map((e) => e.s.sessionFile));
        const raw = list
          .sort((a, b) => b.modified - a.modified)
          .slice(0, SESSION_LIST_MAX)
          .map((s) => ({
            id: s.id,
            name: s.name ? sanitizeTitle(s.name) : sanitizeTitle(s.firstMessage),
            path: s.path,
            cwd: s.cwd,
            modified: s.modified,
            messageCount: s.messageCount,
            running: runningPaths.has(s.path),
          }));
        await Promise.all(
          raw.map(async (s) => {
            // 一次读尾部同时取预览与未读凭据(最后一次 PiBuddy 收尾的时间/状态)
            const t = await readSessionTail(s.path);
            s.preview = t.preview;
            s.settledAt = t.at;
            s.settledAborted = t.aborted;
          }),
        );
        return send(res, 200, { sessions: raw });
      }

      if (!id && req.method === "POST") {
        const body = await readBody(req);
        const info = await openSession({ cwd: body.cwd, path: body.path });
        return send(res, 200, info);
      }

      if (id) {
        const entry = live.get(id);
        const sub = parts[3];

        // 重命名:加载中的走 appendSessionInfo(与 autoName 同机制);
        // 未加载的向 jsonl 追加 session_info 行(pi CLI 同样读最新一条)
        if (sub === "rename" && req.method === "POST") {
          const body = await readBody(req);
          const name = sanitizeTitle(String(body?.name || ""));
          if (entry) {
            entry.sm.appendSessionInfo(name);
            // session_name 事件双发已删:客户端两条流都不消费(见 naming.mjs 同注)
            return send(res, 200, { ok: true, name });
          }
          const file = url.searchParams.get("path") || String(body?.path || "");
          if (!file || !fs.existsSync(file)) return send(res, 404, { error: "session file not found" });
          try {
            const fh = await fs.promises.open(file, "r+");
            try {
              const { size, entries } = await readTail(fh, TAIL_BYTES);
              let lastId = null;
              for (const e of entries) {
                if (e?.id && e.type !== "session") lastId = e.id;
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
            return send(res, 200, { ok: true, name });
          } catch (e) {
            return send(res, 500, { error: `rename failed: ${e?.message || e}` });
          }
        }

        if (sub === "events" && req.method === "GET") {
          if (!entry) return send(res, 404, { error: "session not loaded" });
          touch(entry);
          openSse(req, res, {
            // ?lite=1:简洁模式订阅,broadcastSeq 只给它发答案类事件(客户端 compact 开着时用);
            // lite 标志由 openSse 统一写到 res 上
            lite: url.searchParams.get("lite") === "1",
            // queued 只算 followUp 队列:客户端按它裁"排队中"气泡,steering 未交付不计入;
            // steering=待送达插话数,交付后归 0
            hello: {
              t: "hello", id, busy: entry.s.isStreaming,
              queued: entry.s.getFollowUpMessages().length,
              steering: entry.s.getSteeringMessages().length,
              lastSeq: entry.seq,
            },
            onAttach: () => entry.clients.add(res),
            // 心跳即活跃:还连着收心跳的客户端算"在用",TTL sweeper 不回收它(断开后恢复 30 min 计时);
            // 否则挂机查看的会话每 30 min 被强制断流 → 客户端 revive → 整段 transcript 重建
            onHeartbeat: () => touch(entry),
            onDetach: () => entry.clients.delete(res),
          });
          return;
        }

        if (!sub && req.method === "DELETE") {
          const delFile = url.searchParams.get("file") === "1";
          if (entry) {
            await unloadEntry(id, entry, { swallowDispose: false }); // 不吞 dispose 错误:抛出 → 500 且不摘表
          } else if (!delFile) {
            return send(res, 404, { error: "session not loaded" });
          }
          if (delFile) {
            // 只删 SessionManager 登记过的文件，避免任意路径删除
            const cwd = url.searchParams.get("cwd") || defaultCwd;
            const hit = (await sessionList(cwd)).find((s) => s.id === id);
            if (!hit) return send(res, 404, { error: "session file not found" });
            await fs.promises.rm(hit.path, { force: true });
            invalidateWorkspaces(); // 会话文件已删:工作区派生缓存失效
          }
          return send(res, 200, { ok: true });
        }

        // 子代理:详情 GET /children/:runId、中止/插话 POST /children/:runId/{abort,steer}。
        // 放在通用 !entry 闸门之前:GET 允许未加载会话按 id 找回后查历史(重启后注册表为空,
        // 轨迹随父会话 toolResult 的 details.pibuddy 落在 jsonl;与 message 幂等入口同思路)
        if (sub === "children" && parts[4] && subagents) {
          const runId = parts[4];
          if (req.method === "POST" && parts[5] === "abort") {
            if (entry) touch(entry);
            const ok = subagents.abortRun(id, runId);
            return ok ? send(res, 200, { ok: true }) : send(res, 404, { error: "子代理不存在或已结束" });
          }
          // 插话不进 cmdLock:目标在子会话,与父会话的发送/中止无需串行
          if (req.method === "POST" && parts[5] === "steer") {
            if (entry) touch(entry);
            const body = await readBody(req);
            const text = typeof body?.text === "string" ? body.text : "";
            if (!text.trim()) return send(res, 400, { error: "text required" });
            if (text.length > STEER_CAP) return send(res, 400, { error: `text too long (max ${STEER_CAP})` });
            const r = await subagents.steerRun(id, runId, text);
            if (!r.ok) {
              const msg = r.code === 404 ? "子代理不存在或已结束" : r.code === 409 ? "子代理已结束" : r.error || "steer failed";
              return send(res, r.code, { error: msg });
            }
            return send(res, 200, { ok: true, queued: r.queued });
          }
          if (req.method === "GET") {
            let e = entry;
            if (!e) {
              const hit = (await sessionList(url.searchParams.get("cwd") || defaultCwd)).find((s) => s.id === id);
              if (hit) {
                await openSession({ path: hit.path });
                e = live.get(id);
              }
            }
            if (!e) return send(res, 404, { error: "session not loaded (POST /api/sessions {path}) to load" });
            touch(e);
            const run = subagents.findRun(id, runId);
            if (run) return send(res, 200, subagents.runSnapshot(run));
            const hist = findHistoricalRun(e.s.messages, runId);
            if (hist) return send(res, 200, hist);
            return send(res, 404, { error: "子代理记录不存在" });
          }
        }

        if (!entry) return send(res, 404, { error: "session not loaded (POST /api/sessions {path}) to load" });

        if (sub === "messages" && req.method === "GET") {
          touch(entry);
          // 读序:seq → pendingUi → 返回。pendingUi 在 seq 之后读,窗口内的 ui_request 会从
          // SSE buffer 重放(seq>lastSeq),快照重复项由客户端按 reqId 去重;反向顺序会丢卡
          const lastSeq = entry.seq;
          // 取序:先锁 seq 快照,再取消息,最后收 pendingUi——seq>lastSeq 的事件都可安全重放;当前流式半截消息由 message_end 全量覆盖自愈
          const messages = simplifiedMessages(entry);
          const pendingUi = [...(entry.askBridge?.pending.values() ?? [])].map((h) => h.req); // 断线重连恢复未决决策卡
          return send(res, 200, { messages: url.searchParams.get("lite") === "1" ? liteMessages(messages) : messages, lastSeq, running: entry.s.isStreaming, queued: entry.s.pendingMessageCount, steering: entry.s.getSteeringMessages().length, pendingUi });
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
          if (!cancelled && value.length > UI_VALUE_MAX) return send(res, 400, { error: "value too long (max 1000 chars)" });
          const hit = entry.askBridge?.pending.get(reqId);
          if (!hit) return send(res, 410, { error: "request expired or already answered" });
          touch(entry);
          const auto = body.auto === true; // 客户端倒计时到点的兜底应答(服务端通常已先到期,这里落 410)
          entry.askBridge.respond(reqId, cancelled ? { cancelled: true } : auto ? { value, auto: true } : { value }); // 唯一 settle:后续重复应答自然落到 410
          return send(res, 200, { ok: true });
        }

        if (sub === "message" && req.method === "POST") {
          const body = await readBody(req);
          if (!body.text?.trim()) return send(res, 400, { error: "text required" });
          const steer = body.steer === true;
          // 幂等入口:未加载则按 id 找回会话文件加载,客户端免去预先 open 的两段式
          // (旧服务端/未加载时仍返回 404,客户端已有 revive 兼容路径)
          if (!entry) {
            const hit = (await sessionList(url.searchParams.get("cwd") || defaultCwd))
              .find((s) => s.id === id);
            if (!hit) return send(res, 404, { error: "session not loaded" });
            await openSession({ path: hit.path });
          } else {
            touch(entry);
          }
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
          return send(res, 200, { id: m ? modelId(m) : null });
        }

        if (sub === "model" && req.method === "POST") {
          const body = await readBody(req);
          const m = (await chatModels()).find((x) => x.id === body.id);
          if (!m) return send(res, 400, { error: "unknown model" });
          touch(entry);
          const full = getModelRuntime().getAllModels().find((x) => modelId(x) === body.id);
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
            if (q.followUp.length === 0 && q.steering.length === 0) entry.prompting = false;
            requeue(entry, id, q, runPrompt);
            return { requeued: q.followUp.length + q.steering.length };
          });
          return send(res, 200, { ok: true, requeued });
        }

        if (sub === "queue" && req.method === "DELETE") {
          touch(entry);
          // 撤回第 index 条排队消息:整体摘下→剔除→剩余原样重排(不动当前流式轮);锁内串行防交错
          const idx = Number(url.searchParams.get("index") ?? -1);
          const out = await cmdLock.run(id, async () => {
            const q = entry.s.clearQueue();
            if (idx < 0 || idx >= q.followUp.length) {
              requeue(entry, id, q, runPrompt); // 越界:不丢消息,原样放回
              return { status: 400, body: { error: "index out of range" } };
            }
            const removed = q.followUp[idx];
            q.followUp = q.followUp.filter((_, i) => i !== idx);
            requeue(entry, id, q, runPrompt);
            return { status: 200, body: { ok: true, removed } };
          });
          return send(res, out.status, out.body);
        }

      }
      return false;
    },
  };
}
