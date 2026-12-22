import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { randomBytes } from 'node:crypto';
import { spawn, execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

// 契约形状测试:对各接口响应采集「形状」(键集合 + 值类型,剔除具体值),与 test/contract_snapshot.json
// 比对。重构期间形状变了 = 破坏协议,立刻红。两种运行模式:
//   npm test                  # 默认自起一个临时实例(随机空闲端口 + 随机 token),对它校验;
//                             # 不要求任何在跑的服务,起不来就是 fail(无 SKIP)
//   PIBUDDY_CONTRACT_BASE=<url> npm test   # 对指定实例(如线上实例)校验;
//                             # token 取 PIBUDDY_CONTRACT_TOKEN / PIBUDDY_TOKEN,都没设则 fail
//   CONTRACT_UPDATE=1 npm test  # 重新生成快照(对临时实例或指定 BASE 均可;只应在协议评审后用)
// 其它环境变量:PIBUDDY_CONTRACT_CWD(探针 cwd,默认本仓库根)。
// 注意:按命令行模式杀进程(pkill -f 之类)会误杀生产实例,这里只对自持的子进程句柄按 PID 发信号。

const SERVER_DIR = fileURLToPath(new URL('../', import.meta.url)); // server/ 目录(spawn cwd)
const CWD = process.env.PIBUDDY_CONTRACT_CWD || '/home/sean/.local/learn/pibuddy';
const SNAP = new URL('./contract_snapshot.json', import.meta.url);
const UPDATE = !!process.env.CONTRACT_UPDATE;
// 上传目录与 upload.mjs 的 UPLOAD_DIR 同值(只用于清理路径前缀校验,不 import 服务端模块)
const UPLOAD_DIR = path.join(os.tmpdir(), 'pibuddy');

let BASE = '';
let TOKEN = '';

function shapeOf(v, depth = 0) {
  if (v === null) return 'null';
  const t = typeof v;
  if (t !== 'object') return t;
  if (Array.isArray(v)) {
    if (depth >= 5 || v.length === 0) return 'array';
    const seen = new Map(); // json -> shape(去重)
    for (const e of v.slice(0, 5)) {
      const s = shapeOf(e, depth + 1);
      seen.set(JSON.stringify(s), s);
    }
    const uniq = [...seen.entries()].sort((a, b) => (a[0] < b[0] ? -1 : 1)).map((e) => e[1]);
    return uniq.length === 1 ? ['array', uniq[0]] : ['array', { oneOf: uniq }];
  }
  const o = {};
  for (const k of Object.keys(v).sort()) o[k] = shapeOf(v[k], depth + 1);
  return o;
}

// 形状比对:快照里的裸 "array" 表示采快照时该列表为空,只要求 live 仍是数组
// (空列表的 "array" 或带元素形状的 ["array", …] 都算过);
// 快照本身是 ["array", <元素形状>] 时仍逐位严格匹配,元素形状仍是契约的一部分
function shapeMatches(got, want) {
  if (want === 'array') return got === 'array' || (Array.isArray(got) && got[0] === 'array');
  if (Array.isArray(want)) {
    return (
      Array.isArray(got) &&
      want.length === got.length &&
      want.every((w, i) => shapeMatches(got[i], w))
    );
  }
  if (want !== null && typeof want === 'object') {
    if (got === null || typeof got !== 'object' || Array.isArray(got)) return false;
    const wk = Object.keys(want);
    return (
      wk.length === Object.keys(got).length &&
      wk.every((k) => k in got && shapeMatches(got[k], want[k]))
    );
  }
  return want === got;
}

const auth = (withToken = true) => (withToken ? { authorization: `Bearer ${TOKEN}` } : {});

// ---------- 临时实例(默认模式):spawn index.mjs → 等 /api/health 就绪 → 用完按句柄收尾 ----------

function freePort() {
  return new Promise((resolve, reject) => {
    const srv = net.createServer();
    srv.listen(0, '127.0.0.1', () => {
      const port = srv.address().port;
      srv.close(() => resolve(port));
    });
    srv.on('error', reject);
  });
}

// 子进程输出留底(打印时截尾 8KB):就绪超时/提前退出时随错误一起打出来,便于定位
function tailLogs(logs) {
  return logs.join('').slice(-8192);
}

async function stopTemp(child) {
  if (!child || child.exitCode !== null || child.signalCode !== null) return;
  const exited = new Promise((resolve) => child.once('exit', resolve));
  child.kill('SIGTERM');
  const killer = setTimeout(() => child.kill('SIGKILL'), 3000); // 兜底:SIGTERM 3s 不退则强杀
  try {
    await exited;
  } finally {
    clearTimeout(killer);
  }
}

async function waitReady(base, token, child, logs) {
  const deadline = Date.now() + 60_000;
  while (Date.now() < deadline) {
    if (child.exitCode !== null || child.signalCode !== null) {
      throw new Error(`临时实例提前退出(code=${child.exitCode} signal=${child.signalCode})\n--- 子进程输出(截尾)---\n${tailLogs(logs)}`);
    }
    try {
      const r = await fetch(`${base}/api/health`, {
        headers: { authorization: `Bearer ${token}` },
        signal: AbortSignal.timeout(1000),
      });
      if (r.ok) return;
    } catch {
      // 尚未 listen,继续轮询
    }
    await new Promise((r) => setTimeout(r, 200));
  }
  throw new Error(`临时实例 60s 未就绪(${base}/api/health)\n--- 子进程输出(截尾)---\n${tailLogs(logs)}`);
}

async function resolveTarget() {
  const baseEnv = process.env.PIBUDDY_CONTRACT_BASE;
  if (baseEnv) {
    // 外部实例模式:地址与 token 全部来自环境,这里不 spawn 任何进程
    const token = process.env.PIBUDDY_CONTRACT_TOKEN || process.env.PIBUDDY_TOKEN || '';
    if (!token) {
      throw new Error('PIBUDDY_CONTRACT_BASE 已设:须同时设 PIBUDDY_CONTRACT_TOKEN 或 PIBUDDY_TOKEN 提供该实例的 token');
    }
    return { base: baseEnv, token, child: null };
  }
  // 自起模式:随机空闲端口 + 随机 token,不触碰任何在跑的服务
  const token = randomBytes(16).toString('hex');
  const port = await freePort();
  const child = spawn(process.execPath, ['index.mjs'], {
    cwd: SERVER_DIR,
    env: { ...process.env, PIBUDDY_HOST: '127.0.0.1', PIBUDDY_PORT: String(port), PIBUDDY_TOKEN: token },
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  const logs = [];
  child.stdout.on('data', (d) => logs.push(d));
  child.stderr.on('data', (d) => logs.push(d));
  const base = `http://127.0.0.1:${port}`;
  try {
    await waitReady(base, token, child, logs);
  } catch (e) {
    await stopTemp(child);
    throw e;
  }
  return { base, token, child };
}

const PROBES = [
  { name: 'GET /api/health', method: 'GET', path: '/api/health' },
  { name: 'GET /api/models (无 token → 401)', method: 'GET', path: '/api/models', noAuth: true },
  { name: 'GET /api/version', method: 'GET', path: '/api/version' },
  { name: 'GET /api/models', method: 'GET', path: '/api/models' },
  { name: 'GET /api/mcp', method: 'GET', path: '/api/mcp' },
  { name: 'GET /api/overview', method: 'GET', path: `/api/overview?cwd=${encodeURIComponent(CWD)}` },
  // 重启后补:/api/overview 探针(新服务才有此接口;现在加会让对旧在跑实例的校验红)
  { name: 'GET /api/fs', method: 'GET', path: `/api/fs?path=${encodeURIComponent('/tmp')}` },
  { name: 'GET /api/skills', method: 'GET', path: `/api/skills?cwd=${encodeURIComponent(CWD)}` },
  { name: 'GET /api/workspaces', method: 'GET', path: '/api/workspaces?recent=[]' },
  { name: 'GET /api/sessions', method: 'GET', path: `/api/sessions?cwd=${encodeURIComponent(CWD)}` },
  { name: 'GET /api/sessions/:id/messages (未加载 → 404)', method: 'GET', path: '/api/sessions/__contract_nope__/messages' },
  { name: 'POST /api/sessions/:id/message (未加载 → 404)', method: 'POST', path: '/api/sessions/__contract_nope__/message', body: { text: 'x' } },
  { name: 'POST /api/sessions/:id/ui_response (未加载 → 404)', method: 'POST', path: '/api/sessions/__contract_nope__/ui_response', body: { id: 'x', value: 'y' } },
  { name: 'POST /api/sessions/:id/abort (未加载 → 404)', method: 'POST', path: '/api/sessions/__contract_nope__/abort' },
  { name: 'POST /api/sessions/:id/rename (未加载 → 404)', method: 'POST', path: '/api/sessions/__contract_nope__/rename', body: { name: 'x' } },
  { name: 'DELETE /api/sessions/:id/queue (未加载 → 404)', method: 'DELETE', path: '/api/sessions/__contract_nope__/queue?index=0' },
  { name: 'GET /api/sessions/:id/events (未加载 → 404)', method: 'GET', path: '/api/sessions/__contract_nope__/events' },
  // 现状:pin 缺 cwd 时 path.resolve("") → 服务端 cwd 放行 200(不修改此行为);
  // 探测用 pinned:false 摘除不存在的目录 → 无副作用地拿到同一响应形状
  { name: 'POST /api/workspaces/pin (pinned:false → 200)', method: 'POST', path: '/api/workspaces/pin', body: { cwd: '/tmp/__contract_probe_nope__', pinned: false } },
  { name: 'POST /api/workspaces/hide (hidden:false → 200)', method: 'POST', path: '/api/workspaces/hide', body: { cwd: '/tmp/__contract_probe_nope__', hidden: false } },
  // worktree 五连:repo 指向 test 体内现建的临时 git repo(模块级无法预知路径,测试里回填);
  // POST create 真建一个 worktree、rename 探针把它改成 <名>-r、merge 探针合并回主检出
  // (新 wt 无新提交 → Already up to date)、remove 探针再删掉,全程不碰真实仓库
  { name: 'GET /api/worktrees', method: 'GET', path: '' },
  { name: 'POST /api/worktrees', method: 'POST', path: '/api/worktrees', body: {} },
  { name: 'POST /api/worktrees/rename', method: 'POST', path: '/api/worktrees/rename', body: {} },
  { name: 'POST /api/worktrees/merge', method: 'POST', path: '/api/worktrees/merge', body: {} },
  { name: 'POST /api/worktrees/remove', method: 'POST', path: '/api/worktrees/remove', body: {} },
  { name: 'POST /api/upload', method: 'POST', path: '/api/upload?name=contract-probe.txt', raw: 'pibuddy contract probe' },
  { name: 'GET /api/file (白名单外 → 404)', method: 'GET', path: '/api/file?path=/etc/hostname' },
  { name: 'GET /api/toolimg (未加载会话 → 404)', method: 'GET', path: '/api/toolimg/__contract_nope__/x' },
  { name: 'GET /api/nope (未知接口 → 404)', method: 'GET', path: '/api/nope' },
  { name: 'GET /nope (非 /api → 404)', method: 'GET', path: '/nope' },
];

async function probe(p) {
  const headers = { ...auth(!p.noAuth) };
  const init = { method: p.method, headers };
  if (p.body !== undefined) {
    headers['content-type'] = 'application/json';
    init.body = JSON.stringify(p.body);
  } else if (p.raw !== undefined) {
    init.body = p.raw;
  }
  const res = await fetch(`${BASE}${p.path}`, init);
  let json;
  try {
    json = await res.json();
  } catch {
    json = '(non-json)';
  }
  // json 原值随形状一起返回:/api/upload 的清理要用到响应里的 path(形状比对只用 status+shape)
  return { status: res.status, shape: shapeOf(json), json };
}

test('contract: 接口响应形状与快照一致(默认对自起临时实例校验)', async () => {
  const { base, token, child } = await resolveTarget();
  BASE = base;
  TOKEN = token;
  let uploadPath = ''; // /api/upload 落在临时目录的探测文件路径(响应里有才清理)
  let wtRepo = ''; // worktree 探针的临时 git repo(try 内赋值,finally 清理用)
  let wtRoot = ''; // 临时 repo 的 -wt 目录(worktree 落点,一并清理)
  try {
    // worktree 探针的临时 git repo:现建现删,三条探针的路径/body 在此回填
    wtRepo = fs.mkdtempSync(path.join(os.tmpdir(), 'contract-wt-'));
    wtRoot = wtRepo + '-wt';
    execFileSync('git', ['init', '-q'], { cwd: wtRepo });
    execFileSync('git', ['-c', 'user.email=t@t', '-c', 'user.name=t', 'commit', '--allow-empty', '-m', 'init'], { cwd: wtRepo });
    PROBES.find((p) => p.name === 'GET /api/worktrees').path = `/api/worktrees?repo=${encodeURIComponent(wtRepo)}`;
    PROBES.find((p) => p.name === 'POST /api/worktrees').body = { repo: wtRepo };
    const wtMergeProbe = PROBES.find((p) => p.name === 'POST /api/worktrees/merge');
    const wtRemoveProbe = PROBES.find((p) => p.name === 'POST /api/worktrees/remove');

    const results = {}; // 全量结果(json 只供清理用,不进快照/比对)
    for (const p of PROBES) {
      results[p.name] = await probe(p);
      // merge/remove 探针的 name 取自 create 响应(创建名带随机后缀,静态列表写不了);
      // rename 探针把它改成 <名>-r,后续 merge/remove 都用改名后的名
      if (p.name === 'POST /api/worktrees' && typeof results[p.name].json?.name === 'string') {
        const created = results[p.name].json.name;
        PROBES.find((q) => q.name === 'POST /api/worktrees/rename').body = { repo: wtRepo, name: created, newName: created + '-r' };
        wtMergeProbe.body = { repo: wtRepo, name: created + '-r' };
        wtRemoveProbe.body = { repo: wtRepo, name: created + '-r' };
      }
    }
    const got = {};
    for (const name of Object.keys(results)) got[name] = { status: results[name].status, shape: results[name].shape };

    // 探测文件清理:/api/upload 响应带 path 时删掉它,/tmp/pibuddy 不留残留;
    // 拿不到 path(如形状变化导致字段缺失)则跳过清理,该文件由 upload.mjs 的 48h TTL 兜底回收
    const upJson = results['POST /api/upload']?.json;
    if (upJson && typeof upJson.path === 'string' && upJson.path.startsWith(UPLOAD_DIR + path.sep)) {
      uploadPath = upJson.path;
    }

    if (UPDATE) {
      fs.writeFileSync(SNAP, JSON.stringify(got, null, 2) + '\n');
      console.log(`contract snapshot updated: ${PROBES.length} probes -> ${fileURLToPath(SNAP)}`);
      return;
    }

    const want = JSON.parse(fs.readFileSync(SNAP, 'utf8'));
    const missing = Object.keys(want).filter((k) => !(k in got));
    const extra = Object.keys(got).filter((k) => !(k in want));
    assert.deepEqual({ missing, extra }, { missing: [], extra: [] }, '探测清单与快照不一致(接口增删后请 CONTRACT_UPDATE=1 重新生成并评审)');

    for (const name of Object.keys(want)) {
      assert.ok(
        shapeMatches(got[name], want[name]),
        `契约形状变了: ${name}\n  期望 ${JSON.stringify(want[name])}\n  实际 ${JSON.stringify(got[name])}\n  若协议变更已评审,用 CONTRACT_UPDATE=1 npm test 重新生成快照`,
      );
    }
  } finally {
    await stopTemp(child);
    if (uploadPath) await fs.promises.rm(uploadPath, { force: true }).catch(() => {});
    // worktree 探针现场:临时 repo 与它的 -wt 目录一并清掳(remove 探针已删 worktree 本体;分支在临时 repo 的 .git 里,随目录一起消失)
    if (wtRoot) fs.rmSync(wtRoot, { recursive: true, force: true });
    if (wtRepo) fs.rmSync(wtRepo, { recursive: true, force: true });
  }
});
