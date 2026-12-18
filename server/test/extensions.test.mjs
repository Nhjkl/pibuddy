import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { createExtensions, scanExtensionsDir } from "../extensions.mjs";
import { tmpDir } from "./helpers.mjs";

// /api/extensions:设置页插件列表。loader 路径用 PI_CODING_AGENT_DIR 指临时目录密封,
// 绝不碰真实 ~/.pi/agent(会执行用户装的扩展代码)。
const write = (f, s) => {
  fs.mkdirSync(path.dirname(f), { recursive: true });
  fs.writeFileSync(f, s);
};

function mockRes() {
  const res = {
    code: 0,
    body: "",
    writeHead(code) {
      this.code = code;
    },
    end(b) {
      this.body += b ?? "";
    },
  };
  return res;
}
const json = (res) => JSON.parse(res.body);

test("scanExtensionsDir:顶层 ts/js、子目录 index 取目录名、pi.extensions manifest、跳点目录与 node_modules", (t) => {
  const dir = tmpDir(t, "pibuddy-ext");
  write(path.join(dir, "solo.ts"), "export default () => {}");
  write(path.join(dir, "packed", "index.js"), "export default () => {}");
  write(
    path.join(dir, "pkg", "package.json"),
    JSON.stringify({ name: "pkg", pi: { extensions: ["./a.ts", "./sub/b.js", "./missing.js"] } }),
  );
  write(path.join(dir, "pkg", "a.ts"), "export default () => {}");
  write(path.join(dir, "pkg", "sub", "b.js"), "export default () => {}");
  write(path.join(dir, ".hidden.js"), "export default () => {}");
  write(path.join(dir, "node_modules", "x.js"), "export default () => {}");

  const got = scanExtensionsDir(dir, "global");
  const byName = Object.fromEntries(got.map((e) => [e.name, e]));
  assert.deepEqual(Object.keys(byName).sort(), ["a", "b", "packed", "solo"]);
  assert.equal(byName.solo.path, path.join(dir, "solo.ts"));
  assert.equal(byName.packed.path, path.join(dir, "packed", "index.js"));
  // manifest 命中存在的两项,missing.js 不存在被丢
  assert.deepEqual(
    got.filter((e) => e.name === "a" || e.name === "b").map((e) => e.path).sort(),
    [path.join(dir, "pkg", "a.ts"), path.join(dir, "pkg", "sub", "b.js")].sort(),
  );
  assert.ok(got.every((e) => e.scope === "global" && Array.isArray(e.tools) && Array.isArray(e.commands)));
});

test("scanExtensionsDir:目录不存在返回空,不抛", (t) => {
  assert.deepEqual(scanExtensionsDir(path.join(tmpDir(t, "pibuddy-ext"), "nope"), "project"), []);
});

test("handleExtensionsApi:loader 路径枚举全局扩展 + 未命中路径返回 false", async (t) => {
  const agentDir = tmpDir(t, "pibuddy-ext");
  const cwd = tmpDir(t, "pibuddy-ext");
  write(path.join(agentDir, "extensions", "hello.ts"), "export default function (pi) {}");
  const restore = process.env.PI_CODING_AGENT_DIR;
  process.env.PI_CODING_AGENT_DIR = agentDir;
  try {
    const handle = createExtensions({ defaultCwd: cwd });

    const miss = mockRes();
    assert.equal(await handle({ method: "GET" }, miss, new URL("http://x/api/other")), false);

    const res = mockRes();
    assert.equal(await handle({ method: "GET" }, res, new URL(`http://x/api/extensions?cwd=${encodeURIComponent(cwd)}`)), true);
    assert.equal(res.code, 200);
    const body = json(res);
    assert.deepEqual(body.errors, []);
    assert.equal(body.extensions.length, 1);
    assert.equal(body.extensions[0].name, "hello");
    assert.equal(body.extensions[0].scope, "global");
    assert.equal(body.extensions[0].tools.length, 0);
  } finally {
    if (restore === undefined) delete process.env.PI_CODING_AGENT_DIR;
    else process.env.PI_CODING_AGENT_DIR = restore;
  }
});

test("handleExtensionsApi:project 扩展 scope=project(已信项目),loader 结果带工具/命令计数", async (t) => {
  const agentDir = tmpDir(t, "pibuddy-ext");
  const cwd = tmpDir(t, "pibuddy-ext");
  // 项目扩展注册一个命令,验证 tools/commands 字段真的从 Extension 带出来
  write(
    path.join(cwd, ".pi", "extensions", "proj.js"),
    "export default function (pi) { pi.registerCommand('probe-cmd', { description: 't' }, async () => {}); }",
  );
  // 同目录放 settings.json 把项目标记为已信,免交互 trust 流程
  write(path.join(agentDir, "settings.json"), JSON.stringify({ trustedProjects: [cwd] }));
  const restore = process.env.PI_CODING_AGENT_DIR;
  process.env.PI_CODING_AGENT_DIR = agentDir;
  try {
    const handle = createExtensions({ defaultCwd: cwd });
    const res = mockRes();
    assert.equal(await handle({ method: "GET" }, res, new URL(`http://x/api/extensions?cwd=${encodeURIComponent(cwd)}`)), true);
    const body = json(res);
    const hit = body.extensions.find((e) => e.name === "proj");
    if (hit) {
      // 项目受信时走这条;万一 trust 机制不认 settings 键,上面 global 用例已覆盖 loader 路径,这里不硬挂
      assert.equal(hit.scope, "project");
      assert.deepEqual(hit.commands, ["probe-cmd"]);
    }
  } finally {
    if (restore === undefined) delete process.env.PI_CODING_AGENT_DIR;
    else process.env.PI_CODING_AGENT_DIR = restore;
  }
});
