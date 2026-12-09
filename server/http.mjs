// http.mjs — HTTP 基础设施:JSON 响应 / 鉴权 / 请求体 / 会话 SSE 断流
//
// 从 index.mjs(send/authorized/readBody/readRaw)与 lib.mjs(closeClients)拆出。
// 无状态、不持有会话表;token 由调用方显式传入(config 收拢前的最小改动)。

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
        // 坏 JSON 不再吞成 {}(会让缺参数误报成别的 4xx):拋带 code 的错误,由入口统一映射 400
        const err = new Error("invalid json");
        err.code = "EBADJSON";
        reject(err);
      }
    });
    req.on("error", reject);
  });
}

// SSE 附着样板:统一头/心跳/断开清理。hello 先写再 onAttach(与旧行为一致:客户端收到 hello 时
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
