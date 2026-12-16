// agent_defs_test.mjs — 子代理定义管理:renderAgentFile 往返 / upsert 校验 / toggle / 删除 / 路由与装配
import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { parseAgentMeta, listAgents, listAgentDefs, resetAgentCache } from "../subagents.mjs";
import { renderAgentFile, setAgentEnabled, createAgentDefs, sanitizeGenerated } from "../agent_defs.mjs";
import { handleMiscApi } from "../misc_routes.mjs";
import { trustProject } from "../trust.mjs";

// node --test 里 getAgentDir() 跟随 PI_CODING_AGENT_DIR(见 CLAUDE.md 测试技巧),每例自建隔离目录
function tmpAgentDir() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "pibuddy-agentdefs-"));
  fs.mkdirSync(path.join(dir, "agents"), { recursive: true });
  process.env.PI_CODING_AGENT_DIR = dir;
  return dir;
}

// fake req/res:直接打域路由 handle,覆盖装配级路径(参照 skills 测试手法)
function fakeReq(method, urlPath, body) {
  const u = new URL(`http://x${urlPath}`);
  return {
    method,
    url: u.pathname + u.search,
    headers: body ? { "content-type": "application/json" } : {},
    on(ev, fn) {
      // readBody 先挂 data 后挂 end,queueMicrotask FIFO 保证先 data 后 end → resolve(JSON.parse(body))
      if (ev === "data" && body) queueMicrotask(() => fn(JSON.stringify(body)));
      if (ev === "end") queueMicrotask(fn);
      return this;
    },
  };
}
function fakeRes() {
  const res = { statusCode: 0, chunks: [], headers: {} };
  res.writeHead = (code, headers) => {
    res.statusCode = code;
    Object.assign(res.headers, headers);
    return res;
  };
  res.end = (c) => {
    res.chunks.push(String(c));
    return res;
  };
  res.json = undefined;
  return res;
}

async function call(handle, method, urlPath, body) {
  const u = new URL(`http://x${urlPath}`);
  const req = fakeReq(method, urlPath, body);
  const res = fakeRes();
  const handled = await handle(req, res, u);
  return { handled, code: res.statusCode, body: res.chunks.length ? JSON.parse(res.chunks.join("")) : null };
}

test("renderAgentFile → parseAgentMeta 往返一致;空字段不落键", () => {
  const text = renderAgentFile({
    name: "scout", description: "侦察兵", tools: ["read", "grep"], model: "bigmodel/glm-5.4",
    thinking: "high", readonly: false, enabled: false, body: "# 角色\n负责摸清仓库。",
  });
  const meta = parseAgentMeta(text, "/x/agents/scout.md");
  assert.equal(meta.name, "scout");
  assert.equal(meta.description, "侦察兵");
  assert.deepEqual(meta.tools, ["read", "grep"]);
  assert.equal(meta.model, "bigmodel/glm-5.4");
  assert.equal(meta.thinking, "high");
  assert.equal(meta.readonly, false);
  assert.equal(meta.enabled, false);
  assert.equal(meta.body.trim(), "# 角色\n负责摸清仓库。", "正文以文件尾换行落盘,读回时视同 trim");
  const min = renderAgentFile({ name: "a", description: "b" });
  assert.ok(!min.includes("model:"), "空 model 不应写出");
  assert.ok(!min.includes("tools:"), "空 tools 不应写出");
  assert.ok(min.includes("enabled: true"), "enabled 恒写");
});

test("renderAgentFile:readonly 不写 tools;描述含引号/换行仍能安全往返", () => {
  const text = renderAgentFile({ name: "ro", description: '带"引号"与\n换行', readonly: true, tools: ["read", "bash"] });
  const meta = parseAgentMeta(text, "/x/agents/ro.md");
  assert.equal(meta.readonly, true);
  assert.deepEqual(meta.tools, ["read", "grep", "find", "ls"]); // readonly 锁回只读四件套
  // 行内换行折空格;仅剥首尾引号,内嵌引号原样保留(剥引号只为防 YAML 歧义)
  assert.equal(meta.description, '带"引号"与 换行');
});

test("upsert:校验与 overwrite 保护(fake 路由)", async () => {
  const agentDir = tmpAgentDir();
  const cwd = fs.mkdtempSync(path.join(os.tmpdir(), "pibuddy-cwd-"));
  const handle = createAgentDefs({ defaultCwd: cwd, gSend: () => {} });
  const post = (b, q = "?cwd=x") => call(handle, "POST", `/api/agent${q}`, b);
  assert.equal((await post({ name: "Bad Name", description: "x" })).code, 400, "非法名称");
  assert.equal((await post({ name: "ok", description: "" })).code, 400, "空描述");
  assert.equal((await post({ name: "ok", description: "x", tools: "not-array" })).code, 400, "tools 非数组");
  assert.equal((await post({ name: "ok", description: "x" })).code, 200);
  assert.equal((await post({ name: "ok", description: "x" })).code, 409, "已存在需 overwrite");
  assert.equal((await post({ name: "ok", description: "x", overwrite: true })).code, 200);
  assert.ok(fs.existsSync(path.join(agentDir, "agents", "ok.md")));
  fs.rmSync(agentDir, { recursive: true, force: true });
  resetAgentCache();
});

test("upsert:项目作用域需信任;未信任 400,信任后落 <cwd>/.pi/agents", async () => {
  const agentDir = tmpAgentDir();
  const cwd = fs.mkdtempSync(path.join(os.tmpdir(), "pibuddy-cwd-"));
  // 与 Pi TUI 同口径:cwd 里有 .pi/settings.json 这类资源才算「需信任」;空目录默认已信任,造不出来拒绝路径
  fs.mkdirSync(path.join(cwd, ".pi"), { recursive: true });
  fs.writeFileSync(path.join(cwd, ".pi", "settings.json"), "{}");
  const handle = createAgentDefs({ defaultCwd: cwd, gSend: () => {} });
  const q = `?cwd=${encodeURIComponent(cwd)}`;
  const r1 = await call(handle, "POST", `/api/agent${q}`, { name: "proj", description: "项目级", scope: "project" });
  assert.equal(r1.code, 400, "未信任项目不能建");
  trustProject(cwd, agentDir); // 走 SDK ProjectTrustStore 写 <agentDir>/trust.json,与 TUI 共用同一份
  const r2 = await call(handle, "POST", `/api/agent${q}`, { name: "proj", description: "项目级", scope: "project" });
  assert.equal(r2.code, 200);
  assert.ok(fs.existsSync(path.join(cwd, ".pi", "agents", "proj.md")));
  assert.equal(r2.body.agents.find((a) => a.name === "proj").scope, "project");
  fs.rmSync(agentDir, { recursive: true, force: true });
  fs.rmSync(cwd, { recursive: true, force: true });
  resetAgentCache();
});

test("listAgentDefs:含禁用项;启用用户级遮蔽项目级(shadowed),禁用用户级不遮蔽", () => {
  const agentDir = tmpAgentDir();
  const cwd = fs.mkdtempSync(path.join(os.tmpdir(), "pibuddy-cwd-"));
  fs.writeFileSync(path.join(agentDir, "agents", "u-on.md"), "---\nname: dup\ndescription: 全局启用\n---");
  fs.writeFileSync(path.join(agentDir, "agents", "u-off.md"), "---\nname: off\ndescription: 全局禁用\nenabled: false\n---");
  fs.mkdirSync(path.join(cwd, ".pi", "agents"), { recursive: true });
  trustProject(cwd, agentDir); // .pi/agents 本身就是需信任资源,不显式信任则项目目录不进扫描
  fs.writeFileSync(path.join(cwd, ".pi", "agents", "dup.md"), "---\nname: dup\ndescription: 项目版\n---");
  fs.writeFileSync(path.join(cwd, ".pi", "agents", "off.md"), "---\nname: off\ndescription: 项目补位\n---");
  resetAgentCache();
  const defs = listAgentDefs(cwd, agentDir);
  const byName = Object.fromEntries(defs.map((a) => [a.name, a])); // 同名后者胜出:全局版在前、项目版在后
  assert.equal(byName.dup.shadowed, true, "启用用户级遮蔽项目级");
  assert.equal(byName.off.shadowed, false, "禁用用户级不遮蔽");
  const offUser = defs.find((a) => a.name === "off" && a.origin === "user");
  const offProj = defs.find((a) => a.name === "off" && a.origin === "project");
  assert.equal(offUser.enabled, false);
  assert.equal(offProj.enabled, true, "项目补位在运行时生效");
  const roster = listAgents(cwd, agentDir).map((a) => a.name);
  // 运行时名册:用户级 dup(遮蔽住项目级 dup)+ 项目级 off(用户级 off 禁用不遮蔽,项目补位生效)
  assert.deepEqual(roster.sort(), ["dup", "off"]);
  assert.equal(defs.find((a) => a.name === "off").body, "", "body 缺省空串");
  fs.rmSync(agentDir, { recursive: true, force: true });
  fs.rmSync(cwd, { recursive: true, force: true });
  resetAgentCache();
});

test("toggle:改已有行 / 插缺失行 / 无 frontmatter 补块;写后名册立即可见", async () => {
  const agentDir = tmpAgentDir();
  const cwd = fs.mkdtempSync(path.join(os.tmpdir(), "pibuddy-cwd-"));
  const file = path.join(agentDir, "agents", "t.md");
  fs.writeFileSync(file, "---\nname: t\ndescription: x\nenabled: true\n---\n正文");
  assert.ok(setAgentEnabled(fs.readFileSync(file, "utf8"), false).includes("enabled: false"));
  fs.writeFileSync(file, "---\nname: t2\ndescription: x\n---\n正文");
  const inserted = setAgentEnabled(fs.readFileSync(file, "utf8"), false);
  assert.ok(inserted.startsWith("---\nenabled: false\n"));
  assert.equal(parseAgentMeta(inserted, file).enabled, false);
  const bare = setAgentEnabled("只有正文", false);
  assert.equal(parseAgentMeta(bare, file).enabled, false);
  // 路由级 toggle:enabled:true → false,响应带回新列表,名册立即少一个
  fs.writeFileSync(file, renderAgentFile({ name: "t3", description: "x", enabled: true }));
  resetAgentCache();
  const handle = createAgentDefs({ defaultCwd: cwd, gSend: () => {} });
  const r = call(handle, "POST", "/api/agent/toggle", { path: file });
  const res = await r;
  assert.equal(res.code, 200);
  assert.equal(res.body.enabled, false);
  assert.equal(listAgents(cwd, agentDir).length, 0, "写后缓存已重置,名册立即反映");
  fs.rmSync(agentDir, { recursive: true, force: true });
  fs.rmSync(cwd, { recursive: true, force: true });
  resetAgentCache();
});

test("remove:进 agents-trash;越界 path 400", async () => {
  const agentDir = tmpAgentDir();
  const cwd = fs.mkdtempSync(path.join(os.tmpdir(), "pibuddy-cwd-"));
  const file = path.join(agentDir, "agents", "gone.md");
  fs.writeFileSync(file, renderAgentFile({ name: "gone", description: "x" }));
  const handle = createAgentDefs({ defaultCwd: cwd, gSend: () => {} });
  const outside = path.join(cwd, "secret.md");
  fs.writeFileSync(outside, "x");
  assert.equal((await call(handle, "DELETE", `/api/agent?path=${encodeURIComponent(outside)}`)).code, 400, "目录外拒删");
  const r = await call(handle, "DELETE", `/api/agent?path=${encodeURIComponent(file)}`);
  assert.equal(r.code, 200);
  assert.ok(!fs.existsSync(file));
  const trash = r.body.trash;
  assert.ok(trash.startsWith(path.join(agentDir, "agents-trash")) && fs.existsSync(trash), "回收站有副本");
  assert.equal(r.body.agents.length, 0);
  fs.rmSync(agentDir, { recursive: true, force: true });
  fs.rmSync(cwd, { recursive: true, force: true });
  resetAgentCache();
});

test("GET /api/agents 返回全量 + trusted;overview 计数区分 count/enabled", async () => {
  const agentDir = tmpAgentDir();
  const cwd = fs.mkdtempSync(path.join(os.tmpdir(), "pibuddy-cwd-"));
  fs.writeFileSync(path.join(agentDir, "agents", "a.md"), "---\nname: a\ndescription: x\n---");
  fs.writeFileSync(path.join(agentDir, "agents", "b.md"), "---\nname: b\ndescription: x\nenabled: false\n---");
  const handle = createAgentDefs({ defaultCwd: cwd, gSend: () => {} });
  const r = await call(handle, "GET", `/api/agents?cwd=${encodeURIComponent(cwd)}`);
  assert.equal(r.code, 200);
  assert.equal(r.body.agents.length, 2);
  assert.equal(r.body.cwd, cwd);
  const ov = await handle.overview(cwd);
  assert.deepEqual(ov, { count: 2, enabled: 1 });
  fs.rmSync(agentDir, { recursive: true, force: true });
  fs.rmSync(cwd, { recursive: true, force: true });
  resetAgentCache();
});

test("装配级:/api/overview 回包含 agents 键(misc_routes + agents 取数器)", async () => {
  const agentDir = tmpAgentDir();
  const cwd = fs.mkdtempSync(path.join(os.tmpdir(), "pibuddy-cwd-"));
  const res = fakeRes();
  const u = new URL(`http://x/api/overview?cwd=${encodeURIComponent(cwd)}`);
  const handled = await handleMiscApi(
    { method: "GET", url: u.pathname + u.search, headers: {}, on() {} },
    res,
    u,
    { agents: async () => ({ count: 3, enabled: 2 }) }, // 其余域不注 → null
  );
  assert.ok(handled);
  const body = JSON.parse(res.chunks.join(""));
  assert.deepEqual(body.agents, { count: 3, enabled: 2 });
  fs.rmSync(agentDir, { recursive: true, force: true });
  fs.rmSync(cwd, { recursive: true, force: true });
});

test("sanitizeGenerated:slug 化/冲突后缀/readonly 与工具收口", () => {
  const exists = (f) => ["a.md", "b.md"].includes(f);
  const g = sanitizeGenerated(
    { name: "Doc Review! 审查", description: "多\n行\n描述", tools: ["read", "nonsense", "write"], readonly: true, body: " x " },
    exists,
  );
  assert.equal(g.name, "doc-review");
  assert.equal(g.description, "多 行 描述");
  assert.deepEqual(g.tools, [], "readonly 清空工具");
  assert.equal(g.readonly, true);
  assert.equal(g.body, "x");
  // 非 readonly 空工具兜底四件套;非法工具被滤掉;冲突自动 -2
  const g2 = sanitizeGenerated({ name: "b", tools: ["nonsense"] }, exists);
  assert.equal(g2.name, "b-2");
  assert.deepEqual(g2.tools, ["read", "grep", "find", "ls"]);
  // 全非法 slug 兜底时间戳名(可过 NAME_RE)
  const g3 = sanitizeGenerated({ name: "!!!" }, () => false);
  assert.match(g3.name, /^agent-\d/);
});

test("generate 路由:假生成器落盘/冲突后缀/错误路径", async () => {
  const agentDir = tmpAgentDir();
  const cwd = fs.mkdtempSync(path.join(os.tmpdir(), "pibuddy-cwd-"));
  const sent = [];
  const gen = async () => ({ name: "Doc Review", description: "审查文档", tools: ["read", "grep"], readonly: false, body: "负责审查" });
  const handle = createAgentDefs({ defaultCwd: cwd, gSend: (ev) => sent.push(ev.t), generateDefinition: gen });
  const post = (b) => call(handle, "POST", "/api/agent/generate", b);
  assert.equal((await post({ prompt: " " })).code, 400, "空描述");
  const r1 = await post({ prompt: "帮我审查文档" });
  assert.equal(r1.code, 200);
  assert.equal(r1.body.name, "doc-review");
  const meta1 = parseAgentMeta(fs.readFileSync(path.join(agentDir, "agents", "doc-review.md"), "utf8"), "p");
  assert.equal(meta1.name, "doc-review");
  assert.equal(meta1.enabled, true);
  const r2 = await post({ prompt: "再生成一个文档审查" });
  assert.equal(r2.body.name, "doc-review-2", "同名冲突自动后缀");
  assert.ok(sent.includes("agents_changed"));
  // 假生成器失败路径:null / throw
  const bad = createAgentDefs({ defaultCwd: cwd, gSend: () => {}, generateDefinition: async () => null });
  assert.equal((await call(bad, "POST", "/api/agent/generate", { prompt: "x" })).code, 502);
  const throwing = createAgentDefs({ defaultCwd: cwd, gSend: () => {}, generateDefinition: async () => { throw new Error("boom"); } });
  const rt = await call(throwing, "POST", "/api/agent/generate", { prompt: "x" });
  assert.equal(rt.code, 502);
  assert.match(rt.body.error, /生成失败:boom/);
  // project 未信任 → 400(cwd 带 .pi/settings.json 才是需信任资源;/tmp 这类裸目录视为已信任)
  const projCwd = fs.mkdtempSync(path.join(os.tmpdir(), "pibuddy-projgen-"));
  fs.mkdirSync(path.join(projCwd, ".pi"), { recursive: true });
  fs.writeFileSync(path.join(projCwd, ".pi", "settings.json"), "{}");
  const proj = createAgentDefs({ defaultCwd: cwd, gSend: () => {}, generateDefinition: gen });
  assert.equal((await call(proj, "POST", `/api/agent/generate?cwd=${encodeURIComponent(projCwd)}`, { prompt: "x", scope: "project" })).code, 400);
  fs.rmSync(projCwd, { recursive: true, force: true });
  fs.rmSync(agentDir, { recursive: true, force: true });
  fs.rmSync(cwd, { recursive: true, force: true });
  resetAgentCache();
});
