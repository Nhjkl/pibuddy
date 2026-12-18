// steer_delivery.mjs — 插话框架与交付账本(主聊天与子代理共用):
// STEER_MARK/steerFrame/stripSteerFrame/steerIdOf/newSteerId/createSteerLedger。
// messages.mjs 转发导出这些名字保持既有 import 面不变;纯逻辑,只借用 messages.mjs 的 extractText。
//
// 交付判定按 id 不按全文比对,三个理由:
// ① SDK 交付的 user 正文万一被改写,frame 里的 id 行原样回传,照样认得住;
// ② 比对只是 8 字符 id 相等,不再做整段字符串比较;
// ③ 历史回标(simplifiedMessages)只认 id,不依赖账本条目与 user 消息的相对顺序。
// 旧会话(账本/custom 条目无 id)仍按文本顺序回标,见 sessions.mjs。
// frame 的指令 3 行在最前:整段不以 / 开头,SDK 不会把它当扩展命令/skill 展开,frame 原样入队、
// 原样落盘、原样回传,交付文本与入队文本逐字一致。
import { randomUUID } from "node:crypto";
import { extractText } from "./messages.mjs";

const STEER_MARK = "[用户中途插话 · 不是新任务]";

const ID_PREFIX = "#pibuddy-steer:";

// 先定义再导出(见文尾 export 块):本模块内部互调 steerFrame/stripSteerFrame/steerIdOf/newSteerId,
// 裸 function 声明才能被模块依赖扫描(modules_test)认作本地定义,不误报「调了 messages.mjs 的导出却未导入」

// 插话 id:8 位随机 hex,只要求同会话内不撞即可
function newSteerId() {
  return randomUUID().slice(0, 8);
}

// 插话框架:指令 3 行在前,STEER_MARK 紧贴其后;给 id 时 marker 行之后、原文之前多一行 id 行。
// marker 紧贴:stripSteerFrame 取 marker 之后去一个前导 \n(再兼容 id 行)即得原文,原文内再出现
// marker 也不影响(indexOf 认首个)。id 不传/空则不加 id 行(兼容旧调用/旧测试)。
function steerFrame(text, id) {
  return (
    "下面是用户在你执行任务途中发来的消息。\n" +
    "若是问题:先用 2–3 句直接回答;若是指示:按指示调整做法。\n" +
    "然后在同一轮继续执行原任务——不要收尾、不要总结、不要因为这条消息结束,除非用户明确要求停止。\n" +
    STEER_MARK + "\n" +
    (id ? ID_PREFIX + id + "\n" : "") +
    text
  );
}

// 剥插话框架还原文:非 string / 无 marker 原样返回(旧会话原文、普通首轮 prompt 从这里原样通过)。
// marker 后去一个前导 \n;余下以 id 行前缀开头(新 frame)则再去到下一个 \n 之后;
// 旧 frame(无 id 行)到此已得原文,行为不变。
function stripSteerFrame(text) {
  if (typeof text !== "string") return text;
  const i = text.indexOf(STEER_MARK);
  if (i < 0) return text;
  let raw = text.slice(i + STEER_MARK.length);
  if (raw.startsWith("\n")) raw = raw.slice(1);
  if (raw.startsWith(ID_PREFIX)) {
    const j = raw.indexOf("\n");
    raw = j < 0 ? "" : raw.slice(j + 1);
  }
  return raw;
}

// frame 里的插话 id:非 string / 无 marker / 无 id 行 / 空 id → null
function steerIdOf(text) {
  if (typeof text !== "string") return null;
  const i = text.indexOf(STEER_MARK);
  if (i < 0) return null;
  let rest = text.slice(i + STEER_MARK.length);
  if (rest.startsWith("\n")) rest = rest.slice(1);
  if (!rest.startsWith(ID_PREFIX)) return null;
  const j = rest.indexOf("\n");
  const id = (j < 0 ? rest : rest.slice(0, j)).slice(ID_PREFIX.length);
  return id || null;
}

// 待交付插话账本:queue 存 framed 全文(与 SDK 待交付队列同序),raws 记 id → 原文。
// push 生成 id 并包 frame、返回 framed(调用方把它交给 SDK prompt/steer,SDK 落盘与回传的都是它);
// deliver 按「message 正文 frame 里的 id === 队首 framed 的 id」判定,命中 shift 并返回账本里的原文
// (不取 message 里的文本:SDK 万一改写正文也不影响);dropLast 仅当末位仍是它(prompt 抛错兜底);
// rebuild 用既有 framed 串覆盖式重建(requeue:abort/撤回后按 SDK 队列原样回填,串里的 id 原样保留);
// clear 作废全部(agent_settled)。rebuild 进来的无 id 串永远匹配不上(只能被 clear 作废)——
// 旧格式串只在老测试出现,生产队列全部经 push/rebuild 带 id。
function createSteerLedger() {
  const queue = [];
  const raws = new Map(); // id → 原文
  const ledger = {
    queue,
    push(text) {
      const id = newSteerId();
      const framed = steerFrame(text, id);
      queue.push(framed);
      raws.set(id, text);
      return framed;
    },
    dropLast(framed) {
      if (queue[queue.length - 1] === framed) queue.pop();
    },
    clear() {
      queue.length = 0;
      raws.clear();
    },
    rebuild(framedList) {
      ledger.clear();
      for (const framed of framedList) {
        queue.push(framed);
        const id = steerIdOf(framed);
        if (id) raws.set(id, stripSteerFrame(framed));
      }
      return ledger;
    },
    // 交付判定:id 相等才命中;命中 shift 并返回账本里的原文,不命中 null
    deliver(message) {
      const id = steerIdOf(extractText(message?.content));
      if (!id || !queue.length || id !== steerIdOf(queue[0])) return null;
      const raw = raws.get(id);
      if (raw === undefined) return null;
      queue.shift();
      raws.delete(id);
      return raw;
    },
    get length() {
      return queue.length;
    },
  };
  return ledger;
}

export { STEER_MARK, steerFrame, stripSteerFrame, steerIdOf, newSteerId, createSteerLedger };
