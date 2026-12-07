import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

// 结构无关的静态回归测试:扫描 server/*.mjs(顶层全部模块),不绑定单个文件名。
// 重构(拆分/搬移)时这些测试不改也应该继续成立;若某步重构改变了不变量本身,
// 必须连同对应的行为测试一起补上才能改这里。

const SERVER_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const files = fs
  .readdirSync(SERVER_DIR)
  .filter((f) => f.endsWith('.mjs'))
  .sort();
const read = (f) => fs.readFileSync(path.join(SERVER_DIR, f), 'utf8');

// ---- 导出解析:export function/const/let/var/class NAME + export { a, b as c } [from "…"] ----
function exportsOf(src) {
  const names = new Set();
  for (const m of src.matchAll(/(?:^|\n)export\s+(?:async\s+)?function\s+(\w+)/g)) names.add(m[1]);
  for (const m of src.matchAll(/(?:^|\n)export\s+(?:const|let|var|class)\s+(\w+)/g)) names.add(m[1]);
  for (const m of src.matchAll(/(?:^|\n)export\s*\{([^}]*)\}/g)) {
    for (const part of m[1].split(',')) {
      const n = part.trim().split(/\s+as\s+/).pop().trim();
      if (n) names.add(n);
    }
  }
  return names;
}

// ---- 导入解析:import { a, b as c } from "./x.mjs"(只看本地相对导入) ----
function importsOf(src) {
  const out = new Map(); // 模块文件名 -> Set(导入名)
  for (const m of src.matchAll(/import\s*\{([^}]+)\}\s*from\s*"\.\/([^"]+)"/g)) {
    const set = out.get(m[2]) || new Set();
    for (const part of m[1].split(',')) {
      const n = part.trim().split(/\s+as\s+/).pop().trim();
      if (n) set.add(n);
    }
    out.set(m[2], set);
  }
  return out;
}

const EXPORTS = new Map(files.map((f) => [f, exportsOf(read(f))]));

test('server 模块:本地 import 的名字必须被目标模块导出(防改名/漏导出/幽灵依赖)', () => {
  for (const f of files) {
    const src = read(f);
    for (const [target, names] of importsOf(src)) {
      assert.ok(
        fs.existsSync(path.join(SERVER_DIR, target)),
        `${f} 导入的 ./${target} 不存在`,
      );
      const exp = EXPORTS.get(target) || new Set();
      for (const n of names)
        assert.ok(exp.has(n), `${f} 从 ./${target} 导入了未导出的 ${n}`);
    }
  }
});

// 全局/本地标识符,不算"调用了别处导出":内置 + node 前缀 + 各文件首行可用 ignore 指令豁免
const GLOBALS = new Set([
  'process', 'console', 'Buffer', 'URL', 'URLSearchParams', 'fetch', 'Response',
  'setTimeout', 'clearTimeout', 'setInterval', 'clearInterval', 'queueMicrotask',
  'Date', 'Math', 'JSON', 'Object', 'Array', 'Map', 'Set', 'Promise', 'Error',
  'Number', 'String', 'Boolean', 'RegExp', 'Symbol', 'globalThis', 'undefined',
]);

function localDefs(src) {
  const names = new Set();
  for (const m of src.matchAll(/(?:^|\n)\s*(?:async\s+)?function\s*\*?\s*(\w+)/g)) names.add(m[1]);
  for (const m of src.matchAll(/(?:^|\n)\s*(?:const|let|var|class)\s+(\w+)/g)) names.add(m[1]);
  for (const m of src.matchAll(/(?:^|\n)\s*(?:const|let|var)\s*\{([^}]+)\}/g)) {
    for (const part of m[1].split(',')) {
      const n = part.trim().split(/\s*:\s*/).pop().split(/\s*=\s*/)[0].trim();
      if (n) names.add(n);
    }
  }
  return names;
}

function ignoreNames(src) {
  // 文件首行指令:// modules-test: ignore 名字1,名字2
  const m = /(?:^|\n)\/\/\s*modules-test:\s*ignore\s+([^\n]*)/.exec(src);
  return m ? new Set(m[1].split(',').map((s) => s.trim()).filter(Boolean)) : new Set();
}

test('server 模块:调用别的模块导出的函数必须显式导入(toolPreview 崩溃回归,泛化到全仓)', () => {
  for (const f of files) {
    const src = read(f);
    const known = new Set([...GLOBALS, ...localDefs(src), ...ignoreNames(src)]);
    for (const [, names] of importsOf(src)) for (const n of names) known.add(n);
    for (const [g, exp] of EXPORTS) {
      if (g === f) continue;
      for (const n of exp) {
        if (known.has(n)) continue;
        const called = new RegExp(`(?<![\\w.$])${n}\\s*\\(`).test(src);
        assert.ok(!called, `${f} 调用了 ${g} 导出的 ${n} 但既未定义也未导入`);
      }
    }
  }
});

test('server 模块:dispose() 返回值不链任何方法(SDK dispose 非 promise,曾崩进程);卸载不手写 clients 循环', () => {
  // closeClients 自己的实现文件就是那个循环,豁免;其它文件出现即回退
  // project_scripts.mjs 的 attach() 有自己的 SSE 订阅面(run.clients),不归会话 closeClients 管
  const ccOwners = files.filter((f) => EXPORTS.get(f).has('closeClients') || f.endsWith('project_scripts.mjs'));
  for (const f of files) {
    const src = read(f);
    const bad = [...src.matchAll(/dispose\(\)\s*\.\s*(\w+)/g)].map((m) => `dispose().${m[1]}`);
    assert.deepEqual(bad, [], `${f}: dispose() 后直接链方法会在 undefined 上炸(dispose 可能返回 undefined);可用 await 或 ?. 防护`);
    if (ccOwners.includes(f)) continue;
    assert.ok(
      !/for\s*\((?:const|let)\s+\w+\s+of\s+\w+\.clients\)\s*\{?\s*(?:try\s*\{)?\s*\w+\.end\(\)/.test(src),
      `${f}: 手写 clients 结束循环已由 closeClients 取代,勿回退`,
    );
  }
});
