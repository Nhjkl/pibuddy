import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { DefaultResourceLoader } from "@earendil-works/pi-coding-agent";
import {
  applyPackageToggle,
  applyProjectPackageOverride,
  applyProjectTopLevelOverride,
  applyTopLevelToggle,
  createSkills,
  localStamp,
  setFrontmatterFlag,
} from "../skills.mjs";

// /api/skills:联想列表 + 设置页管理(启停)。agentDir 用 PI_CODING_AGENT_DIR、家目录用 HOME 指临时目录密封,
// 绝不碰真实 ~/.pi/agent(toggle 会写 settings.json)。

const tmp = () => fs.mkdtempSync(path.join(os.tmpdir(), "pbs-skills-"));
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
async function sealed(fn) {
  const home = tmp();
  const agentDir = path.join(home, ".pi", "agent");
  const cwd = tmp();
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

test("GET /api/skills:全量含 scope/origin/package/valid + 诊断 + trusted;detail 只给列表内的路径", async () => {
  await sealed(async ({ cwd, pkg, list, get, handle }) => {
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

test("toggle 用户视图:写 settings.json 的 -/+ 模式,真实会话视角同步,生成备份,广播 skills_changed", async () => {
  await sealed(async ({ agentDir, cwd, list, toggle, loaderNames, events, hooks }) => {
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
    assert.equal((await toggle({ path: c.path, scope: "user", enabled: false })).res.code, 400); // 项目项只能在项目视图切
  });
});

test("toggle 项目视图:全局项三态写绝对路径 + 裸路径;项目项相对 .pi;包内 skill 走项目 packages 增量", async () => {
  await sealed(async ({ agentDir, cwd, list, toggle, loaderNames, pkg }) => {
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

test("toggle 用户视图包内 skill:packages[i] 字符串 → 对象,skills 记 -pat;真实会话视角同步", async () => {
  await sealed(async ({ agentDir, pkg, list, toggle, loaderNames }) => {
    const p = byName((await list()).body.skills).p;
    const r = await toggle({ path: p.path, scope: "user", enabled: false });
    assert.equal(r.res.code, 200, JSON.stringify(r.body));
    assert.deepEqual(readJson(path.join(agentDir, "settings.json")).packages, [{ source: pkg, skills: ["-skills/p/SKILL.md"] }]);
    assert.equal(byName(r.body.skills).p.enabled, false);
    assert.ok(!(await loaderNames()).includes("p"));
    const back = await toggle({ path: p.path, scope: "user", enabled: true });
    assert.deepEqual(readJson(path.join(agentDir, "settings.json")).packages, [{ source: pkg, skills: ["+skills/p/SKILL.md"] }]);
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

test("POST /api/skill/invocation:原子改 disable-model-invocation,列表与真实会话同步,广播;包内 400;未知 404", async () => {
  await sealed(async ({ agentDir, cwd, list, post, loaderNames, events, hooks }) => {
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

test("DELETE /api/skill:目录进 ~/.pi/agent/skills-trash,列表/会话同步;裸 .md 只动文件;包内 400;未知 404", async () => {
  await sealed(async ({ agentDir, list, del, loaderNames, events, cwd }) => {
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

test("GET /api/skills?fresh=1 绕过 60s 缓存:AI 刚建好的 skill 立刻可见,普通 GET 仍走缓存", async () => {
  await sealed(async ({ agentDir, list, listFresh }) => {
    await list();
    write(path.join(agentDir, "skills", "newbie", "SKILL.md"), skillMd("newbie", "just made by AI"));
    assert.equal((await list()).body.skills.some((s) => s.name === "newbie"), false);
    assert.equal((await listFresh()).body.skills.some((s) => s.name === "newbie"), true);
    assert.equal((await list()).body.skills.some((s) => s.name === "newbie"), true, "fresh 的结果也回填缓存");
  });
});
