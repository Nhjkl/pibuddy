// concurrency.mjs — 并发原语(纯逻辑,零依赖,可单测)
//
// 从 lib.mjs 拆出:cmdLock/inflight 只关心"谁先谁后、谁在途",不懂会话。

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
