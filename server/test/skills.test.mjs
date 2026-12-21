import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { DefaultResourceLoader } from "@earendil-works/pi-coding-agent";
import {
  applyPackageToggle,
  applyProjectPackageOverride,
  applyProjectTopLevelOverride,
  applyTopLevelToggle,
  createSkills,
  flushDirtySkills,
  setFrontmatterFlag,
  syncSkillsToSessions,
} from "../skills.mjs";
import { createCmdLock } from "../concurrency.mjs";
import { localStamp } from "../fsutil.mjs";
import { tmpDir } from "./helpers.mjs";

// /api/skills:联想列表 + 设置页管理(启停)。agentDir 用 PI_CODING_AGENT_DIR、家目录用 HOME 指临时目录密封,
// 绝不碰真实 ~/.pi/agent(toggle 会写 settings.json)。

const write = (f, s) => {
  fs.mkdirSync(path.dirname(f), { recursive: true });
  fs.writeFileSync(f, s);
};
const skillMd = (name, desc, extra = "") => `---\nname: ${name}\ndescription: ${desc}\n${extra}---\n\n# ${name}\n正文\n`;
const readJson = (f) => JSON.parse(fs.readFileSync(f, "utf8"));
const byName = (skills) => Object.fromEntries(skills.map((s) => [s.name, s]));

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

// 密封环境:临时家目录 + 临时 agentDir + 已信任的临时项目;fn 跑完恢复 env
async function sealed(t, fn) {
  const home = tmpDir(t, "pibuddy-skills-home");
  const agentDir = path.join(home, ".pi", "agent");
  const cwd = tmpDir(t, "pibuddy-skills-proj");
  const pkg = path.join(home, "pkg");
  write(path.join(agentDir, "skills", "a", "SKILL.md"), skillMd("a", "skill a"));
  write(path.join(agentDir, "skills", "broken", "SKILL.md"), "---\nname: broken\n---\n没有 description\n");
  write(path.join(home, ".agents", "skills", "b", "SKILL.md"), skillMd("b", "skill b", "disable-model-invocation: true\n"));
  write(path.join(cwd, ".pi", "skills", "c", "SKILL.md"), skillMd("c", "skill c"));
  write(path.join(pkg, "package.json"), JSON.stringify({ name: "pkg", version: "1.0.0" }));
  write(path.join(pkg, "skills", "p", "SKILL.md"), skillMd("p", "from package"));
  write(path.join(agentDir, "settings.json"), JSON.stringify({ packages: [pkg] }));
  write(path.join(agentDir, "trust.json"), JSON.stringify({ [cwd]: true }));
  const saved = { HOME: process.env.HOME, AGENT: process.env.PI_CODING_AGENT_DIR };
  process.env.HOME = home;
  process.env.PI_CODING_AGENT_DIR = agentDir;
  const events = [];
  const hooks = [];
  const handle = createSkills({ defaultCwd: cwd, gSend: (e) => events.push(e), onSkillsChanged: (c) => hooks.push(c) });
  const get = (p) => handle({ method: "GET" }, Object.assign(mockRes(), {}), new URL(`http://x${p}?cwd=${encodeURIComponent(cwd)}`));
  const list = async () => {
    const res = mockRes();
    await handle({ method: "GET" }, res, new URL(`http://x/api/skills?cwd=${encodeURIComponent(cwd)}`));
    return { res, body: JSON.parse(res.body) };
  };
  const post = async (p, body) => {
    const res = mockRes();
    const req = { method: "POST", on() {}, destroy() {} };
    // readBody 走 req 的 data/end 事件:手动喂
    req.on = (ev, cb) => {
      if (ev === "data") queueMicrotask(() => cb(JSON.stringify(body)));
      if (ev === "end") queueMicrotask(() => cb());
      return req;
    };
    await handle(req, res, new URL(`http://x${p}?cwd=${encodeURIComponent(cwd)}`));
    return { res, body: JSON.parse(res.body) };
  };
  const toggle = (body) => post("/api/skills/toggle", body);
  const listFresh = async () => {
    const res = mockRes();
    await handle({ method: "GET" }, res, new URL(`http://x/api/skills?cwd=${encodeURIComponent(cwd)}&fresh=1`));
    return { res, body: JSON.parse(res.body) };
  };
  const del = async (p) => {
    const res = mockRes();
    await handle({ method: "DELETE" }, res, new URL(`http://x/api/skill?cwd=${encodeURIComponent(cwd)}&path=${encodeURIComponent(p)}`));
    return { res, body: JSON.parse(res.body) };
  };
  // 真实会话视角:loader 只给启用的
  const loaderNames = async () => {
    const loader = new DefaultResourceLoader({ cwd, agentDir, noExtensions: true, noPromptTemplates: true, noThemes: true, noContextFiles: true });
    await loader.reload();
    return loader.getSkills().skills.map((s) => s.name).sort();
  };
  try {
    return await fn({ home, agentDir, cwd, pkg, handle, list, listFresh, toggle, post, del, loaderNames, events, hooks, get });
  } finally {
    if (saved.HOME === undefined) delete process.env.HOME;
    else process.env.HOME = saved.HOME;
    if (saved.AGENT === undefined) delete process.env.PI_CODING_AGENT_DIR;
    else process.env.PI_CODING_AGENT_DIR = saved.AGENT;
  }
}

test("applyTopLevelToggle:清掉同目标的 !/+/- 旧条目,再 push -pat / +pat", () => {
  assert.deepEqual(applyTopLevelToggle(["x", "!skills/a/SKILL.md", "+skills/a/SKILL.md", "+skills/a"], "skills/a/SKILL.md", false), ["x", "+skills/a", "-skills/a/SKILL.md"]);
  assert.deepEqual(applyTopLevelToggle(undefined, "skills/a/SKILL.md", true), ["+skills/a/SKILL.md"]);
});

test("applyProjectTopLevelOverride:继承全局项用绝对路径并补裸路径;项目项相对 .pi;inherit 清干净", () => {
  const user = { scope: "user", origin: "top-level", source: "auto", baseDir: "/h/.agents" };
  const p = "/h/.agents/skills/b/SKILL.md";
  assert.deepEqual(applyProjectTopLevelOverride([], user, p, "unload", "/w", "/h/.pi/agent"), [p, `-${p}`]);
  assert.deepEqual(applyProjectTopLevelOverride([p, `-${p}`, "-other"], user, p, "inherit", "/w", "/h/.pi/agent"), ["-other"]);
  assert.deepEqual(applyProjectTopLevelOverride(["-skills/c/SKILL.md"], user, p, "load", "/w", "/h/.pi/agent"), ["-skills/c/SKILL.md", p, `+${p}`]);
  const proj = { scope: "project", origin: "top-level", source: "auto", baseDir: "/w/.pi" };
  assert.deepEqual(applyProjectTopLevelOverride([], proj, "/w/.pi/skills/c/SKILL.md", "unload", "/w", "/h/.pi/agent"), ["-skills/c/SKILL.md"]);
  // 项目 settings 用裸路径引用进来的全局项:metadata 已被标成 project,但显式 inherited 仍按绝对路径写
  assert.deepEqual(applyProjectTopLevelOverride([], { ...proj }, p, "unload", "/w", "/h/.pi/agent", true), [p, `-${p}`]);
});

test("applyPackageToggle / applyProjectPackageOverride:包条目字符串 ↔ 对象,过滤键空了还原裸源串", () => {
  const src = "npm:foo";
  assert.deepEqual(applyPackageToggle([src], src, "skills/p/SKILL.md", false), [{ source: src, skills: ["-skills/p/SKILL.md"] }]);
  assert.deepEqual(applyPackageToggle([{ source: src, skills: ["-skills/p/SKILL.md"] }], src, "skills/p/SKILL.md", true), [{ source: src, skills: ["+skills/p/SKILL.md"] }]);
  assert.equal(applyPackageToggle(["npm:other"], src, "x", false), null);
  const md = { scope: "user", origin: "package", source: src, baseDir: "/x" };
  assert.deepEqual(applyProjectPackageOverride([], md, "/x/skills/p/SKILL.md", "unload", "/w", "/h"), [{ source: src, autoload: false, skills: ["-skills/p/SKILL.md"] }]);
  assert.equal(applyProjectPackageOverride([], md, "/x/skills/p/SKILL.md", "inherit", "/w", "/h"), null);
  // 回到 inherit:过滤键清空 → 这条只为本项目补的增量条目整个撤掉
  assert.deepEqual(applyProjectPackageOverride([{ source: src, autoload: false, skills: ["-skills/p/SKILL.md"] }], md, "/x/skills/p/SKILL.md", "inherit", "/w", "/h"), []);
  // 本地包按各自层 baseDir 解析后的绝对路径认同一条(用户层 ./pkg = <agentDir>/pkg)
  const local = { scope: "user", origin: "package", source: "./pkg", baseDir: "/h/pkg" };
  assert.deepEqual(applyProjectPackageOverride([{ source: "/h/pkg" }], local, "/h/pkg/skills/p/SKILL.md", "load", "/w", "/h"), [{ source: "/h/pkg", skills: ["+skills/p/SKILL.md"] }]);
});

test("GET /api/skills:全量含 scope/origin/package/valid + 诊断 + trusted;detail 只给列表内的路径", async (t) => {
  await sealed(t, async ({ cwd, pkg, list, get, handle }) => {
    const { res, body } = await list();
    assert.equal(res.code, 200);
    assert.equal(body.trusted, true);
    const s = byName(body.skills);
    assert.deepEqual(Object.keys(s).sort(), ["a", "b", "broken", "c", "p"]);
    assert.equal(s.a.scope, "user");
    assert.equal(s.a.source, "global");
    assert.equal(s.a.origin, "top-level");
    assert.equal(s.a.enabled, true);
    assert.equal(s.a.valid, true);
    assert.equal(s.b.disableModelInvocation, true);
    assert.equal(s.c.scope, "project");
    assert.equal(s.c.source, "project");
    assert.equal(s.p.origin, "package");
    assert.equal(s.p.package, pkg);
    assert.equal(s.a.inheritedGlobal, true); // 全局原生项:全局开关轮得到
    assert.equal(s.c.inheritedGlobal, false); // 项目独有项:全局视图锁住
    assert.equal(s.broken.valid, false); // 缺 description:SDK 不会加载
    assert.ok(body.diagnostics.some((d) => d.path?.endsWith("broken/SKILL.md")));

    const ok = mockRes();
    await handle({ method: "GET" }, ok, new URL(`http://x/api/skill?cwd=${encodeURIComponent(cwd)}&path=${encodeURIComponent(s.a.path)}`));
    assert.equal(ok.code, 200);
    const d = JSON.parse(ok.body);
    assert.deepEqual(d.files, [{ rel: "SKILL.md", size: fs.statSync(s.a.path).size }]);
    assert.ok(d.mtime);
    assert.match(d.body, /正文/);
    assert.doesNotMatch(d.body, /^---/); // frontmatter 已剥

    const miss = mockRes();
    await handle({ method: "GET" }, miss, new URL(`http://x/api/skill?cwd=${encodeURIComponent(cwd)}&path=${encodeURIComponent("/etc/passwd")}`));
    assert.equal(miss.code, 404);

    const other = mockRes();
    assert.equal(await get("/api/other"), false);
  });
});

test("toggle 用户视图:写 settings.json 的 -/+ 模式,真实会话视角同步,生成备份,广播 skills_changed", async (t) => {
  await sealed(t, async ({ agentDir, cwd, list, toggle, loaderNames, events, hooks }) => {
    const a = byName((await list()).body.skills).a;
    const r = await toggle({ path: a.path, scope: "user", enabled: false });
    assert.equal(r.res.code, 200, JSON.stringify(r.body));
    const settings = readJson(path.join(agentDir, "settings.json"));
    assert.deepEqual(settings.skills, ["-skills/a/SKILL.md"]);
    assert.equal(byName(r.body.skills).a.enabled, false);
    assert.equal(byName((await list()).body.skills).a.enabled, false); // 缓存已失效,列表反映新状态
    assert.ok(!(await loaderNames()).includes("a"));
    assert.ok(fs.readdirSync(agentDir).some((n) => n.startsWith("settings.json.bak-")));
    assert.deepEqual(events, [{ t: "skills_changed", cwd }]);
    assert.deepEqual(hooks, [cwd]);

    const back = await toggle({ path: a.path, scope: "user", enabled: true });
    assert.equal(back.res.code, 200);
    assert.deepEqual(readJson(path.join(agentDir, "settings.json")).skills, ["+skills/a/SKILL.md"]);
    assert.equal(byName(back.body.skills).a.enabled, true);
    assert.ok((await loaderNames()).includes("a"));

    assert.equal((await toggle({ path: a.path, scope: "user" })).res.code, 400); // 缺 enabled
    assert.equal((await toggle({ path: "/nope/SKILL.md", scope: "user", enabled: true })).res.code, 404);
    const c = byName((await list()).body.skills).c;
    assert.equal((await toggle({ path: c.path, scope: "user", enabled: false })).res.code, 400); // 纯项目项:全局视图不能切
  });
});

test("全局视图连续切换:项目 skills 键不污染全局文件,条目累积不互顶,真实会话同步排除", async (t) => {
  await sealed(t, async ({ agentDir, cwd, list, listFresh, toggle, loaderNames }) => {
    const s = byName((await list()).body.skills);
    // 项目 settings.json 用裸路径引用全局 skill b(只引用、不切它);要切的是 a 和新造的 a2,
    // 这样「真实会话排除被切的两项」与「项目显式引用仍然加载 b」可以同时验证
    const projSettings = path.join(cwd, ".pi", "settings.json");
    write(projSettings, JSON.stringify({ skills: [s.b.path] }));
    const projBefore = fs.readFileSync(projSettings, "utf8");
    write(path.join(agentDir, "skills", "a2", "SKILL.md"), skillMd("a2", "A2"));

    const ra = await toggle({ path: s.a.path, scope: "user", enabled: false });
    assert.equal(ra.res.code, 200, JSON.stringify(ra.body));
    const s2 = byName((await listFresh()).body.skills); // 刷新缓存后才有 a2 的行
    const rb = await toggle({ path: s2.a2.path, scope: "user", enabled: false });
    assert.equal(rb.res.code, 200, JSON.stringify(rb.body));

    // 全局文件:两条 rel 条目都还在(不从合并视图出发就不会互顶),也没混进项目数组
    assert.deepEqual(readJson(path.join(agentDir, "settings.json")).skills, ["-skills/a/SKILL.md", "-skills/a2/SKILL.md"]);
    assert.equal(fs.readFileSync(projSettings, "utf8"), projBefore); // 项目文件原样

    const rows = byName(rb.body.skills);
    assert.equal(rows.a.inheritedEnabled, false);
    assert.equal(rows.a2.inheritedEnabled, false);
    // inheritedGlobal:全局原生项与被项目数组引进的全局项都算轮得到;项目独有的 c 不算
    assert.equal(rows.a.inheritedGlobal, true);
    assert.equal(rows.a2.inheritedGlobal, true);
    assert.equal(rows.b.inheritedGlobal, true);
    assert.equal(rows.c.inheritedGlobal, false);
    assert.equal(rows.p.inheritedGlobal, true);
    assert.ok(!(await loaderNames()).includes("a"));
    assert.ok(!(await loaderNames()).includes("a2"));
    // 项目裸路径引用显式加载 b,赢过全局禁用条目(SDK last-hit-wins);全局开关只保证继承视图/无项目时生效
    assert.ok((await loaderNames()).includes("b"));
    assert.ok((await loaderNames()).includes("c"));
  });
});

test("全局视图切换被项目数组引进的全局项:不再误判为项目只读,写全局 rel 条目,项目文件不动", async (t) => {
  await sealed(t, async ({ agentDir, cwd, list, toggle, loaderNames }) => {
    const s = byName((await list()).body.skills);
    const projSettings = path.join(cwd, ".pi", "settings.json");
    // 裸路径 + 带号绝对路径同时引用同一个全局 skill:合并视图把它标成 project,老代码在这会 400
    write(projSettings, JSON.stringify({ skills: [s.b.path, `+${s.b.path}`] }));
    const projBefore = fs.readFileSync(projSettings, "utf8");

    const r = await toggle({ path: s.b.path, scope: "user", enabled: false });
    assert.equal(r.res.code, 200, JSON.stringify(r.body));
    assert.deepEqual(readJson(path.join(agentDir, "settings.json")).skills, ["-skills/b/SKILL.md"]);
    assert.equal(fs.readFileSync(projSettings, "utf8"), projBefore);
    const rows = byName(r.body.skills);
    // 合并视图里项目显式引用(±abs)赢过全局禁用条目(SDK last-hit-wins),行仍 enabled;
    // 修复点在「继承视图已关」与「全局文件落盘」,客户端靠 inheritedGlobal 把它放回全局组
    assert.equal(rows.b.enabled, true);
    assert.equal(rows.b.inheritedEnabled, false); // 继承视图里也关了
    assert.equal(rows.b.inheritedGlobal, true);
    // 真实会话:项目显式引用仍然加载 b(项目赢过全局禁用),a 不受影响
    assert.ok((await loaderNames()).includes("b"));
    assert.ok((await loaderNames()).includes("a"));
  });
});

test("toggle 项目视图:全局项三态写绝对路径 + 裸路径;项目项相对 .pi;包内 skill 走项目 packages 增量", async (t) => {
  await sealed(t, async ({ agentDir, cwd, list, toggle, loaderNames, pkg }) => {
    let s = byName((await list()).body.skills);
    assert.equal(s.b.projectState, "inherit");

    const unload = await toggle({ path: s.b.path, scope: "project", state: "unload" });
    assert.equal(unload.res.code, 200, JSON.stringify(unload.body));
    const proj = path.join(cwd, ".pi", "settings.json");
    assert.deepEqual(readJson(proj).skills, [s.b.path, `-${s.b.path}`]);
    s = byName(unload.body.skills);
    assert.equal(s.b.enabled, false);
    assert.equal(s.b.projectState, "unload");
    assert.equal(s.b.inheritedEnabled, true); // 全局层仍启用
    assert.ok(!(await loaderNames()).includes("b"));

    const inherit = await toggle({ path: s.b.path, scope: "project", state: "inherit" });
    assert.deepEqual(readJson(proj).skills, []);
    assert.equal(byName(inherit.body.skills).b.enabled, true);

    // 项目项(住在 cwd/.pi/skills):pattern 相对 .pi
    const cu = await toggle({ path: s.c.path, scope: "project", state: "unload" });
    assert.equal(cu.res.code, 200);
    assert.deepEqual(readJson(proj).skills, ["-skills/c/SKILL.md"]);
    assert.equal(byName(cu.body.skills).c.enabled, false);
    assert.ok(!(await loaderNames()).includes("c"));

    // 包内 skill:项目 packages 补一条 autoload:false 的增量
    const pu = await toggle({ path: s.p.path, scope: "project", state: "unload" });
    assert.equal(pu.res.code, 200, JSON.stringify(pu.body));
    assert.deepEqual(readJson(proj).packages, [{ source: pkg, autoload: false, skills: ["-skills/p/SKILL.md"] }]);
    assert.equal(byName(pu.body.skills).p.enabled, false);
    assert.ok(!(await loaderNames()).includes("p"));

    assert.equal((await toggle({ path: s.a.path, scope: "project", state: "bogus" })).res.code, 400);
    // 用户 settings.json 全程没被项目视图动过
    assert.deepEqual(readJson(path.join(agentDir, "settings.json")).skills, undefined);
  });
});

test("toggle 用户视图包内 skill:packages[i] 字符串 → 对象,skills 记 -pat;原有条目与项目文件不动;真实会话视角同步", async (t) => {
  await sealed(t, async ({ home, agentDir, cwd, pkg, list, toggle, loaderNames }) => {
    const pkg2 = path.join(home, "pkg2");
    write(path.join(pkg2, "package.json"), JSON.stringify({ name: "pkg2", version: "1.0.0" }));
    write(path.join(agentDir, "settings.json"), JSON.stringify({ packages: [pkg, pkg2] }));
    const p = byName((await list()).body.skills).p;
    const r = await toggle({ path: p.path, scope: "user", enabled: false });
    assert.equal(r.res.code, 200, JSON.stringify(r.body));
    assert.deepEqual(readJson(path.join(agentDir, "settings.json")).packages, [{ source: pkg, skills: ["-skills/p/SKILL.md"] }, pkg2]);
    assert.equal(byName(r.body.skills).p.enabled, false);
    assert.ok(!(await loaderNames()).includes("p"));
    // 项目没定义 packages 键:全局包开关不该给项目凭空建 settings.json
    assert.equal(fs.existsSync(path.join(cwd, ".pi", "settings.json")), false);
    const back = await toggle({ path: p.path, scope: "user", enabled: true });
    assert.deepEqual(readJson(path.join(agentDir, "settings.json")).packages, [{ source: pkg, skills: ["+skills/p/SKILL.md"] }, pkg2]);
    assert.ok((await loaderNames()).includes("p"));
  });
});

test("setFrontmatterFlag:替换/追加/删行都只动那一行,正文原样;没 frontmatter 时 true 补块、false 不动;CRLF 保留", () => {
  const src = "---\nname: a\ndescription: x\nmetadata:\n  k: v\n---\n正文\n";
  assert.equal(setFrontmatterFlag(src, "disable-model-invocation", true), "---\nname: a\ndescription: x\nmetadata:\n  k: v\ndisable-model-invocation: true\n---\n正文\n");
  const withFlag = "---\ndisable-model-invocation: true\nname: a\ndescription: x\n---\n正文\n";
  assert.equal(setFrontmatterFlag(withFlag, "disable-model-invocation", false), "---\nname: a\ndescription: x\n---\n正文\n");
  assert.equal(setFrontmatterFlag("# 没 frontmatter\n正文\n", "disable-model-invocation", false), "# 没 frontmatter\n正文\n");
  assert.equal(setFrontmatterFlag("# 没 frontmatter\n正文\n", "disable-model-invocation", true), "---\ndisable-model-invocation: true\n---\n# 没 frontmatter\n正文\n");
  assert.equal(setFrontmatterFlag("---\r\nname: a\r\n---\r\n正文\r\n", "disable-model-invocation", true), "---\r\nname: a\r\ndisable-model-invocation: true\r\n---\r\n正文\r\n");
  assert.match(localStamp(new Date(2026, 11, 11, 20, 49, 53)), /^20261211-204953$/);
});

test("POST /api/skill/invocation:原子改 disable-model-invocation,列表与真实会话同步,广播;包内 400;未知 404", async (t) => {
  await sealed(t, async ({ agentDir, cwd, list, post, loaderNames, events, hooks }) => {
    const file = path.join(agentDir, "skills", "a", "SKILL.md");
    const before = fs.readFileSync(file, "utf8");
    const bad = await post("/api/skill/invocation", { path: file });
    assert.equal(bad.res.code, 400);
    const a = (await list()).body.skills.find((s) => s.name === "a");
    const r = await post("/api/skill/invocation", { path: file, disable: true });
    assert.equal(r.res.code, 200, r.body.error);
    assert.equal(fs.readFileSync(file, "utf8"), before.replace("\n---\n", "\ndisable-model-invocation: true\n---\n"));
    assert.equal(r.body.skills.find((s) => s.name === "a").disableModelInvocation, true);
    assert.ok((await loaderNames()).includes("a"), "仅命令触发 ≠ 禁用,仍然加载");
    assert.deepEqual(events.at(-1), { t: "skills_changed", cwd });
    assert.equal(hooks.at(-1), cwd);
    const back = await post("/api/skill/invocation", { path: file, disable: false });
    assert.equal(back.res.code, 200);
    assert.equal(fs.readFileSync(file, "utf8"), before);
    const p = (await list()).body.skills.find((s) => s.name === "p");
    assert.equal((await post("/api/skill/invocation", { path: p.path, disable: true })).res.code, 400);
    assert.equal((await post("/api/skill/invocation", { path: "/nope/SKILL.md", disable: true })).res.code, 404);
  });
});

test("DELETE /api/skill:目录进 ~/.pi/agent/skills-trash,列表/会话同步;裸 .md 只动文件;包内 400;未知 404", async (t) => {
  await sealed(t, async ({ agentDir, list, del, loaderNames, events, cwd }) => {
    const a = (await list()).body.skills.find((s) => s.name === "a");
    const r = await del(a.path);
    assert.equal(r.res.code, 200, r.body.error);
    assert.equal(fs.existsSync(path.join(agentDir, "skills", "a")), false);
    const trash = fs.readdirSync(path.join(agentDir, "skills-trash"));
    assert.match(trash[0], /^a-\d{8}-\d{6}$/);
    assert.equal(fs.existsSync(path.join(agentDir, "skills-trash", trash[0], "SKILL.md")), true);
    assert.equal(r.body.trash, path.join(agentDir, "skills-trash", trash[0]));
    assert.equal(r.body.skills.some((s) => s.name === "a"), false);
    assert.equal((await loaderNames()).includes("a"), false);
    assert.deepEqual(events.at(-1), { t: "skills_changed", cwd });
    // skills 根下的裸 .md:只动那个文件,发现根目录不能没
    write(path.join(agentDir, "skills", "loose.md"), "---\nname: loose\ndescription: loose file\n---\n");
    assert.equal((await del(path.join(agentDir, "skills", "loose.md"))).body.ok, true);
    assert.equal(fs.existsSync(path.join(agentDir, "skills", "broken", "SKILL.md")), true);
    assert.equal(fs.existsSync(path.join(agentDir, "skills", "loose.md")), false);
    const p = (await list()).body.skills.find((s) => s.name === "p");
    assert.equal((await del(p.path)).res.code, 400);
    assert.equal((await del("/nope/SKILL.md")).res.code, 404);
  });
});

test("GET /api/skills?fresh=1 绕过 60s 缓存:AI 刚建好的 skill 立刻可见,普通 GET 仍走缓存", async (t) => {
  await sealed(t, async ({ agentDir, list, listFresh }) => {
    await list();
    write(path.join(agentDir, "skills", "newbie", "SKILL.md"), skillMd("newbie", "just made by AI"));
    assert.equal((await list()).body.skills.some((s) => s.name === "newbie"), false);
    assert.equal((await listFresh()).body.skills.some((s) => s.name === "newbie"), true);
    assert.equal((await list()).body.skills.some((s) => s.name === "newbie"), true, "fresh 的结果也回填缓存");
  });
});

test("syncSkillsToSessions + flushDirtySkills:忙碌会话记 skillsDirty,settled 后补 reload;全局改动刷全 cwd", async () => {
  const mk = (cwd, { streaming = false, compacting = false } = {}) => {
    const e = {
      cwd,
      reloads: 0,
      s: {
        isStreaming: streaming,
        isCompacting: compacting,
        async reload() {
          e.reloads++;
        },
      },
    };
    return e;
  };
  const idleSame = mk("/w/a");
  const busySame = mk("/w/a", { streaming: true });
  const compactSame = mk("/w/a", { compacting: true });
  const idleOther = mk("/w/b");
  const live = new Map([
    ["s1", idleSame],
    ["s2", busySame],
    ["s3", compactSame],
    ["s4", idleOther],
  ]);

  // 项目级改动:只刷 /w/a,空闲的立刻 reload,streaming/compacting 的打标
  await syncSkillsToSessions(live, "/w/a", { global: false });
  assert.equal(idleSame.reloads, 1);
  assert.equal(busySame.reloads, 0);
  assert.equal(busySame.skillsDirty, true);
  assert.equal(compactSame.reloads, 0);
  assert.equal(compactSame.skillsDirty, true);
  assert.equal(idleOther.reloads, 0);
  assert.equal(idleOther.skillsDirty, undefined);

  // 全局改动:所有 cwd 都会被覆盖
  await syncSkillsToSessions(live, "/w/a", { global: true });
  assert.equal(idleSame.reloads, 2);
  assert.equal(idleOther.reloads, 1);

  // 运行中 flush 不触发,保留 dirty;settled(isStreaming=false) 后补刷一次并清标
  assert.equal(await flushDirtySkills(busySame), false);
  assert.equal(busySame.skillsDirty, true);
  busySame.s.isStreaming = false;
  assert.equal(await flushDirtySkills(busySame), true);
  assert.equal(busySame.reloads, 1);
  assert.equal(busySame.skillsDirty, false);
  assert.equal(await flushDirtySkills(busySame), false, "清标后再调不重复 reload");

  // cmdLock 竞态:锁排在前面把会话置为 streaming 时,syncSkillsToSessions 退让为 skillsDirty 而不强刷
  const lock = createCmdLock();
  const race = mk("/w/c");
  const live2 = new Map([["sr", race]]);
  let release;
  const gate = new Promise((r) => (release = r));
  const first = lock.run("sr", async () => {
    await gate;
    race.s.isStreaming = true;
  });
  const syncP = syncSkillsToSessions(live2, "/w/c", { cmdLock: lock });
  release();
  await Promise.all([first, syncP]);
  assert.equal(race.reloads, 0);
  assert.equal(race.skillsDirty, true);
});

test("全局 skill 改动时 onSkillsChanged 传 global=true 且清全 cwd 缓存;项目改动传 global=false", async (t) => {
  const prevHome = process.env.HOME;
  const prevAgent = process.env.PI_CODING_AGENT_DIR;
  const root = tmpDir(t, "pibuddy-skills");
  const home = path.join(root, "home");
  const agentDir = path.join(root, "agent");
  const cwdA = path.join(root, "proj-a");
  const cwdB = path.join(root, "proj-b");
  fs.mkdirSync(home, { recursive: true });
  fs.mkdirSync(cwdA, { recursive: true });
  fs.mkdirSync(cwdB, { recursive: true });
  write(path.join(agentDir, "skills", "g", "SKILL.md"), skillMd("g", "global skill"));
  write(path.join(cwdA, ".pi", "skills", "p", "SKILL.md"), skillMd("p", "proj skill"));
  process.env.HOME = home;
  process.env.PI_CODING_AGENT_DIR = agentDir;
  const calls = [];
  const handle = createSkills({ defaultCwd: cwdA, onSkillsChanged: (c, meta) => calls.push({ c, ...meta }) });
  const call = async (method, urlPath, body) => {
    const res = mockRes();
    const req = { method, on() {}, destroy() {} };
    req.on = (ev, cb) => {
      if (ev === "data" && body !== undefined) queueMicrotask(() => cb(JSON.stringify(body)));
      if (ev === "end") queueMicrotask(() => cb());
      return req;
    };
    await handle(req, res, new URL(`http://127.0.0.1${urlPath}`));
    return { code: res.code, body: JSON.parse(res.body) };
  };
  try {
    // 预热 cwdB 缓存
    const b1 = await call("GET", `/api/skills?cwd=${encodeURIComponent(cwdB)}`);
    assert.equal(b1.body.skills.find((s) => s.name === "g").enabled, true);
    const gPath = b1.body.skills.find((s) => s.name === "g").path;
    // cwdA 有 .pi/skills:按 Pi 口径要先显式信任(与终端 pi 一样),项目 skill 才会加载
    const t = await call("POST", `/api/skills/trust?cwd=${encodeURIComponent(cwdA)}`);
    assert.equal(t.body.trusted, true);
    const a1 = await call("GET", `/api/skills?cwd=${encodeURIComponent(cwdA)}`);
    const pPath = a1.body.skills.find((s) => s.name === "p").path;

    // 改项目 skill(scope=project) → global:false
    await call("POST", `/api/skill/invocation?cwd=${encodeURIComponent(cwdA)}`, { path: pPath, disable: true });
    assert.deepEqual(calls.at(-1), { c: cwdA, global: false });

    // 改全局 skill(scope=user) → global:true,且 cwdB 缓存也一起失效
    await call("POST", `/api/skills/toggle?cwd=${encodeURIComponent(cwdA)}`, { scope: "user", path: gPath, enabled: false });
    assert.deepEqual(calls.at(-1), { c: cwdA, global: true });
    const b2 = await call("GET", `/api/skills?cwd=${encodeURIComponent(cwdB)}`);
    assert.equal(b2.body.skills.find((s) => s.name === "g").enabled, false);
  } finally {
    process.env.HOME = prevHome;
    if (prevAgent === undefined) delete process.env.PI_CODING_AGENT_DIR;
    else process.env.PI_CODING_AGENT_DIR = prevAgent;
  }
});

test("项目信任与 Pi 同口径:有 .pi/skills 但 trust.json 没记 → trusted:false、项目 skill 不加载;POST /api/skills/trust 写 trust.json 后加载;明确拒绝的目录仍算未信任", async (t) => {
  const prevHome = process.env.HOME;
  const prevAgent = process.env.PI_CODING_AGENT_DIR;
  const root = tmpDir(t, "pibuddy-skills");
  const home = path.join(root, "home");
  const agentDir = path.join(root, "agent");
  const cwd = path.join(root, "proj");
  const denied = path.join(root, "denied");
  fs.mkdirSync(home, { recursive: true });
  write(path.join(agentDir, "skills", "g", "SKILL.md"), skillMd("g", "global skill"));
  write(path.join(cwd, ".pi", "skills", "p", "SKILL.md"), skillMd("p", "proj skill"));
  write(path.join(denied, ".pi", "settings.json"), "{}");
  write(path.join(agentDir, "trust.json"), JSON.stringify({ [denied]: false }));
  process.env.HOME = home;
  process.env.PI_CODING_AGENT_DIR = agentDir;
  const handle = createSkills({ defaultCwd: cwd });
  const call = async (method, urlPath) => {
    const res = mockRes();
    await handle({ method, on() {}, destroy() {} }, res, new URL(`http://127.0.0.1${urlPath}`));
    return { code: res.code, body: JSON.parse(res.body) };
  };
  const q = (c) => `cwd=${encodeURIComponent(c)}`;
  try {
    const a = await call("GET", `/api/skills?${q(cwd)}`);
    assert.equal(a.body.trusted, false);
    assert.equal(a.body.skills.some((s) => s.name === "p"), false, "未信任的项目 skill 不该出现");
    assert.equal(a.body.skills.some((s) => s.name === "g"), true, "全局 skill 不受影响");

    const t = await call("POST", `/api/skills/trust?${q(cwd)}`);
    assert.equal(t.code, 200);
    assert.equal(t.body.trusted, true);
    assert.equal(t.body.skills.find((s) => s.name === "p")?.enabled, true);
    const store = JSON.parse(fs.readFileSync(path.join(agentDir, "trust.json"), "utf8"));
    assert.equal(Object.values(store).filter((v) => v === true).length, 1, "trust.json 记下这一条");
    assert.equal(store[denied], false, "别的目录的决定不动");
    const b = await call("GET", `/api/skills?${q(cwd)}&fresh=1`);
    assert.equal(b.body.trusted, true);

    const d = await call("GET", `/api/skills?${q(denied)}`);
    assert.equal(d.body.trusted, false, "trust.json 里的拒绝优先于\"目录里有配置\"");
  } finally {
    process.env.HOME = prevHome;
    if (prevAgent === undefined) delete process.env.PI_CODING_AGENT_DIR;
    else process.env.PI_CODING_AGENT_DIR = prevAgent;
  }
});
