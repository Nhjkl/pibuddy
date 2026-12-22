import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { execFile } from "node:child_process";
import { EventEmitter } from "node:events";
import { createWorktrees, slugify } from "../worktrees.mjs";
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

  // 自动名 = slug("wt") + 4 位 hex 随机后缀
  assert.match(r.name, /^wt-[0-9a-f]{4}$/);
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

test("remove: clean 成功/dirty 拒绝/force 放行", async (t) => {
  sealedAgent(t);
  const { top } = await initRepo(t);

  const wt = createWorktrees({ getLive: () => new Map(), occupied: () => false });

  // ① clean 移除成功,目录消失
  const a = await wt.create({ repo: top, name: "clean-one" });
  assert.deepEqual(await wt.remove(top, a.name), { ok: true });
  assert.ok(!fs.existsSync(a.path));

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

  // ③ force 放行:目录消失,分支一律保留
  res = mockRes();
  await wt.handle(
    mockReq({ repo: top, name: b.name, force: true }, "POST"),
    res,
    new URL("http://x/api/worktrees/remove"),
  );
  assert.equal(res.code, 200);
  assert.ok(!fs.existsSync(b.path));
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
