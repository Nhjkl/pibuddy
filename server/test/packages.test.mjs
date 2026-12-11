import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createPackages, packageName } from "../packages.mjs";

// /api/packages:Pi 包列表 + 更新。密封:HOME / PI_CODING_AGENT_DIR 指临时目录;
// npm 不打真网——settings.npmCommand 指向一个假 npm 脚本(记参数、按需改写已装版本),git 不涉及。

const tmp = () => fs.mkdtempSync(path.join(os.tmpdir(), "pbs-pkgs-"));
const write = (f, s) => {
  fs.mkdirSync(path.dirname(f), { recursive: true });
  fs.writeFileSync(f, s);
};
const skillMd = (name, desc) => `---\nname: ${name}\ndescription: ${desc}\n---\n\n# ${name}\n`;
const readJson = (f) => JSON.parse(fs.readFileSync(f, "utf8"));

function mockRes() {
  return {
    code: 0,
    body: "",
    writeHead(code) {
      this.code = code;
    },
    end(b) {
      this.body += b ?? "";
    },
  };
}

// 假 npm:view 回一个更高版本;install 把目标包目录里的 package.json 版本改成 latest 并记日志
function fakeNpm(dir, npmRoot, { latest = "9.9.9", delaySec = 0 } = {}) {
  const log = path.join(dir, "npm.log");
  const sleep = delaySec > 0 ? `sleep ${delaySec}\n` : "";
  const script = `#!/bin/sh
echo "$@" >> ${log}
${sleep}case "$1" in
  view) echo '"${latest}"' ;;
  install) name=$(echo "$2" | sed 's/@.*//'); mkdir -p "${npmRoot}/node_modules/$name"; for d in ${npmRoot}/node_modules/*/; do [ -d "$d" ] && printf '{"name":"x","version":"${latest}"}' > "$d/package.json"; done ;;
esac
exit 0
`;
  const f = path.join(dir, "npm.sh");
  write(f, script);
  fs.chmodSync(f, 0o755);
  return { command: f, args: [] };
}

// 密封环境:1 个 npm 包(已装,版本 1.0.0,贡献 1 个 skill)+ 1 个本地包
async function sealed(fn) {
  const home = tmp();
  const agentDir = path.join(home, ".pi", "agent");
  const cwd = tmp();
  const npmRoot = path.join(agentDir, "npm");
  const localPkg = path.join(home, "local-pkg");
  write(path.join(npmRoot, "package.json"), JSON.stringify({ name: "pi-extensions", private: true }));
  write(path.join(npmRoot, "node_modules", "pi-foo", "package.json"), JSON.stringify({ name: "pi-foo", version: "1.0.0" }));
  write(path.join(npmRoot, "node_modules", "pi-foo", "skills", "s1", "SKILL.md"), skillMd("s1", "from npm pkg"));
  write(path.join(localPkg, "package.json"), JSON.stringify({ name: "local-pkg", version: "0.1.0" }));
  write(path.join(localPkg, "skills", "s2", "SKILL.md"), skillMd("s2", "from local pkg"));
  write(path.join(agentDir, "settings.json"), JSON.stringify({ packages: ["npm:pi-foo", localPkg], npmCommand: [path.join(home, "npm.sh")] }));
  write(path.join(agentDir, "trust.json"), JSON.stringify({ [cwd]: true }));
  const saved = { HOME: process.env.HOME, AGENT: process.env.PI_CODING_AGENT_DIR, OFFLINE: process.env.PI_OFFLINE };
  process.env.HOME = home;
  process.env.PI_CODING_AGENT_DIR = agentDir;
  delete process.env.PI_OFFLINE;
  fakeNpm(home, npmRoot);
  const events = [];
  const changed = [];
  const p = createPackages({ defaultCwd: cwd, gSend: (e) => events.push(e), onChanged: (c) => changed.push(c) });
  const get = async (q = "") => {
    const res = mockRes();
    await p.handle({ method: "GET" }, res, new URL(`http://x/api/packages?cwd=${encodeURIComponent(cwd)}${q}`));
    return { res, body: JSON.parse(res.body) };
  };
  const post = async (body, route = "/api/packages/update") => {
    const res = mockRes();
    const req = { method: "POST", on() {}, destroy() {} };
    req.on = (ev, cb) => {
      if (ev === "data") queueMicrotask(() => cb(JSON.stringify(body)));
      if (ev === "end") queueMicrotask(() => cb());
      return req;
    };
    await p.handle(req, res, new URL(`http://x${route}?cwd=${encodeURIComponent(cwd)}`));
    return { res, body: JSON.parse(res.body) };
  };
  const del = async (source, scope = "user") => {
    const res = mockRes();
    const u = new URL("http://x/api/packages");
    u.searchParams.set("cwd", cwd);
    u.searchParams.set("source", source);
    u.searchParams.set("scope", scope);
    await p.handle({ method: "DELETE" }, res, u);
    return { res, body: JSON.parse(res.body) };
  };
  try {
    return await fn({ get, post, del, events, changed, p, home, agentDir, cwd, npmRoot });
  } finally {
    process.env.HOME = saved.HOME;
    if (saved.AGENT === undefined) delete process.env.PI_CODING_AGENT_DIR;
    else process.env.PI_CODING_AGENT_DIR = saved.AGENT;
    if (saved.OFFLINE === undefined) delete process.env.PI_OFFLINE;
    else process.env.PI_OFFLINE = saved.OFFLINE;
  }
}

test("packageName:npm/git/本地路径都归一成短名", () => {
  assert.equal(packageName("npm:pi-tidy"), "pi-tidy");
  assert.equal(packageName("npm:@scope/pkg@1.2.3"), "@scope/pkg");
  assert.equal(packageName("npm:pi-redact@^2"), "pi-redact");
  assert.equal(packageName("git:github.com/x/y"), "x/y");
  assert.equal(packageName("git:https://github.com/x/y.git@v1"), "x/y");
  assert.equal(packageName("/home/u/pkgs/foo"), "foo");
  assert.equal(packageName("./local-pkg"), "local-pkg");
});

test("GET /api/packages:配置的包 + 已装版本 + 贡献的 skill 数;默认不查更新", async () => {
  await sealed(async ({ get }) => {
    const { res, body } = await get();
    assert.equal(res.code, 200);
    assert.equal(body.packages.length, 2);
    const foo = body.packages.find((x) => x.source === "npm:pi-foo");
    assert.ok(foo);
    assert.equal(foo.name, "pi-foo");
    assert.equal(foo.scope, "user");
    assert.equal(foo.version, "1.0.0");
    assert.equal(foo.installed, true);
    assert.equal(foo.skills, 1);
    assert.equal(foo.extensions, 0);
    assert.equal(foo.update, null);
    const local = body.packages.find((x) => x.name === "local-pkg");
    assert.ok(local);
    assert.equal(local.version, "0.1.0");
    assert.equal(local.skills, 1);
    assert.deepEqual(body.failures, []);
    assert.equal(body.offline, false);
  });
});

test("?updates=1:走假 npm view,把有更新的包标出来;结果不进缓存", async () => {
  await sealed(async ({ get, home }) => {
    const { body } = await get("&updates=1");
    const foo = body.packages.find((x) => x.source === "npm:pi-foo");
    assert.deepEqual(foo.update, { displayName: "pi-foo" });
    const local = body.packages.find((x) => x.name === "local-pkg");
    assert.equal(local.update, null); // 本地包不查更新
    assert.match(fs.readFileSync(path.join(home, "npm.log"), "utf8"), /view pi-foo version --json/);
    // 再不带 updates 查一次:缓存命中,update 应为空
    const again = await get();
    assert.equal(again.body.packages.find((x) => x.source === "npm:pi-foo").update, null);
  });
});

test("POST /api/packages/update:进度事件逐条推到全局通道,包版本变了,onChanged 收到 cwd", async () => {
  await sealed(async ({ post, events, changed, npmRoot }) => {
    const { res, body } = await post({});
    assert.equal(res.code, 200, JSON.stringify(body));
    assert.equal(body.ok, true);
    const types = events.filter((e) => e.t === "package_progress").map((e) => e.type);
    assert.ok(types.includes("start") && types.includes("complete"), JSON.stringify(events));
    assert.ok(events.every((e) => e.cwd && e.source === "npm:pi-foo"), JSON.stringify(events));
    assert.equal(readJson(path.join(npmRoot, "node_modules", "pi-foo", "package.json")).version, "9.9.9");
    assert.equal(body.packages.find((x) => x.source === "npm:pi-foo").version, "9.9.9");
    assert.deepEqual(changed, [body.cwd]);
  });
});

test("并发 update → 409,等前一个跑完才能再跑", async () => {
  await sealed(async ({ post, home, npmRoot, p }) => {
    fakeNpm(home, npmRoot, { delaySec: 0.25 });
    const first = post({ source: "npm:pi-foo" });
    // 等第一个进 active
    for (let i = 0; i < 20 && !p.running(); i++) await new Promise((r) => setTimeout(r, 10));
    assert.ok(p.running());
    const second = await post({ source: "npm:pi-foo" });
    assert.equal(second.res.code, 409);
    const r1 = await first;
    assert.equal(r1.res.code, 200);
    assert.equal(p.running(), null);
  });
});

test("POST update {source}:只动那一个包;未知 source → 404", async () => {
  await sealed(async ({ post, events }) => {
    const bad = await post({ source: "npm:nope" });
    assert.equal(bad.res.code, 404);
    const { res, body } = await post({ source: "npm:pi-foo" });
    assert.equal(res.code, 200, JSON.stringify(body));
    const upd = events.filter((e) => e.t === "package_progress" && e.action === "update");
    assert.ok(upd.length > 0);
    assert.ok(upd.every((e) => e.source === "npm:pi-foo"), JSON.stringify(upd));
  });
});

test("PI_OFFLINE:列表标 offline,update → 400,不 spawn 任何命令", async () => {
  await sealed(async ({ get, post, home }) => {
    process.env.PI_OFFLINE = "1";
    try {
      const { body } = await get("&updates=1");
      assert.equal(body.offline, true);
      assert.equal(body.packages.find((x) => x.source === "npm:pi-foo").update, null);
      const r = await post({});
      assert.equal(r.res.code, 400);
      assert.match(r.body.error, /离线/);
      assert.equal(fs.existsSync(path.join(home, "npm.log")), false);
    } finally {
      delete process.env.PI_OFFLINE;
    }
  });
});

test("npm 失败:500 带命令输出尾巴,进度里有 error 事件,running 复位", async () => {
  await sealed(async ({ post, events, home, p }) => {
    write(
      path.join(home, "npm.sh"),
      `#!/bin/sh
case "$1" in
  view) echo '"2.0.0"' ;;
  install) echo "npm ERR! network unreachable" >&2; exit 1 ;;
esac
`,
    );
    fs.chmodSync(path.join(home, "npm.sh"), 0o755);
    const { res, body } = await post({ source: "npm:pi-foo" });
    assert.equal(res.code, 500);
    assert.match(body.error, /failed with code 1/);
    assert.match(body.error, /network unreachable/);
    assert.ok(events.some((e) => e.t === "package_progress" && e.type === "error"));
    assert.equal(p.running(), null);
  });
});

test("POST /api/packages/install:本地目录 → 进 settings 并出现在列表(有备份);npm 源 → 跑 npm install;重复 → 409;格式不对 → 400", async () => {
  await sealed(async ({ post, get, events, changed, home, agentDir, cwd }) => {
    const newPkg = path.join(home, "local-new");
    write(path.join(newPkg, "package.json"), JSON.stringify({ name: "local-new", version: "0.1.0" }));
    write(path.join(newPkg, "skills", "s9", "SKILL.md"), skillMd("s9", "new local"));
    const r = await post({ source: newPkg }, "/api/packages/install");
    assert.equal(r.res.code, 200, r.body.error);
    assert.equal(r.body.ok, true);
    assert.ok(r.body.packages.some((p) => p.name === "local-new" && p.scope === "user" && p.installed && p.skills === 1));
    assert.ok(events.some((e) => e.t === "package_progress" && e.action === "install" && e.type === "complete"));
    assert.deepEqual(changed.at(-1), cwd);
    const saved = readJson(path.join(agentDir, "settings.json"));
    assert.ok(saved.packages.some((s) => packageName(s) === "local-new"));
    assert.ok(fs.readdirSync(agentDir).some((n) => n.startsWith("settings.json.bak-")));
    // npm 源:假 npm 的 install 会建出目录并写上 latest 版本
    const n = await post({ source: "npm:pi-bar" }, "/api/packages/install");
    assert.equal(n.res.code, 200, n.body.error);
    assert.equal(n.body.packages.find((p) => p.source === "npm:pi-bar")?.version, "9.9.9");
    assert.ok(fs.readFileSync(path.join(home, "npm.log"), "utf8").includes("install pi-bar "));
    const dup = await post({ source: newPkg }, "/api/packages/install");
    assert.equal(dup.res.code, 409);
    const bad = await post({ source: "nmp:foo" }, "/api/packages/install");
    assert.equal(bad.res.code, 400);
    assert.match(bad.body.error, /npm:/);
    // 缓存已失效:GET 直接看到新包
    const { body } = await get();
    assert.ok(body.packages.some((p) => p.source === "npm:pi-bar"));
  });
});

test("scope=project 安装写项目 .pi/settings.json;DELETE 卸载:摘配置、npm 走 uninstall、本地包不动目录;未知/错 scope → 404", async () => {
  await sealed(async ({ post, del, events, home, agentDir, cwd }) => {
    const newPkg = path.join(home, "local-new");
    write(path.join(newPkg, "package.json"), JSON.stringify({ name: "local-new", version: "0.1.0" }));
    const r = await post({ source: newPkg, scope: "project" }, "/api/packages/install");
    assert.equal(r.res.code, 200, r.body.error);
    assert.equal(r.body.packages.find((p) => p.name === "local-new")?.scope, "project");
    assert.ok(fs.existsSync(path.join(cwd, ".pi", "settings.json")));
    const d = await del("npm:pi-foo", "user");
    assert.equal(d.res.code, 200, d.body.error);
    assert.equal(d.body.removed, true);
    assert.ok(!d.body.packages.some((p) => p.source === "npm:pi-foo"));
    assert.ok(fs.readFileSync(path.join(home, "npm.log"), "utf8").includes("uninstall pi-foo "));
    assert.ok(events.some((e) => e.t === "package_progress" && e.action === "remove"));
    assert.ok(!readJson(path.join(agentDir, "settings.json")).packages.some((s) => String(s).startsWith("npm:pi-foo")));
    const d2 = await del(newPkg, "project");
    assert.equal(d2.res.code, 200, d2.body.error);
    assert.ok(!d2.body.packages.some((p) => p.name === "local-new" && p.scope === "project"));
    assert.ok(fs.existsSync(path.join(newPkg, "package.json")));
    assert.equal((await del("npm:nope", "user")).res.code, 404);
    assert.equal((await del("npm:pi-foo", "project")).res.code, 404);
  });
});

test("PI_OFFLINE:install → 400 且不 spawn", async () => {
  await sealed(async ({ post, events }) => {
    process.env.PI_OFFLINE = "1";
    const r = await post({ source: "npm:pi-bar" }, "/api/packages/install");
    assert.equal(r.res.code, 400);
    assert.match(r.body.error, /离线/);
    assert.equal(events.length, 0);
  });
});
