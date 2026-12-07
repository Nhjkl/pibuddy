// http.mjs — HTTP 基础设施:JSON 响应 / 鉴权 / 请求体 / 会话 SSE 断流
//
// 从 index.mjs(send/authorized/readBody/readRaw)与 lib.mjs(closeClients)拆出。
// 无状态、不持有会话表;token 由调用方显式传入(config 收拢前的最小改动)。

export function send(res, code, obj) {
  const body = JSON.stringify(obj);
  res.writeHead(code, {
    "content-type": "application/json; charset=utf-8",
    "access-control-allow-origin": "*",
  });
  res.end(body);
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
        resolve({});
      }
    });
    req.on("error", reject);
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
