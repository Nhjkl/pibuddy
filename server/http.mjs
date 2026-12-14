// http.mjs — HTTP 基础设施:JSON 响应 / 鉴权 / 请求体 / SSE 附着样板 / 会话断流
// 无状态、不持有会话表;token 由调用方显式传入。
import { liteEvent } from "./messages.mjs";

// 回 JSON 包;返回 true 让路由链能一行收尾:`if (path === x) return send(res, 200, {...})`
export function send(res, code, obj) {
  const body = JSON.stringify(obj);
  res.writeHead(code, {
    "content-type": "application/json; charset=utf-8",
    "access-control-allow-origin": "*",
  });
  res.end(body);
  return true;
}

export function authorized(req, url, token) {
  // EventSource (H5 client) cannot set headers — accept ?token= as well
  return req.headers.authorization === `Bearer ${token}` || url.searchParams.get("token") === token;
}

export function readBody(req, limit = 1024 * 1024) {
  return new Promise((resolve, reject) => {
    let data = "";
    req.on("data", (c) => {
      data += c;
      if (data.length > limit) {
        reject(new Error("payload too large"));
        req.destroy();
        return;
      }
    });
    req.on("end", () => {
      try {
        resolve(data ? JSON.parse(data) : {});
      } catch {
        // 坏 JSON 不吞成 {}(会把缺参数误报成别的 4xx):抛带 code 的错误,由入口统一映射 400
        const err = new Error("invalid json");
        err.code = "EBADJSON";
        reject(err);
      }
    });
    req.on("error", reject);
  });
}

// SSE 附着样板:统一头/心跳/断开清理。hello 先写再 onAttach(客户端收到 hello 时
// 一定已登记,首个事件不丢);onHeartbeat 里做 touch 之类续命(会话流的心跳即活跃);heartbeatMs 0 = 不心跳(一次性快照流)
export const SSE_HEADERS = {
  "content-type": "text/event-stream",
  "cache-control": "no-cache",
  connection: "keep-alive",
  "access-control-allow-origin": "*",
};

export function openSse(req, res, { hello, onAttach, onHeartbeat, onDetach, heartbeatMs = 15000 }) {
  res.writeHead(200, SSE_HEADERS);
  if (hello !== undefined) res.write(`data: ${JSON.stringify(hello)}\n\n`);
  const hb = heartbeatMs > 0 ? setInterval(() => {
    onHeartbeat?.();
    res.write(": hb\n\n");
  }, heartbeatMs) : null;
  onAttach?.();
  req.on("close", () => {
    clearInterval(hb);
    onDetach?.();
  });
}

/// seq 门协议广播:obj.seq = ++holder.seq 后写给 holder.clients(会话流与脚本
/// 运行流共用;客户端按 lastSeq 丢弃快照已含的旧事件,重连重放免疫)。写失败
/// 静默:断开的 res 由 openSse 的 onDetach 摘除。
/// 挂了 res.lite 的订阅者(简洁模式)只收 liteEvent 过滤后的事件;seq 对所有订阅者一致
export function broadcastSeq(holder, obj) {
  obj.seq = ++holder.seq;
  const line = `data: ${JSON.stringify(obj)}\n\n`;
  let lite; // 惰性:有简洁订阅者才算一次;null = 整条不发
  for (const res of holder.clients) {
    try {
      if (res.lite) {
        if (lite === undefined) {
          const f = liteEvent(obj);
          lite = f && `data: ${JSON.stringify(f)}\n\n`;
        }
        if (lite) res.write(lite);
      } else {
        res.write(line);
      }
    } catch {}
  }
}

export function readRaw(req, limit) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    req.on("data", (c) => {
      size += c.length;
      if (size > limit) {
        reject(new Error("payload too large"));
        req.destroy();
        return;
      }
      chunks.push(c);
    });
    req.on("end", () => resolve(Buffer.concat(chunks)));
    req.on("error", reject);
  });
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
