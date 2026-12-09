import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { EventEmitter } from "node:events";
import {
  parseParam, parseHeader, bodyOf, scanScripts, scriptsSignature, globToRegExp, expandGlob,
  resolveOutputFile, createScriptRunner, describeScripts, globalScriptsDir, userPathExtras,
  createScriptsWatcher,
} from "../project_scripts.mjs";

const tmp = () => fs.mkdtempSync(path.join(os.tmpdir(), "pbs-"));
const write = (f, s) => {
  fs.mkdirSync(path.dirname(f), { recursive: true });
  fs.writeFileSync(f, s);
};

test("parseParam:说明 / 默认 / 分段选择 / 必填", () => {
  assert.deepEqual(parseParam("env=部署环境"), { name: "env", required: false, desc: "部署环境", default: "", choices: [] });
  assert.deepEqual(parseParam("v=[1.0.0] 版本号"), { name: "v", required: false, desc: "版本号", default: "1.0.0", choices: [], hasDefault: true });
  assert.deepEqual(parseParam("mode=(dev|prod) 环境"), { name: "mode", required: false, desc: "环境", default: "", choices: ["dev", "prod"] });
  assert.equal(parseParam("name!=版本号").required, true);
  assert.equal(parseParam("乱写"), null);
});

test("parseHeader:注释头、shebang、普通注释不中断、未知字段忽略", () => {
  const h = parseHeader("#!/usr/bin/env bash\n# 版权声明\n# @title 构建\n# @desc 打包\n// @order 5\n# @unknown x\n# @long\n\necho 1\n# @title 不该被读到\n");
  assert.equal(h.title, "构建");
  assert.equal(h.desc, "打包");
  assert.equal(h.order, 5);
  assert.equal(h.long, true);
  assert.equal(h.timeout, 1800);
  assert.equal(h.unknown, undefined);
});

test("parseHeader:.md front matter 与 <!-- @key -->,`# 标题` 是正文", () => {
  const fm = parseHeader("---\ntitle: 造数据\ndesc: 造一批测试数据\nparam: n=[10] 数量\n---\n# 造测试数据\n正文", { md: true });
  assert.equal(fm.title, "造数据");
  assert.deepEqual(fm.params[0], { name: "n", required: false, desc: "数量", default: "10", choices: [], hasDefault: true });
  assert.equal(bodyOf("---\ntitle: x\n---\n# 造测试数据\n正文", { md: true }), "# 造测试数据\n正文");

  const html = parseHeader("<!-- @title 发布体验版 -->\n<!-- @long -->\n# 标题\n\n正文内容", { md: true });
  assert.equal(html.title, "发布体验版");
  assert.equal(html.long, true);
  assert.equal(bodyOf("<!-- @title x -->\n# 标题\n\n正文内容", { md: true }), "# 标题\n\n正文内容");
  // 没有 @ 指令的 .md 不是按钮
  const plain = parseHeader("# 只是文档\n正文", { md: true });
  assert.equal(plain.title, "");
});

test("scanScripts:向上发现、近者覆盖、_ 前缀隐藏、排序", () => {
  const home = tmp();
  const old = process.env.HOME;
  process.env.HOME = home; // globalScriptsDir 读 homedir
  try {
    const root = path.join(home, "proj");
    write(path.join(root, ".agents", "scripts", "b.sh"), "# @title 构建\n# @order 20\n# @output dist/*.apk\necho");
    write(path.join(root, ".agents", "scripts", "a.sh"), "# @title 测试\n# @order 10\n# @param v!=版本\n# @confirm 真的要发?\necho");
    write(path.join(root, ".agents", "scripts", "_lib.sh"), "echo");
    write(path.join(root, ".agents", "scripts", "x.md"), "# @title 造数据\n# @send\n提示词");
    write(path.join(root, ".agents", "scripts", "y.md"), "# @open https://example.com\n");
    write(path.join(root, ".agents", "scripts", "c.txt"), "echo");
    write(path.join(root, "sub", ".agents", "scripts", "a.sh"), "# @title 子目录测试\necho");
    write(path.join(home, ".agents", "scripts", "g.sh"), "# @title 全局\necho");

    const top = scanScripts(root);
    assert.deepEqual(top.scripts.map((s) => s.id), ["a", "b", "g", "x.md", "y.md"]); // order 10, 20,其余 100 按 title(中文按 locale 排)
    assert.equal(top.root, fs.realpathSync(root));
    assert.equal(top.scripts.find((s) => s.id === "a").confirm, "真的要发?");
    assert.equal(top.scripts.find((s) => s.id === "a").type, "run");
    assert.equal(top.scripts.find((s) => s.id === "x.md").type, "send");
    assert.equal(top.scripts.find((s) => s.id === "x.md").prompt, "提示词");
    assert.equal(top.scripts.find((s) => s.id === "y.md").type, "open");
    assert.equal(top.scripts.find((s) => s.id === "x.md").title, "造数据"); // .md 默认 title 去扩展名
    assert.ok(top.scripts.some((s) => s.id === "g" && s.root === "")); // 全局最低优先级,root 由请求 cwd 兜底

    const sub = scanScripts(path.join(root, "sub"));
    assert.equal(sub.scripts.find((s) => s.id === "a").title, "子目录测试");
    assert.equal(sub.scripts.find((s) => s.id === "b").title, "构建");

    const empty = scanScripts(path.join(home, "nowhere"));
    assert.deepEqual(empty.scripts.map((s) => s.id), ["g"]);
  } finally {
    process.env.HOME = old;
    fs.rmSync(home, { recursive: true, force: true });
  }
});

test("glob 与 @output 白名单", () => {
  assert.ok(globToRegExp("dist/*.apk").test("dist/a.apk"));
  assert.ok(!globToRegExp("dist/*.apk").test("dist/x/a.apk"));
  assert.ok(globToRegExp("**/*.apk").test("build/x/y.apk"));
  assert.ok(globToRegExp("**/*.apk").test("y.apk"));
  const root = tmp();
  try {
    write(path.join(root, "dist", "a.apk"), "x");
    write(path.join(root, "build", "out", "b.apk"), "x");
    write(path.join(root, "c.txt"), "x");
    assert.deepEqual(expandGlob(root, "*.apk"), []);
    assert.deepEqual(expandGlob(root, "dist/*.apk"), [path.join(root, "dist", "a.apk")]);
    assert.deepEqual(expandGlob(root, "**/*.apk").sort(), [path.join(root, "dist", "a.apk"), path.join(root, "build", "out", "b.apk")].sort());
    write(path.join(root, ".agents", "scripts", "b.sh"), "# @output dist/*.apk\necho");
    assert.ok(resolveOutputFile(root, path.join(root, "dist", "a.apk")));
    assert.equal(resolveOutputFile(root, path.join(root, "build", "out", "b.apk")), null);
    assert.equal(resolveOutputFile(root, path.join(root, "c.txt")), null);
    assert.equal(resolveOutputFile(root, "/etc/passwd"), null);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test("scriptsSignature:文件变化才变", () => {
  const root = tmp();
  try {
    write(path.join(root, ".agents", "scripts", "a.sh"), "echo 1");
    const s1 = scriptsSignature(root);
    write(path.join(root, ".agents", "scripts", "a.sh"), "echo 2");
    const s2 = scriptsSignature(root);
    assert.notEqual(s1, s2);
    assert.equal(scriptsSignature(root), s2);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test("watcher.settled:首次且已有脚本也广播(空项目 AI 刚生成完的场景)", () => {
  const root = tmp();
  const fired = [];
  const w = createScriptsWatcher((cwd) => fired.push(cwd), { debounceMs: 0 });
  const empty = tmp();
  try {
    // 目录还不存在:首拉挂不上 watch,settled 只清记录
    w.settled(root);
    assert.deepEqual(fired, []);
    // AI 生成按钮 → agent_settled:首次见到签名,但已有脚本,必须广播
    write(path.join(root, ".agents", "scripts", "a.sh"), "# @title 检查\necho");
    w.settled(root);
    assert.deepEqual(fired, [root]);
    // 没变化:不重复广播
    w.settled(root);
    assert.deepEqual(fired, [root]);
    // 再改一次:照常广播(体积变化保证签名一定变)
    write(path.join(root, ".agents", "scripts", "a.sh"), "# @title 检查\necho 22");
    w.settled(root);
    assert.deepEqual(fired, [root, root]);
    // 首次且目录空:仍不广播(没东西可报,也不给客户端白添一次强刷)
    fs.mkdirSync(path.join(empty, ".agents", "scripts"), { recursive: true });
    w.settled(empty);
    assert.deepEqual(fired, [root, root]);
  } finally {
    w.close();
    fs.rmSync(root, { recursive: true, force: true });
    fs.rmSync(empty, { recursive: true, force: true });
  }
});

const waitDone = (runner, id) => new Promise((resolve, reject) => {
  const t = setInterval(() => {
    const r = runner.get(id);
    if (r && r.state !== "running") {
      clearInterval(t);
      resolve(runner.snapshot(r));
    }
  }, 20);
  setTimeout(() => {
    clearInterval(t);
    reject(new Error("run timeout"));
  }, 15000);
});

test("runner:成功(步骤+产物)/ 失败 / 中止 / 超时", async () => {
  const root = tmp();
  const runsDir = path.join(root, "runs");
  try {
    write(path.join(root, ".agents", "scripts", "ok.sh"), "# @output out/*.txt\necho \"## 第一步\"\necho hello\nmkdir -p out && echo data > out/a.txt\necho '## 第二步' >&2\n");
    write(path.join(root, ".agents", "scripts", "bad.sh"), "echo boom >&2\nexit 3\n");
    write(path.join(root, ".agents", "scripts", "slow.sh"), "# @timeout 1\nsleep 30\n");
    write(path.join(root, ".agents", "scripts", "args.sh"), "# @param who=名字\necho \"hi $1 $PB_PARAM_WHO\"\n");
    const runner = createScriptRunner({ runsDir });
    const { scripts } = scanScripts(root);
    const by = Object.fromEntries(scripts.map((s) => [s.id, s]));

    const ok = await waitDone(runner, runner.start(by.ok, [], root).id);
    assert.equal(ok.state, "done", ok.error);
    assert.equal(ok.code, 0);
    assert.deepEqual(ok.steps, ["第一步", "第二步"]);
    assert.equal(ok.outputs.length, 1);
    assert.equal(ok.outputs[0].name, "a.txt");
    assert.equal(ok.outputs[0].fresh, true);
    assert.ok(fs.existsSync(ok.logFile));
    assert.ok(runner.snapshot(runner.get(ok.id)).lines.some((l) => l.line === "hello"));

    const bad = await waitDone(runner, runner.start(by.bad, [], root).id);
    assert.equal(bad.state, "failed");
    assert.equal(bad.code, 3);

    const slow = runner.start(by.slow, [], root);
    const timed = await waitDone(runner, slow.id);
    assert.equal(timed.state, "timeout");
    assert.equal(timed.timedOut, true);

    const slow2 = runner.start(by.slow, [], root);
    runner.abort(slow2);
    const aborted = await waitDone(runner, slow2.id);
    assert.equal(aborted.state, "aborted");

    const args = await waitDone(runner, runner.start(by.args, ["小明"], root).id);
    assert.equal(args.state, "done");
    assert.ok(runner.snapshot(runner.get(args.id)).lines.some((l) => l.line === "hi 小明 小明"));

    assert.equal(runner.active().length, 0);
    const d = describeScripts(root, runner);
    assert.ok(d.scripts.every((s) => s.running === null));
    assert.ok(d.generatePrompt.includes("project-scripts"));
    assert.ok(d.regeneratePrompt.includes("args、bad、ok、slow") || d.regeneratePrompt.includes("测试"));
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test("describeScripts:GET /api/scripts 的响应体带 dirs(挂 watch 用)、running、两份提示词", () => {
  const root = tmp();
  write(path.join(root, ".agents", "scripts", "check.sh"), "#!/usr/bin/env bash\n# @title 检查\n# @desc 跑测试\necho '## 测试'\n");
  const d = describeScripts(root, null);
  assert.equal(d.root, root);
  assert.deepEqual(d.dirs.map((x) => x.dir), [path.join(root, ".agents", "scripts")]);
  assert.equal(d.scripts.length, 1);
  assert.equal(d.scripts[0].title, "检查");
  assert.equal(d.scripts[0].running, null);
  assert.match(d.generatePrompt, /project-scripts/);
  assert.match(d.regeneratePrompt, /检查/);
});

test("运行环境:PATH 自动补上用户级工具目录(mise shims 等),脚本里 flutter/node 不再 command not found", async () => {
  const home = tmp();
  const shims = path.join(home, ".local", "share", "mise", "shims");
  const lbin = path.join(home, ".local", "bin");
  fs.mkdirSync(shims, { recursive: true });
  fs.mkdirSync(lbin, { recursive: true });
  assert.deepEqual(userPathExtras(home), [shims, lbin]); // 只收存在的目录
  const root = tmp();
  write(path.join(root, ".agents", "scripts", "p.sh"), "#!/usr/bin/env bash\n# @title p\nprintf '%s\\n' \"$PATH\"\n");
  const old = process.env.HOME;
  process.env.HOME = home;
  try {
    const runner = createScriptRunner({ runsDir: path.join(root, "runs") });
    const run = await waitDone(runner, runner.start(scanScripts(root).scripts[0], [], root).id);
    assert.equal(run.state, "done", run.error);
    const out = runner.snapshot(runner.get(run.id)).lines.map((l) => l.line).join("\n");
    const dirs = out.split(":");
    assert.ok(dirs.includes(shims), `PATH 里没有 ${shims}:${out}`);
    assert.ok(dirs.includes(lbin), `PATH 里没有 ${lbin}:${out}`);
    assert.ok(dirs.indexOf(shims) < dirs.indexOf(dirs.find((d) => d === process.env.PATH.split(":")[0])), "用户目录应排在服务原 PATH 之前");
  } finally {
    process.env.HOME = old;
  }
});

test("runner.attach:running 收 hello 后续行、断开摘除;已结束只回一帧快照即 end", async () => {
  const root = tmp();
  try {
    write(path.join(root, ".agents", "scripts", "stream.sh"), "echo AAA_START\nsleep 1\necho ZZZ_END\n");
    const runner = createScriptRunner({ runsDir: path.join(root, "runs") });
    const run = runner.get(runner.start(scanScripts(root).scripts[0], [], root).id);
    const until = async (ok) => { for (let i = 0; i < 300 && !ok(); i++) await new Promise((r) => setTimeout(r, 20)); assert.ok(ok(), "等待条件超时"); };
    await until(() => run.lines.some((l) => l.line === "AAA_START"));

    const mk = () => ({ chunks: [], ended: false, writeHead(code, headers) { this.code = code; this.headers = headers; }, write(s) { this.chunks.push(s); return true; }, end() { this.ended = true; } });
    const req = new EventEmitter();
    const res = mk();
    runner.attach(run, req, res);
    assert.equal(res.code, 200);
    assert.equal(res.headers["content-type"], "text/event-stream");
    const hello = JSON.parse(res.chunks[0].slice("data: ".length));
    assert.equal(hello.t, "hello");
    assert.equal(hello.run.state, "running");
    assert.equal(run.clients.size, 1);
    await until(() => res.chunks.join("").includes("ZZZ_END"));
    req.emit("close");
    assert.equal(run.clients.size, 0);
    await waitDone(runner, run.id);

    const done = mk();
    runner.attach(runner.get(run.id), new EventEmitter(), done);
    assert.equal(done.ended, true);
    assert.equal(JSON.parse(done.chunks[0].slice("data: ".length)).run.state, "done");
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});
