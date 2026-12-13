// concurrency.mjs — 并发原语:cmdLock/inflight 只关心"谁先谁后、谁在途",不懂会话(纯逻辑,零依赖)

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

// TTL 加载缓存：未命中/过期/force 时经 inflight 去重跑 loader 并缓存结果；loader 抛错不落缓存，
// 下次调用重试。原先五处「Map + at + TTL + 在途去重」样板（skills/extensions/packages/skill_usage/
// workspaces/模型表）共用这一份；失败不缓存是各调用方「列表不能挂」兜底的前提。
export function createTtlCache(ms) {
  const store = new Map(); // key -> { at, value }
  const inflight = createInflight();
  return {
    async get(key, loader, { force = false } = {}) {
      const hit = store.get(key);
      if (!force && hit && Date.now() - hit.at < ms) return hit.value;
      const value = await inflight.run(key, loader);
      store.set(key, { at: Date.now(), value });
      return value;
    },
    has(key) {
      return store.has(key);
    },
    delete(key) {
      store.delete(key);
    },
    clear() {
      store.clear();
    },
  };
}

