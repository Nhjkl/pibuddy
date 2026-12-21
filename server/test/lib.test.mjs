import test from 'node:test';
import assert from 'node:assert/strict';
import { createCmdLock, createInflight } from '../concurrency.mjs';
import { closeClients, readBody } from '../http.mjs';
import { safeUploadName, uploadMime } from '../upload.mjs';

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

// ---- createSimplifyCache:增量简化缓存 ----

import { simplifyMessage, createSimplifyCache, pickToolImage } from '../messages.mjs';

// ---- simplifyMessage: toolCallInfo 带 title(行即入口的行头,详见 docs/plans/tool-row-entry.md) ----

test('simplifyMessage: toolCallInfo 带 title(command 取首行,read 带工具名前缀),preview 不变', () => {
  const msg = {
    role: 'assistant',
    content: [
      { type: 'thinking', thinking: '看下改动' },
      { type: 'toolCall', id: 'c1', name: 'bash', arguments: { command: 'git diff a.py\n| head' } },
      { type: 'toolCall', id: 'c2', name: 'read', arguments: { path: 'lib/a.dart' } },
      { type: 'text', text: '改好了' },
    ],
    timestamp: 1,
  };
  const out = simplifyMessage(msg);
  assert.deepStrictEqual(out.toolCalls, [
    { id: 'c1', name: 'bash', title: 'git diff a.py', preview: 'git diff a.py\n| head' },
    { id: 'c2', name: 'read', title: 'read: lib/a.dart', preview: 'lib/a.dart' },
  ]);
});

const synth = (n) => {
  const msgs = [];
  for (let i = 0; i < n; i++) {
    const k = i % 3;
    if (k === 0) msgs.push({ role: 'user', content: `问题 ${i} ${'x'.repeat(200)}`, timestamp: i });
    else if (k === 1) msgs.push({
      role: 'assistant',
      content: [
        { type: 'thinking', thinking: '思'.repeat(150) },
        { type: 'toolCall', id: `t${i}`, name: 'bash', arguments: { command: 'ls -la /tmp' } },
        { type: 'text', text: '答'.repeat(300) + i },
      ],
      timestamp: i,
      usage: { input: 1000, cacheRead: 0, cacheWrite: 0, output: 500 },
    });
    else msgs.push({ role: 'toolResult', toolCallId: `t${i - 1}`, toolName: 'bash', content: 'o'.repeat(400), isError: false, timestamp: i });
  }
  return msgs;
};

test('simplifyCache: 输出与全量重算逐条 deep-equal', () => {
  const msgs = synth(300);
  const simplify = createSimplifyCache();
  const cached = simplify(msgs);
  const full = msgs.map(simplifyMessage).filter(Boolean);
  assert.deepStrictEqual(cached, full);
});

test('simplifyCache: 追加+尾条流式增长,稳定条复用同一输出对象', () => {
  const msgs = synth(11); // i=10 → 10%3==1 → 尾条是 assistant(content 为块数组)
  const simplify = createSimplifyCache();
  simplify(msgs);
  const first = simplify(msgs)[0];
  // 流式:尾条文本增长再 GET
  const tail = msgs[10];
  tail.content[2].text += '增长';
  const out2 = simplify(msgs);
  assert.strictEqual(out2.length, 11);
  assert.ok(out2[10].text.endsWith('增长'));
  assert.strictEqual(simplify(msgs)[0], first); // 稳定条输出引用不变(复用)
  // 追加新消息:原尾条固化进缓存,新尾条现算
  msgs.push({ role: 'user', content: '新问题', timestamp: 99 });
  const out3 = simplify(msgs);
  assert.strictEqual(out3.length, 12);
  assert.strictEqual(out3[10].text, tail.content.map((c) => (c.type === 'text' ? c.text : '')).join(''));
});

test('simplifyCache: 中间截断/换对象时正确重建', () => {
  const msgs = synth(6);
  const simplify = createSimplifyCache();
  simplify(msgs);
  msgs.length = 3; // 截断
  assert.strictEqual(simplify(msgs).length, 3);
  msgs[1] = { role: 'user', content: '换掉的消息', timestamp: 1 }; // 中间换对象
  const out = simplify(msgs);
  assert.strictEqual(out.length, 3);
  assert.strictEqual(out[1].text, '换掉的消息');
  assert.deepStrictEqual(out, msgs.map(simplifyMessage).filter(Boolean));
});

// (原「index.mjs 引用的 lib 助手都已导入/导出」静态回归已删:lib.mjs 拆分后不存在,
//  该检查已由 modules_test.mjs 泛化到全部 server/*.mjs)

test("simplifyMessage: toolResult 图片只报 imgs 数量,无图不带字段", () => {
  const withImg = simplifyMessage({
    role: "toolResult", toolCallId: "c1", toolName: "shot", isError: false,
    content: [{ type: "text", text: "截图完成" }, { type: "image", data: "aGk=", mimeType: "image/png" }, { type: "image", data: "aGk=" }],
  });
  assert.equal(withImg.imgs, 2);
  assert.ok(!("data" in withImg), "不允许内联图片字节");
  const noImg = simplifyMessage({ role: "toolResult", toolCallId: "c2", toolName: "ls", content: [{ type: "text", text: "ok" }] });
  assert.ok(!("imgs" in noImg), "无图不带 imgs(保持 simplify 缓存输出稳定)");
});

test("pickToolImage: 按 toolCallId+idx 抽图,mime 魔数判定,越界/无匹配回 null", () => {
  const jpegB64 = Buffer.from([0xff, 0xd8, 0xff, 0xe0]).toString("base64");
  const pngB64 = Buffer.from([0x89, 0x50, 0x4e, 0x47]).toString("base64");
  const msgs = [
    { role: "assistant", content: [{ type: "toolCall", id: "c9" }] },
    { role: "toolResult", toolCallId: "c9", toolName: "shot", content: [{ type: "image", data: jpegB64 }, { type: "image", data: pngB64 }] },
  ];
  const j = pickToolImage(msgs, "c9", 0);
  assert.ok(Buffer.isBuffer(j.buffer) && j.mime === "image/jpeg");
  const p = pickToolImage(msgs, "c9", 1);
  assert.equal(p.mime, "image/png"); // 无 mimeType 时魔数兜底
  assert.equal(pickToolImage(msgs, "c9", 5), null, "越界");
  assert.equal(pickToolImage(msgs, "nope", 0), null, "无匹配");
  const typed = pickToolImage([{ role: "toolResult", toolCallId: "x", content: [{ type: "image", data: pngB64, mimeType: "image/webp" }] }], "x", 0);
  assert.equal(typed.mime, "image/webp", "块自带 mimeType 优先");
});

test("index.mjs 不在 dispose() 返回值上直接链 .catch(SDK dispose 返回 undefined,曾崩进程)", async () => {
  const { readFileSync } = await import("node:fs");
  const idx = readFileSync(new URL("../index.mjs", import.meta.url), "utf8");
  // dispose 调用点必须用 ?. 或裸调/await,不得直接链任何方法(promise 或否)
  const bad = [...idx.matchAll(/dispose\(\)\s*\.\s*(\w+)/g)].map((m) => `dispose().${m[1]}`);
  assert.deepEqual(bad, [], "dispose() 后直接链方法会在 undefined 上炸(SDK dispose 非 promise)");
});

test("closeClients: 逐个 end 全部客户端流并清空;个别 end 抛错不影响其他(删会话不留僵尸连接)", () => {
  const entry = { clients: new Set() };
  const made = [];
  for (let i = 0; i < 3; i++) {
    const res = {
      ended: false,
      end() {
        this.ended = true;
        if (i === 1) throw new Error("socket already destroyed");
      },
    };
    made.push(res);
    entry.clients.add(res);
  }
  closeClients(entry);
  assert.deepEqual(made.map((r) => r.ended), [true, true, true], "抛错的那个之后仍要 end 下一个");
  assert.equal(entry.clients.size, 0);
  closeClients(entry); // 空集合幂等
});

test("卸载路径(DELETE/sweeper)统一走 sessions.unloadEntry/closeClients;会话 /events 心跳刷新 used(挂机不被 TTL 回收)", async () => {
  const { readFileSync } = await import("node:fs");
  const read = (f) => readFileSync(new URL(`../${f}`, import.meta.url), "utf8");
  const idx = read("index.mjs");
  const sro = read("session_routes.mjs");
  const ws = read("workspaces.mjs");
  const core = read("sessions.mjs");
  // 断流统一走 closeClients:unloadEntry 一处(DELETE / sweeper 都经它);任何文件不得手写 clients end 循环
  const cc = (core.match(/closeClients\(/g) || []).length;
  assert.ok(cc >= 1, `sessions.mjs 里 closeClients( 调用应 ≥1 处(unloadEntry),实际 ${cc}`);
  assert.ok(!/for \(const res of \w+\.clients\) res\.end\(\)/.test(idx + sro + ws + core), "手写循环已由 closeClients 取代");
  // DELETE / sweeper 两条回收路径都经由 unloadEntry
  assert.ok(/unloadEntry\(/.test(sro), "session_routes DELETE 要走 unloadEntry");
  assert.ok(
    /onHeartbeat:\s*\(\)\s*=>\s*touch\(entry\)/.test(sro),
    "会话 SSE 心跳回调里要 touch(entry):连着的客户端 = 在用(openSse onHeartbeat)",
  );
});
test('safeUploadName: 保留中文与扩展名,去掉分隔符/控制字符/空白,不允许隐藏文件', () => {
  assert.equal(safeUploadName('需求文档 v2.pdf'), '需求文档_v2.pdf');
  assert.equal(safeUploadName('a/b\\c.txt'), 'a_b_c.txt');
  assert.equal(safeUploadName('x\u0000y\n\t z.md'), 'xy_z.md');
  assert.equal(safeUploadName('..\\..\\etc\\passwd'), '.._etc_passwd'); // 分隔符先变 _,不可能是路径遍历
  assert.equal(safeUploadName('.bashrc'), 'bashrc');
  assert.equal(safeUploadName('  '), 'file');
  assert.equal(safeUploadName(undefined), 'file');
  const long = '很'.repeat(200) + '.pdf';
  const cut = safeUploadName(long);
  assert.ok(cut.length <= 120, `超长名要截到 120,实际 ${cut.length}`);
  assert.ok(cut.endsWith('.pdf'), '截断后保住扩展名');
});

test('uploadMime: 图片内联类型、常见文档类型、未知走 octet-stream', () => {
  assert.equal(uploadMime('a.JPG'), 'image/jpeg');
  assert.equal(uploadMime('/tmp/pibuddy/x-y报告.PDF'), 'application/pdf');
  assert.equal(uploadMime('data.csv'), 'text/csv');
  assert.equal(uploadMime('archive.bin'), 'application/octet-stream');
  assert.equal(uploadMime('noext'), 'application/octet-stream');
});

test('readBody: limit 按字节判不按字符(CJK 一字 3 字节),多字节 JSON 跨块解析无损', async () => {
  // 喂法仿真实流:Buffer 块;这里把「你」的 3 个 UTF-8 字节单独拆一块,证明拼接按字节重组
  const chunksOf = () => [
    Buffer.from('{"text":"', 'utf8'),
    Buffer.from([0xe4, 0xbd, 0xa0]), // 你
    Buffer.from('好"}', 'utf8'),
  ];
  const feed = (chunks, limit) => {
    const req = { destroy() {} };
    req.on = (ev, cb) => {
      if (ev === 'data') queueMicrotask(() => { for (const c of chunks) cb(c); });
      if (ev === 'end') queueMicrotask(cb);
      return req;
    };
    return readBody(req, limit);
  };
  // '{"text":"你好"}' = 13 个字符 / 17 字节:limit 15 卡在字符数与字节数之间,
  // 按字符数的旧实现会放行(13 < 15),按字节必须拒绝
  await assert.rejects(feed(chunksOf(), 15), /payload too large/);
  assert.deepEqual(await feed(chunksOf(), 17), { text: '你好' }); // 恰好卡在字节上限:多字节往返无损
});
