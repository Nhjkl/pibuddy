// ask_user.mjs — 决策卡桥:ask_user / ui.select → pending → 手机点选 → 原工具 Promise 解析
// 默认永不业务超时;24h 仅为资源兜底(Map/Promise 不悬挂),按取消解决。
// 模型显式传 autoDelaySec(仅限可低成本撤销的决策)时才有服务端倒计时,到点按推荐项自动应答;客户端 {manual:true} 可撤掉倒计时。
//
// 从 lib.mjs(桥的纯逻辑)+ index.mjs(uiContext/工具扩展)拆出。
// index 只注入 IO(broadcast/gSend),桥本身不碰会话表、不碰 HTTP。

import { Type } from "typebox"; // ask_user 参数 schema(与 SDK 同一 typebox)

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

export const UI_ASK_TTL_MS = 24 * 60 * 60 * 1000;

export function makeUiContext(entry, id, io) {
  const bridge = createAskBridge({
    sessionId: id,
    ttlMs: UI_ASK_TTL_MS,
    broadcast: (obj) => io.broadcast(id, obj),
    gSend: io.gSend,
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
      notify: (message, type) => io.broadcast(id, { t: "ui_notify", message: String(message ?? ""), type: type ?? "info" }),
    },
    { get: (t, p) => (p in t ? t[p] : () => {}) }, // confirm/editor/custom/setStatus 等终端方法一律 no-op
  );
}

export function settleAllPendingUi(entry) {
  entry.askBridge?.settleAll();
}

// 进程内 ask_user 扩展:只在真正分叉点把选择权交给人。不写 ~/.pi 扩展文件,不污染全局目录
export function makeAskUserExtension() {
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

