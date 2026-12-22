import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { execFile } from "node:child_process";
import { EventEmitter } from "node:events";
import { createWorktrees, slugify, taskSlug, registeredPaths } from "../worktrees.mjs";
import { isProjectTrusted, trustProject } from "../trust.mjs";
import { tmpDir } from "./helpers.mjs";

// /api/worktrees 域测试:临时真 git repo + agentDir 用 PI_CODING_AGENT_DIR 密封到
// 临时目录(读写 trust.json),绝不碰真实 ~/.pi/agent。断言用 realpath 后的路径。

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

function mockReq(body, method = "POST") {
  const req = new EventEmitter();
  req.method = method;
  queueMicrotask(() => {
    if (body !== undefined) req.emit("data", JSON.stringify(body));
    req.emit("end");
  });
  return req;
}

const jget = (res) => (res.body ? JSON.parse(res.body) : null);

const seal = (dir) => {
  const saved = process.env.PI_CODING_AGENT_DIR;
  process.env.PI_CODING_AGENT_DIR = dir;
  return () => {
    if (saved === undefined) delete process.env.PI_CODING_AGENT_DIR;
    else process.env.PI_CODING_AGENT_DIR = saved;
  };
};

const run = (cmd, args, opts) =>
  new Promise((resolve, reject) => {
    execFile(cmd, args, opts, (e, stdout, stderr) => {
      if (e) {
        e.stdout = String(stdout);
        e.stderr = String(stderr);
        reject(e);
      } else resolve(String(stdout));
    });
  });

const git = (cwd, ...args) => run("git", ["-c", "user.email=t@t", "-c", "user.name=t", ...args], { cwd });

// 临时真 git repo:<dir>/<name>,git init + 一次空 commit;返回 realpath 后的 toplevel
async function initRepo(t, name = "proj") {
  const dir = tmpDir(t, "pibuddy-wt");
  const top = path.join(dir, name);
  fs.mkdirSync(top, { recursive: true });
  await git(top, "init");
  await git(top, "commit", "--allow-empty", "-m", "init");
  return { dir, top: fs.realpathSync(top) };
}

const wtRootOf = (top) => path.join(path.dirname(top), path.basename(top) + "-wt");

function sealedAgent(t) {
  const agent = tmpDir(t, "pibuddy-wt-agent");
  const restore = seal(agent);
  t.after(restore);
  return agent;
}

test("slugify: 中文/符号/空串", () => {
  const s = slugify("修 复-Login!登录");
  assert.match(s, /^[a-z0-9\-_]+$/); // 只含 [a-z0-9-_]
  assert.ok(s.length > 0); // 非空
  assert.ok(s.length <= 24); // ≤24 字符
  assert.equal(slugify(""), "wt"); // 空串兜底
  assert.ok(slugify("Fix-Login").includes("fix-login")); // 大写先转小写再过滤
});

test("create: 建 worktree+分支+include+信任继承", async (t) => {
  const agent = sealedAgent(t);
  const { top } = await initRepo(t);
  fs.writeFileSync(path.join(top, ".env"), "SECRET=1\n"); // include 复制表成员(未跟踪也复制)
  trustProject(top, agent); // 源已信 → worktree 继承信任

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false });
  const r = await wt.create({ repo: top });

  // 自动名 = 待定名前缀 + 4 位 hex 随机后缀
  assert.match(r.name, /^wt-tmp-[0-9a-f]{4}$/);
  // 目录在 <top父>/<top名>-wt/<name>/ 下
  assert.equal(r.path, path.join(wtRootOf(top), r.name));
  assert.ok(fs.existsSync(r.path));
  // 分支 pibuddy/<name>
  assert.equal(r.branch, `pibuddy/${r.name}`);
  const heads = await git(top, "branch", "--list", r.branch);
  assert.ok(heads.trim().length > 0, "分支应存在");
  // include:.env 已复制进新 worktree
  assert.equal(fs.readFileSync(path.join(r.path, ".env"), "utf8"), "SECRET=1\n");
  // 信任继承:worktree 已信
  assert.equal(isProjectTrusted(r.path, agent), true);
  // 返回值含 top 与 rel===''(入参即 toplevel)
  assert.equal(r.top, top);
  assert.equal(r.rel, "");
});

test("create: 源未信不继承", async (t) => {
  const agent = sealedAgent(t);
  const { top } = await initRepo(t);
  // 源带需信任资源(.pi/settings.json)且未做信任决定 → 源未信;
  // 提交进 repo,worktree checkout 也带该资源:只有误继承(写 trust.json)才会变可信
  fs.mkdirSync(path.join(top, ".pi"), { recursive: true });
  fs.writeFileSync(path.join(top, ".pi", "settings.json"), "{}\n");
  await git(top, "add", "-A");
  await git(top, "commit", "-m", "pi");
  assert.equal(isProjectTrusted(top, agent), false); // 前置:源确实未信

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false });
  const r = await wt.create({ repo: top });
  assert.equal(isProjectTrusted(r.path, agent), false); // 信任不放大
});

test("create: 子目录入参归一", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);
  fs.mkdirSync(path.join(top, "sub"), { recursive: true });

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false });
  const r = await wt.create({ repo: path.join(top, "sub") });
  // worktree 锚定 toplevel:建在 <top>-wt/ 下,rel 记录入参相对 toplevel 的路径
  assert.ok(r.path.startsWith(wtRootOf(top) + path.sep));
  assert.equal(r.rel, "sub");
  assert.equal(r.top, top);
});

test("create: 非 git repo 400", async (t) => {
  sealedAgent(t);
  const dir = tmpDir(t, "pibuddy-wt-nogit"); // 无 git 的普通目录

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false });
  let res = mockRes();
  await wt.handle(mockReq({ repo: dir }, "POST"), res, new URL("http://x/api/worktrees"));
  assert.equal(res.code, 400);

  // GET 对非 repo 目录同样 400,不抛未处理异常
  res = mockRes();
  await wt.handle(
    mockReq(undefined, "GET"),
    res,
    new URL(`http://x/api/worktrees?repo=${encodeURIComponent(dir)}`),
  );
  assert.equal(res.code, 400);
});

test("create: 重名 409", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false });
  await wt.create({ repo: top, name: "fix-login" }); // 显式名不再加后缀
  const res = mockRes();
  await wt.handle(mockReq({ repo: top, name: "fix-login" }, "POST"), res, new URL("http://x/api/worktrees"));
  assert.equal(res.code, 409);
});

test("list: 只列 -wt 下,含 dirty/branch", async (t) => {
  sealedAgent(t);
  const { dir, top } = await initRepo(t);

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false });
  const r = await wt.create({ repo: top });
  fs.writeFileSync(path.join(r.path, "scratch.txt"), "dirty\n"); // 未跟踪文件 → dirty

  let items = await wt.list(top);
  assert.equal(items.length, 1);
  assert.equal(items[0].name, r.name);
  assert.equal(items[0].path, r.path);
  assert.equal(items[0].dirty, true);
  assert.ok(items[0].branch.startsWith("pibuddy/"));

  // 外部手工 worktree(不在 <top>-wt/ 下)不列出
  await run("git", ["worktree", "add", path.join(dir, "manual-wt")], { cwd: top });
  items = await wt.list(top);
  assert.equal(items.length, 1);
  assert.equal(items[0].path, r.path);
});

test("list: sessionStats 注入 → 条目带 sessionCount/running,未注入/查不到一律 0", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);

  const statsMap = new Map();
  const wt = createWorktrees({
    getLive: () => new Map(),
    occupied: () => false,
    sessionStats: async () => statsMap, // 桩:与 workspaces.stats 同形状 Map<cwd,{count,running}>
  });
  const a = await wt.create({ repo: top, name: "counted" });
  await wt.create({ repo: top, name: "uncounted" });
  statsMap.set(a.path, { count: 2, running: 1 });

  const items = await wt.list(top);
  const by = Object.fromEntries(items.map((i) => [i.name, i]));
  assert.deepEqual(
    { count: by.counted.sessionCount, running: by.counted.running },
    { count: 2, running: 1 },
  );
  assert.equal(by.uncounted.sessionCount, 0);
  assert.equal(by.uncounted.running, 0);

  // 未注入 sessionStats 的实例:计数一律 0,不报错
  const bare = createWorktrees({ getLive: () => new Map(), occupied: () => false });
  const bareItems = await bare.list(top);
  assert.ok(bareItems.every((i) => i.sessionCount === 0 && i.running === 0));
});

test("remove: clean 成功/dirty 拒绝/force 放行", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);

  let invalidated = 0;
  const wt = createWorktrees({
    getLive: () => new Map(),
    occupied: () => false,
    invalidateWs: () => invalidated++, // 计数桩:remove 落盘成功才作废工作区派生缓存
  });

  // ① clean 移除成功,目录消失
  const a = await wt.create({ repo: top, name: "clean-one" });
  assert.deepEqual(await wt.remove(top, a.name), { ok: true });
  assert.ok(!fs.existsSync(a.path));
  assert.equal(invalidated, 1, "remove 成功后 invalidateWs 恰被调一次");

  // ② dirty 拒绝(409),目录仍在
  const b = await wt.create({ repo: top, name: "dirty-one" });
  fs.writeFileSync(path.join(b.path, "uncommitted.txt"), "x\n");
  let res = mockRes();
  await wt.handle(
    mockReq({ repo: top, name: b.name }, "POST"),
    res,
    new URL("http://x/api/worktrees/remove"),
  );
  assert.equal(res.code, 409);
  assert.ok(fs.existsSync(b.path));
  assert.equal(invalidated, 1, "dirty 拒绝不作废");

  // ③ force 放行:目录消失,分支一律保留
  res = mockRes();
  await wt.handle(
    mockReq({ repo: top, name: b.name, force: true }, "POST"),
    res,
    new URL("http://x/api/worktrees/remove"),
  );
  assert.equal(res.code, 200);
  assert.ok(!fs.existsSync(b.path));
  assert.equal(invalidated, 2, "force 放行同样作废");
  assert.ok(!fs.existsSync(wtRootOf(top)), "末树移除后空的 -wt 根目录不落盘");
  const heads = await git(top, "branch", "--list", b.branch);
  assert.ok(heads.trim().length > 0, "分支应保留");
});

test("remove: occupied 409 即便 force", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => true });
  const r = await wt.create({ repo: top });

  // occupied 命中:force 也不豁免,目录必须仍在
  let res = mockRes();
  await wt.handle(
    mockReq({ repo: top, name: r.name, force: true }, "POST"),
    res,
    new URL("http://x/api/worktrees/remove"),
  );
  assert.equal(res.code, 409);
  assert.ok(fs.existsSync(r.path));

  // live 表命中同样 409(活会话在 worktree 内)
  const liveWt = createWorktrees({
    getLive: () => new Map([["s1", { cwd: r.path }]]),
    occupied: () => false,
  });
  res = mockRes();
  await liveWt.handle(
    mockReq({ repo: top, name: r.name }, "POST"),
    res,
    new URL("http://x/api/worktrees/remove"),
  );
  assert.equal(res.code, 409);
  assert.ok(fs.existsSync(r.path));
});

test("remove: name 路径穿越 404,外部目录原封不动", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false });

  // ../escape 经 join+resolve 归一后落在 -wt 根之外(<top 同级>/escape):
  // 先建该外部目录(模拟外部手工 worktree),断言 404 且内容原封不动
  const escapeDir = path.resolve(wtRootOf(top), "..", "escape");
  fs.mkdirSync(escapeDir, { recursive: true });
  fs.writeFileSync(path.join(escapeDir, "keep.txt"), "keep\n");
  let res = mockRes();
  await wt.handle(
    mockReq({ repo: top, name: "../escape" }, "POST"),
    res,
    new URL("http://x/api/worktrees/remove"),
  );
  assert.equal(res.code, 404);
  assert.equal(jget(res).error.includes("not found"), true);
  assert.ok(fs.existsSync(path.join(escapeDir, "keep.txt")), "根外目录不被误删");

  // 多级穿越同样 404
  res = mockRes();
  await wt.handle(
    mockReq({ repo: top, name: "../../outside" }, "POST"),
    res,
    new URL("http://x/api/worktrees/remove"),
  );
  assert.equal(res.code, 404);

  // 正当名不受影响:仍按既有流程走(不存在 → 404 not found 且不误删根外目录)
  res = mockRes();
  await wt.handle(
    mockReq({ repo: top, name: "no-such-wt" }, "POST"),
    res,
    new URL("http://x/api/worktrees/remove"),
  );
  assert.equal(res.code, 404);
  assert.ok(fs.existsSync(path.join(escapeDir, "keep.txt")));
});

// ---------- merge: POST /api/worktrees/merge {repo, name} ----------

const callMerge = async (wt, body) => {
  const res = mockRes();
  await wt.handle(mockReq(body, "POST"), res, new URL("http://x/api/worktrees/merge"));
  return res;
};

const commitFile = async (cwd, file, content, msg) => {
  fs.mkdirSync(path.dirname(path.join(cwd, file)), { recursive: true });
  fs.writeFileSync(path.join(cwd, file), content);
  await git(cwd, "add", "-A");
  await git(cwd, "commit", "-m", msg);
};

test("merge: fast-forward 成功 200+branch,主检出收到 wt 提交", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false });
  const r = await wt.create({ repo: top, name: "ff-one" });
  await commitFile(r.path, "feat.txt", "from wt\n", "wt commit");

  const res = await callMerge(wt, { repo: top, name: r.name });
  assert.equal(res.code, 200);
  const j = jget(res);
  assert.equal(j.merged, true);
  assert.equal(j.branch, r.branch);
  assert.equal(j.upToDate, undefined);
  assert.ok(typeof j.detail === "string" && j.detail.length > 0);
  assert.equal(fs.readFileSync(path.join(top, "feat.txt"), "utf8"), "from wt\n");
  assert.equal(
    (await git(top, "rev-parse", "HEAD")).trim(),
    (await git(top, "rev-parse", r.branch)).trim(),
  );
});

test("merge: 已合并(无新提交)upToDate:true", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false });
  const r = await wt.create({ repo: top, name: "up-to-date" });
  await commitFile(r.path, "a.txt", "1\n", "wt commit");
  assert.equal((await callMerge(wt, { repo: top, name: r.name })).code, 200);

  const res = await callMerge(wt, { repo: top, name: r.name });
  assert.equal(res.code, 200);
  assert.equal(jget(res).merged, true);
  assert.equal(jget(res).upToDate, true);
});

test("merge: 冲突 409 merge-conflict 带 files,abort 后两边回干净", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);
  await commitFile(top, "shared.txt", "base\n", "base");

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false });
  const r = await wt.create({ repo: top, name: "conf-one" });
  await commitFile(r.path, "shared.txt", "from wt\n", "wt side");
  await commitFile(top, "shared.txt", "from main\n", "main side");

  const res = await callMerge(wt, { repo: top, name: r.name });
  assert.equal(res.code, 409);
  const j = jget(res);
  assert.equal(j.error, "merge-conflict");
  assert.deepEqual(j.files, ["shared.txt"]);
  // abort 成功:主检出不剩 MERGE_HEAD,两边 porcelain 均空
  await assert.rejects(() => git(top, "rev-parse", "-q", "--verify", "MERGE_HEAD"));
  assert.equal((await git(top, "status", "--porcelain")).trim(), "");
  assert.equal((await git(r.path, "status", "--porcelain")).trim(), "");
});

test("merge: wt 有未提交改动 409 worktree-dirty", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false });
  const r = await wt.create({ repo: top, name: "wt-dirty" });
  fs.writeFileSync(path.join(r.path, "wip.txt"), "wip\n");

  const res = await callMerge(wt, { repo: top, name: r.name });
  assert.equal(res.code, 409);
  assert.equal(jget(res).error, "worktree-dirty");
});

test("merge: 主检出有未提交改动 409 main-dirty", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false });
  const r = await wt.create({ repo: top, name: "main-dirty" });
  fs.writeFileSync(path.join(top, "wip.txt"), "wip\n");

  const res = await callMerge(wt, { repo: top, name: r.name });
  assert.equal(res.code, 409);
  assert.equal(jget(res).error, "main-dirty");
});

test("merge: 占用(wt 或主检出有活会话)409 occupied 带 cwds", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);

  const wt = createWorktrees({
    getLive: () => new Map(),
    occupied: () => false,
    occupiedSession: () => true,
  });
  const r = await wt.create({ repo: top, name: "occ-one" });
  let res = await callMerge(wt, { repo: top, name: r.name });
  assert.equal(res.code, 409);
  assert.equal(jget(res).error, "occupied");
  assert.ok(Array.isArray(jget(res).cwds));

  // live 表里 cwd 落在主检出的会话同样命中,cwds 报出该 cwd
  const liveWt = createWorktrees({
    getLive: () => new Map([["s1", { cwd: top }]]),
    occupied: () => false,
  });
  res = await callMerge(liveWt, { repo: top, name: r.name });
  assert.equal(res.code, 409);
  assert.equal(jget(res).error, "occupied");
  assert.deepEqual(jget(res).cwds, [top]);
});

test("merge: 未知 name 与 ../ 穿越 404(先于占用检查),缺 name 400", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);

  // occupiedSession 恒真:穿越/未知都必须先 404,不能落到 409 occupied
  const wt = createWorktrees({
    getLive: () => new Map(),
    occupied: () => false,
    occupiedSession: () => true,
  });
  await wt.create({ repo: top, name: "known" });

  let res = await callMerge(wt, { repo: top, name: "no-such-wt" });
  assert.equal(res.code, 404);
  assert.equal(jget(res).error, "not-found");

  res = await callMerge(wt, { repo: top, name: "../escape" });
  assert.equal(res.code, 404);
  assert.equal(jget(res).error, "not-found");

  res = await callMerge(wt, { repo: top });
  assert.equal(res.code, 400);
});

// ---------- rename: POST /api/worktrees/rename {repo, name, newName} ----------

test("taskSlug: CJK/空白折叠/截断/空", () => {
  assert.equal(taskSlug("修复登录表单"), "修复登录表单"); // CJK 直通
  assert.equal(taskSlug("  Fix login !!  "), "Fix-login-"); // trim + 空白折叠 + 非法段截断
  assert.equal(taskSlug("一二三四五六七八九十一二三四五六七八九十超长"), "一二三四五六七八九十一二三四五六"); // >16 截前 16 字
  assert.equal(taskSlug("Fix login!!"), "Fix-login"); // 非法尾段丢弃(hint 允许截断,newName 不允许)
  assert.equal(taskSlug("!!!"), null); // 全非法 → null
  assert.equal(taskSlug("..."), null);
  assert.equal(taskSlug(""), null);
  assert.equal(taskSlug(undefined), null);
});

const callRename = async (wt, body) => {
  const res = mockRes();
  await wt.handle(mockReq(body, "POST"), res, new URL("http://x/api/worktrees/rename"));
  return res;
};

test("rename: 成功改目录与分支,旧路径消失", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false });
  const r = await wt.create({ repo: top, name: "old-one" });
  const res = await callRename(wt, { repo: top, name: r.name, newName: "新 名" });
  assert.equal(res.code, 200);
  assert.deepEqual(jget(res), { renamed: true, name: "新-名", branch: "pibuddy/新-名" }); // 空白折叠进合法名
  assert.ok(!fs.existsSync(r.path), "旧目录应不存在");
  assert.ok(fs.existsSync(path.join(wtRootOf(top), "新-名")), "新目录应存在");
  assert.ok((await git(top, "branch", "--list", "pibuddy/新-名")).trim().length > 0, "新分支应存在");
  assert.equal((await git(top, "branch", "--list", r.branch)).trim(), "", "旧分支应已改");
  // list 按新名可见
  const items = await wt.list(top);
  assert.deepEqual(items.map((i) => i.name), ["新-名"]);
});

test("rename: 穿越与未知 name 404(先于占用),缺失 400 name-required", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);

  // occupied 恒真:穿越/未知必须先 404,不能落 409 occupied
  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => true });
  await wt.create({ repo: top, name: "known" });

  let res = await callRename(wt, { repo: top, name: "../escape", newName: "x" });
  assert.equal(res.code, 404);
  assert.equal(jget(res).error, "not-found");

  res = await callRename(wt, { repo: top, name: "no-such-wt", newName: "x" });
  assert.equal(res.code, 404);
  assert.equal(jget(res).error, "not-found");

  res = await callRename(wt, { repo: top, name: "known" });
  assert.equal(res.code, 400);
  assert.equal(jget(res).error, "name-required");

  res = await callRename(wt, { repo: top, name: "known", newName: "" });
  assert.equal(res.code, 400);
  assert.equal(jget(res).error, "name-required");
});

test("rename: newName 不合法 400 bad-name(空/超 16/全非法),目录不动", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false });
  const r = await wt.create({ repo: top, name: "bn-one" });

  for (const bad of ["!!!", "a".repeat(17), "...", "abc def!!!"]) {
    // 超长(截断后 folded≠target)与夹带非法尾段同样 400
    const res = await callRename(wt, { repo: top, name: r.name, newName: bad });
    assert.equal(res.code, 400, bad);
    assert.equal(jget(res).error, "bad-name");
  }
  assert.ok(fs.existsSync(r.path), "目录不动");
});

test("rename: 目标已存在 409 exists", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false });
  await wt.create({ repo: top, name: "alpha" });
  const b = await wt.create({ repo: top, name: "beta" });

  const res = await callRename(wt, { repo: top, name: b.name, newName: "alpha" });
  assert.equal(res.code, 409);
  assert.equal(jget(res).error, "exists");
  assert.ok(fs.existsSync(b.path), "目录不动");
});

test("rename: 遗留同名分支也 409 exists,目录 move 回滚不留半改名态", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false });
  const b = await wt.create({ repo: top, name: "beta" });
  await wt.remove(top, b.name); // remove 保留分支 pibuddy/beta
  const c = await wt.create({ repo: top, name: "gamma" });

  // 目标目录不存在但分支 pibuddy/beta 还在:move 成功后 branch -m 撞名 → 回滚目录再报 exists
  const res = await callRename(wt, { repo: top, name: c.name, newName: "beta" });
  assert.equal(res.code, 409);
  assert.equal(jget(res).error, "exists");
  assert.ok(fs.existsSync(c.path), "目录应回滚回原名");
  assert.ok((await git(top, "branch", "--list", c.branch)).trim().length > 0, "分支应原样保留");
  assert.equal((await git(top, "branch", "--list", "pibuddy/beta")).trim().length > 0, true);
});

test("rename: occupied 409(在跑占用,无 force 豁免)", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => true });
  const r = await wt.create({ repo: top, name: "occ-r" });

  const res = await callRename(wt, { repo: top, name: r.name, newName: "occ-r2" });
  assert.equal(res.code, 409);
  assert.equal(jget(res).error, "occupied");
  assert.ok(fs.existsSync(r.path), "目录不动");
});

test("rename: attached 409(getLive 注入旧路径/子路径假条目,空闲也命中)带 cwds", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false });
  const r = await wt.create({ repo: top, name: "att-one" });

  // 空闲附着在旧路径:也报 attached(不是 occupied)
  const liveWt = createWorktrees({
    getLive: () => new Map([["s1", { cwd: r.path }]]),
    occupied: () => false,
  });
  let res = await callRename(liveWt, { repo: top, name: r.name, newName: "att-two" });
  assert.equal(res.code, 409);
  assert.equal(jget(res).error, "attached");
  assert.deepEqual(jget(res).cwds, [r.path]);
  assert.ok(fs.existsSync(r.path), "目录不动");

  // 子路径下的会话同样命中(含子路径口径;liveCwdsUnder 会 realpath,live cwd 必须真存在)
  const subDir = path.join(r.path, "sub");
  fs.mkdirSync(subDir, { recursive: true });
  const liveSub = createWorktrees({
    getLive: () => new Map([["s2", { cwd: subDir }]]),
    occupied: () => false,
  });
  res = await callRename(liveSub, { repo: top, name: r.name, newName: "att-three" });
  assert.equal(res.code, 409);
  assert.equal(jget(res).error, "attached");
});

// ---------- maybeAutoRename:子代理全跑完后的自动定名 ----------

test("maybeAutoRename: wt-tmp- 树按首个任务改名,CJK 任务得 CJK 名", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false });
  const r = await wt.create({ repo: top }); // 空名 → wt-tmp-<hex>
  assert.ok(r.name.startsWith("wt-tmp-"));

  const newName = await wt.maybeAutoRename(
    { name: r.name, path: r.path, branch: r.branch, top },
    "修复登录表单,先补测试",
  );
  assert.equal(newName, "修复登录表单"); // 逗号后非法段截掉
  assert.ok(!fs.existsSync(r.path), "旧目录应不存在");
  assert.ok(fs.existsSync(path.join(wtRootOf(top), "修复登录表单")), "新目录应存在");
  assert.ok((await git(top, "branch", "--list", "pibuddy/修复登录表单")).trim().length > 0);
});

test("maybeAutoRename: 非 tmp 名/hint 无可取名/占用/附着 均静默跳过", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false });
  const a = await wt.create({ repo: top, name: "plain" });

  // 非 wt-tmp- 前缀 → null,目录不动
  assert.equal(await wt.maybeAutoRename({ name: a.name, path: a.path, branch: a.branch, top }, "修复"), null);
  assert.ok(fs.existsSync(a.path));

  const r = await wt.create({ repo: top });
  const info = { name: r.name, path: r.path, branch: r.branch, top };

  // hint 生成不出合法名(全符号)→ null
  assert.equal(await wt.maybeAutoRename(info, "!!! ???"), null);
  assert.ok(fs.existsSync(r.path));

  // 在跑占用 → null
  const occWt = createWorktrees({ getLive: () => new Map(), occupied: () => true });
  assert.equal(await occWt.maybeAutoRename(info, "修复"), null);
  assert.ok(fs.existsSync(r.path));

  // 活会话附着(含空闲)→ null
  const liveWt = createWorktrees({
    getLive: () => new Map([["s1", { cwd: r.path }]]),
    occupied: () => false,
  });
  assert.equal(await liveWt.maybeAutoRename(info, "修复"), null);
  assert.ok(fs.existsSync(r.path));

  // 跳过项都不动树;可改名场景空白折叠成 '-' 名
  const newName = await wt.maybeAutoRename(info, "写 中文 文档");
  assert.equal(newName, "写-中文-文档");
});

test("maybeAutoRename: 形状不全/异常静默返 null 不抛", async (t) => {
  sealedAgent(t);
  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false });
  assert.equal(await wt.maybeAutoRename(null, "修复"), null);
  assert.equal(await wt.maybeAutoRename({ name: "wt-tmp-aa" }, "修复"), null); // 缺 top/path
  assert.equal(await wt.maybeAutoRename({ name: "wt-tmp-aa", path: "/no/such/dir", top: "/no/such" }, "修复"), null);
});

// ---------- 清场竞态防护:registeredPaths(porcelain 登记解析,供 catch 清场前查登记) ----------

test("registeredPaths: 建树后包含其路径与主检出,移除后退出;非 git 目录得空集", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false });
  const r = await wt.create({ repo: top, name: "reg-one" });

  const paths = await registeredPaths(top);
  assert.ok(paths instanceof Set);
  assert.ok(paths.has(path.resolve(top)), "主检出登记在案");
  assert.ok(paths.has(path.resolve(r.path)), "新建树登记在案:清场时已登记路径不被 rm");
  assert.ok(!paths.has(path.join(wtRootOf(top), "no-such")), "未登记路径不在集合");

  await wt.remove(top, r.name);
  assert.ok(!(await registeredPaths(top)).has(path.resolve(r.path)), "移除后退出登记集");

  // git 不可得(非 git 目录)→ 空集不抛,调用方按未登记语义走原路
  const nogit = tmpDir(t, "pibuddy-wt-noreg");
  assert.deepEqual(await registeredPaths(nogit), new Set());
});

// fastPathCreate 中途失败回退后的登记恰为期望集合,已由
// "cow: 快路径中途失败清场回退,无半态无僵尸登记" 覆盖,不重复

// ---------- CoW 快路径(W2):注入假 reflinkProbe,不依赖宿主 FS 是否支持 reflink ----------

const probeOk = async () => true;
const probeNo = async () => false;
const tplOf = (top) => path.join(wtRootOf(top), ".template");

test("cow: probe=false 整体禁用=无模板+普通路径,探测按根缓存", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);
  await commitFile(top, ".gitignore", ".env\n", "gitignore"); // include 类文件保持未跟踪但不脏 status
  fs.writeFileSync(path.join(top, ".env"), "SECRET=1\n");

  let calls = 0;
  const wt = createWorktrees({
    getLive: () => new Map(),
    occupied: () => false,
    reflinkProbe: async () => {
      calls++;
      return false;
    },
  });
  const a = await wt.create({ repo: top, name: "off-one" });
  await wt.create({ repo: top, name: "off-two" });
  assert.equal(calls, 1, "同一根只探一次(按根缓存)");
  assert.ok(!fs.existsSync(tplOf(top)), "CoW 关闭不建模板");
  // 普通路径产物完好:include 已复制、状态干净、分支正确
  assert.equal(fs.readFileSync(path.join(a.path, ".env"), "utf8"), "SECRET=1\n");
  assert.equal((await git(a.path, "status", "--porcelain")).trim(), "");
  assert.ok((await git(top, "branch", "--list", a.branch)).trim().length > 0);
});

test("cow: 快路径成功=干净/分支对/includes/.git 完好,与普通路径等价;模板不进 list", async (t) => {
  const agent = sealedAgent(t);
  const { top } = await initRepo(t);
  await commitFile(top, ".gitignore", ".env\n", "gitignore");
  await commitFile(top, "src/app.txt", "v1\n", "tracked");
  fs.writeFileSync(path.join(top, ".env"), "SECRET=1\n");
  trustProject(top, agent);

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false, reflinkProbe: probeOk });
  // 第一棵:模板未建 → 普通路径 + 后台 fire-and-forget 补建(句柄 await,不真 sleep)
  const slow = await wt.create({ repo: top, name: "slow-one" });
  assert.equal((await git(slow.path, "status", "--porcelain")).trim(), "");
  await wt._tplJob();
  assert.ok(fs.existsSync(tplOf(top)), "后台已建模板");
  assert.equal((await git(tplOf(top), "rev-parse", "HEAD")).trim(), (await git(top, "rev-parse", "HEAD")).trim());

  // 第二棵:模板新鲜 → 快路径
  const fast = await wt.create({ repo: top, name: "fast-one" });
  assert.equal((await git(fast.path, "status", "--porcelain")).trim(), "", "快路径 git status 干净");
  assert.equal(fs.readFileSync(path.join(fast.path, "src/app.txt"), "utf8"), "v1\n");
  assert.equal(fs.readFileSync(path.join(fast.path, ".env"), "utf8"), "SECRET=1\n", "includes 以主检出为准");
  assert.equal(fast.branch, "pibuddy/fast-one");
  assert.ok((await git(top, "branch", "--list", "pibuddy/fast-one")).trim().length > 0);
  assert.ok((await git(fast.path, "symbolic-ref", "HEAD")).trim().endsWith("pibuddy/fast-one"));
  // .git 指针指向本树自己的 gitdir,未被模板的覆盖
  const dotGit = fs.readFileSync(path.join(fast.path, ".git"), "utf8");
  assert.equal(dotGit.trim(), `gitdir: ${path.join(top, ".git", "worktrees", "fast-one")}`);

  // 与普通路径等价:另起 probe=false 实例建参照树,比对 HEAD/index/干净度/.git 形状
  const plain = createWorktrees({ getLive: () => new Map(), occupied: () => false, reflinkProbe: probeNo });
  const ref = await plain.create({ repo: top, name: "plain-one" });
  assert.equal(await git(fast.path, "rev-parse", "HEAD"), await git(ref.path, "rev-parse", "HEAD"));
  assert.deepEqual(
    (await git(fast.path, "ls-files")).split("\n").sort(),
    (await git(ref.path, "ls-files")).split("\n").sort(),
  );
  assert.equal((await git(ref.path, "status", "--porcelain")).trim(), "");
  assert.equal(
    fs.readFileSync(path.join(ref.path, ".git"), "utf8").trim(),
    `gitdir: ${path.join(top, ".git", "worktrees", "plain-one")}`,
  );

  // 模板是登记在案的 worktree,但点目录不进 list():恰为两棵用户树
  const raw = await git(top, "worktree", "list", "--porcelain");
  assert.ok(raw.includes(tplOf(top)), "模板确在 git worktree list 中(排除有对象可排)");
  const items = await wt.list(top);
  assert.deepEqual(items.map((i) => i.name).sort(), ["fast-one", "plain-one", "slow-one"]);
});

test("cow: 快路径中途失败清场回退,无半态无僵尸登记", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);
  await commitFile(top, "src/app.txt", "v1\n", "tracked");

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false, reflinkProbe: probeOk });
  const seed = await wt.create({ repo: top, name: "seed" });
  await wt._tplJob();
  // seed 留在场(若 remove 会触发模板清扫);弄坏模板内一个 tracked 文件的读权限:
  // headSha(tpl) 仍可读(门槛过),快路径 cp 中途失败
  const broken = path.join(tplOf(top), "src", "app.txt");
  fs.chmodSync(broken, 0o000);
  let r;
  try {
    r = await wt.create({ repo: top, name: "fallback" });
    await wt._tplJob();
  } finally {
    fs.chmodSync(broken, 0o644);
  }
  // 回退成功:树完好、干净、分支正确重建(快路径的临时分支已清)、.git 完好
  assert.equal((await git(r.path, "status", "--porcelain")).trim(), "");
  assert.equal(fs.readFileSync(path.join(r.path, "src/app.txt"), "utf8"), "v1\n");
  assert.equal(r.branch, "pibuddy/fallback");
  assert.equal(fs.readFileSync(path.join(r.path, ".git"), "utf8").trim(), `gitdir: ${path.join(top, ".git", "worktrees", "fallback")}`);
  // 无僵尸:根下登记恰为 模板 + seed + fallback,无残留半建目录
  const raw = await git(top, "worktree", "list", "--porcelain");
  const underRoot = raw
    .split("\n")
    .filter((l) => l.startsWith("worktree "))
    .map((l) => l.slice("worktree ".length))
    .filter((p) => p.startsWith(wtRootOf(top) + path.sep));
  assert.deepEqual(
    underRoot.sort(),
    [tplOf(top), path.join(wtRootOf(top), "seed"), path.join(wtRootOf(top), "fallback")].sort(),
  );
  assert.deepEqual((await wt.list(top)).map((i) => i.name).sort(), ["fallback", "seed"]);
});

test("cow: 最后一棵自管树移除清扫模板", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false, reflinkProbe: probeOk });
  const r = await wt.create({ repo: top, name: "solo" });
  await wt._tplJob();
  assert.ok(fs.existsSync(tplOf(top)), "前置:模板已在");

  await wt.remove(top, r.name);
  assert.ok(!fs.existsSync(tplOf(top)), "模板已清扫");
  const raw = await git(top, "worktree", "list", "--porcelain");
  assert.ok(!raw.includes(".template"), "模板登记一并清掉");
});

test("cow: HEAD 前进→本树普通路径+后台刷新,再建走快路径拿到新内容", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);
  await commitFile(top, "f.txt", "v1\n", "v1");

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false, reflinkProbe: probeOk });
  const a = await wt.create({ repo: top, name: "adv-a" });
  await wt._tplJob(); // 模板建在 v1
  assert.equal(fs.readFileSync(path.join(tplOf(top), "f.txt"), "utf8"), "v1\n");

  await commitFile(top, "f.txt", "v2\n", "v2"); // HEAD 前进
  const b = await wt.create({ repo: top, name: "adv-b" }); // 模板过期 → 普通路径 + 后台刷新
  assert.equal((await git(b.path, "status", "--porcelain")).trim(), "");
  await wt._tplJob();
  assert.equal((await git(tplOf(top), "rev-parse", "HEAD")).trim(), (await git(top, "rev-parse", "HEAD")).trim());
  assert.equal(fs.readFileSync(path.join(tplOf(top), "f.txt"), "utf8"), "v2\n", "模板已刷新");

  const c = await wt.create({ repo: top, name: "adv-c" }); // 模板新鲜 → 快路径
  assert.equal(fs.readFileSync(path.join(c.path, "f.txt"), "utf8"), "v2\n", "快路径内容来自刷新后的模板");
  assert.equal((await git(c.path, "status", "--porcelain")).trim(), "");
});

test("rename: 信任迁移=旧可信→新可信,旧未信不放大", async (t) => {
  const agent = sealedAgent(t);
  const { top } = await initRepo(t);
  // repo 带 .pi/settings.json(需信任资源)→ 一切路径默认未信,只有显式写入才可信,
  // 使「新路径可信」只能来自迁移而非默认判定
  fs.mkdirSync(path.join(top, ".pi"), { recursive: true });
  fs.writeFileSync(path.join(top, ".pi", "settings.json"), "{}\n");
  await git(top, "add", "-A");
  await git(top, "commit", "-m", "pi");

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false });

  // 旧可信 → 新可信
  const a = await wt.create({ repo: top, name: "mig-a" });
  assert.equal(isProjectTrusted(a.path, agent), false); // 前置:建树未继承(源未信)
  trustProject(a.path, agent); // 模拟 phase-1 建树继承/手动信任
  const res = await callRename(wt, { repo: top, name: a.name, newName: "mig-b" });
  assert.equal(res.code, 200);
  assert.equal(isProjectTrusted(path.join(wtRootOf(top), "mig-b"), agent), true, "信任随树迁移");

  // 旧未信 → 新也未信(不放大,不写 trust.json)
  const c = await wt.create({ repo: top, name: "mig-c" });
  assert.equal(isProjectTrusted(c.path, agent), false);
  const res2 = await callRename(wt, { repo: top, name: c.name, newName: "mig-d" });
  assert.equal(res2.code, 200);
  assert.equal(isProjectTrusted(path.join(wtRootOf(top), "mig-d"), agent), false, "未信不放大");
});
