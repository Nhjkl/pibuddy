import test from 'node:test';
import assert from 'node:assert/strict';
import { createCmdLock, createInflight } from '../lib.mjs';

const delay = (ms) => new Promise((r) => setTimeout(r, ms));

test('cmdLock: 同 key 严格 FIFO，前序慢也不插队', async () => {
  const lock = createCmdLock();
  const log = [];
  const p1 = lock.run('s1', async () => {
    await delay(30);
    log.push('a');
    return 1;
  });
  const p2 = lock.run('s1', () => {
    log.push('b');
    return 2;
  });
  const p3 = lock.run('s1', () => log.push('c'));
  assert.deepEqual(await Promise.all([p1, p2, p3]), [1, 2, 3]);
  assert.deepEqual(log, ['a', 'b', 'c']);
});

test('cmdLock: 不同 key 互不阻塞', async () => {
  const lock = createCmdLock();
  const order = [];
  const slow = lock.run('s1', async () => {
    await delay(30);
    order.push('slow');
  });
  const fast = lock.run('s2', () => order.push('fast'));
  await Promise.all([slow, fast]);
  assert.deepEqual(order, ['fast', 'slow']);
});

test('cmdLock: 前序失败不毒化后续', async () => {
  const lock = createCmdLock();
  await assert.rejects(
    lock.run('s1', async () => {
      throw new Error('boom');
    }),
    /boom/,
  );
  const r = await lock.run('s1', () => 'ok');
  await new Promise((r2) => setImmediate(r2));
  assert.equal(r, 'ok');
  assert.equal(lock.pending('s1'), false);
});

test('cmdLock: run 期间 pending 为 true，结束后 false', async () => {
  const lock = createCmdLock();
  let inside = false;
  let outside;
  const p = lock.run('k', async () => {
    inside = lock.pending('k');
  });
  outside = lock.pending('k');
  await p;
  await new Promise((r) => setImmediate(r));
  assert.equal(inside, true);
  assert.equal(outside, true);
  assert.equal(lock.pending('k'), false);
});

test('inflight: 并发同 key 只执行一次，共享结果', async () => {
  const inf = createInflight();
  let calls = 0;
  const fn = async () => {
    calls++;
    await delay(20);
    return 'res';
  };
  const [a, b, c] = await Promise.all([inf.run('k', fn), inf.run('k', fn), inf.run('k', fn)]);
  assert.equal(calls, 1);
  assert.equal(a, 'res');
  assert.equal(b, 'res');
  assert.equal(c, 'res');
  assert.equal(inf.pending('k'), false);
});

test('inflight: settle 后再次调用会重新执行', async () => {
  const inf = createInflight();
  let calls = 0;
  await inf.run('k', () => ++calls);
  await inf.run('k', () => ++calls);
  assert.equal(calls, 2);
});

test('inflight: 失败共享给并发调用者，且清除 key 可重试', async () => {
  const inf = createInflight();
  let calls = 0;
  const boom = () =>
    inf.run('k', async () => {
      calls++;
      throw new Error('fail-' + calls);
    });
  const [e1, e2] = await Promise.allSettled([boom(), boom()]);
  assert.equal(calls, 1);
  assert.equal(e1.status, 'rejected');
  assert.equal(e2.status, 'rejected');
  assert.match(e1.reason.message, /fail-1/);
  assert.match(e2.reason.message, /fail-1/);
  const ok = await inf.run('k', () => 'recovered');
  assert.equal(ok, 'recovered');
});
