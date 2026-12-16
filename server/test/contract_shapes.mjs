import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { execSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

// 契约形状测试:对在跑的服务采集各接口响应的「形状」(键集合 + 值类型,剔除具体值),
// 与 test/contract_snapshot.json 比对。重构期间形状变了 = 破坏协议,立刻红。
// 用法:
//   npm test                     # 服务在跑则校验,不在跑则 SKIP(离线也能 npm test)
//   CONTRACT_UPDATE=1 npm test   # 对当前服务重新生成快照(只应在协议评审后用)
// 环境变量:PIBUDDY_CONTRACT_BASE(默认 http://127.0.0.1:8788)、
//          PIBUDDY_CONTRACT_CWD(默认本仓库根)。token 来源:PIBUDDY_CONTRACT_TOKEN / PIBUDDY_TOKEN,\n//          否则读 systemd 用户单元 pibuddy 的环境(与运行中的服务同源,仓库里不留副本)

const BASE = process.env.PIBUDDY_CONTRACT_BASE || 'http://127.0.0.1:8788';
const TOKEN = process.env.PIBUDDY_CONTRACT_TOKEN || process.env.PIBUDDY_TOKEN || systemdToken();
const CWD = process.env.PIBUDDY_CONTRACT_CWD || '/home/sean/.local/learn/pibuddy';
const SNAP = new URL('./contract_snapshot.json', import.meta.url);
const UPDATE = !!process.env.CONTRACT_UPDATE;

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

function systemdToken() {
  try {
    const env = execSync('systemctl --user show pibuddy -p Environment --value', { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] });
    return (env.match(/(?:^|\s)PIBUDDY_TOKEN=(\S+)/) || [])[1] || '';
  } catch {
    return '';
  }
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
  return { status: res.status, shape: shapeOf(json) };
}

test('contract: 接口响应形状与快照一致(服务不可达则 SKIP)', async () => {
  let alive = false;
  try {
    const r = await fetch(`${BASE}/api/health`, { headers: auth() });
    alive = r.ok;
  } catch {
    alive = false;
  }
  if (!alive) {
    console.log(`SKIP contract: ${BASE} 不可达(先启动服务再跑;快照 ${SNAP.pathname.split('/').pop()} 不校验)`);
    return;
  }

  const got = {};
  for (const p of PROBES) got[p.name] = await probe(p);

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
});
