import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createScriptsRoutes } from "../scripts_routes.mjs";

// 信任门:未信任目录首跑必确认(服务端硬门禁)+ disableScripts 总开关 + trust 写入

const tmp = () => fs.mkdtempSync(path.join(os.tmpdir(), "pbs-trust-"));
const write = (f, s) => {
  fs.mkdirSync(path.dirname(f), { recursive: true });
  fs.writeFileSync(f, s);
};
const made = new Set(); // 所有 routes 实例:收尾统一关 watcher(recursive fs.watch 不关则事件循环悬挂)
const make = (opts) => {
  const r = createScriptsRoutes({ gSend: () => {}, ...opts });
  made.add(r);
  return r;
};
test.after(() => {
  for (const r of made) r.closeWatcher();
});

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
const waitDone = async (routes, id, ms = 10_000) => {
  const t0 = Date.now();
  while (Date.now() - t0 < ms) {
    const r = routes.runner.get(id);
    if (r && r.state !== "running") return r;
    await new Promise((ok) => setTimeout(ok, 50));
  }
  throw new Error("run 未在时限内结束");
};
async function run(routes, { method = "GET", parts, url = new URL("http://x/"), body }) {
  const req = body === undefined
    ? { method }
    : { method, on(ev, cb) { if (ev === "data") cb(JSON.stringify(body)); if (ev === "end") cb(); } };
  const res = mockRes();
  await routes.handle(req, res, url, parts);
  return res;
}

test("信任门:未信任目录 run 必须 confirm:true;信任后直接跑;trust.json 是平表", async () => {
  const dir = tmp();
  write(path.join(dir, ".agents/scripts/hi.sh"), "#!/usr/bin/env bash\n# @title 打招呼\n\necho hi\n");
  const trustFile = path.join(tmp(), "trust.json");
  const routes = make({ defaultCwd: dir, trustFile });

  // 未信任 + 无 confirm → 400 confirm,标 trust:true
  let res = await run(routes, { method: "POST", parts: ["api", "scripts", "run"], url: new URL(`http://x/api/scripts/run?cwd=${encodeURIComponent(dir)}&id=hi`), body: { params: [], confirm: false } });
  assert.equal(res.code, 400);
  assert.equal(json(res).error, "confirm");
  assert.equal(json(res).trust, true, "客户端靠这个区分信任确认与 @confirm");

  // 显式 confirm:true → 放行(runner 真会起进程;等子进程退净再走,免得 stdio 管道钉住事件循环)
  res = await run(routes, { method: "POST", parts: ["api", "scripts", "run"], url: new URL(`http://x/api/scripts/run?cwd=${encodeURIComponent(dir)}&id=hi`), body: { params: [], confirm: true } });
  assert.equal(res.code, 200);
  const done1 = await waitDone(routes, json(res).runId);
  assert.equal(done1.state, "done", done1.error);

  // GET 列表带 trusted/disabled 标志
  res = await run(routes, { parts: ["api", "scripts"], url: new URL(`http://x/api/scripts?cwd=${encodeURIComponent(dir)}`) });
  assert.equal(json(res).trusted, false);
  assert.equal(json(res).disabled, false);

  // 「信任此项目」写入平表;再查即信任,run 不再要求 confirm
  res = await run(routes, { method: "POST", parts: ["api", "scripts", "trust"], url: new URL("http://x/api/scripts/trust"), body: { cwd: dir } });
  assert.equal(res.code, 200);
  const t = JSON.parse(fs.readFileSync(trustFile, "utf8"));
  assert.equal(t[path.resolve(dir)], true);
  assert.deepEqual(Object.keys(t), [path.resolve(dir)], "平表格式,与 pi CLI 共用");

  res = await run(routes, { parts: ["api", "scripts"], url: new URL(`http://x/api/scripts?cwd=${encodeURIComponent(dir)}`) });
  assert.equal(json(res).trusted, true);
  res = await run(routes, { method: "POST", parts: ["api", "scripts", "run"], url: new URL(`http://x/api/scripts/run?cwd=${encodeURIComponent(dir)}&id=hi`), body: { params: [] } });
  assert.equal(res.code, 200, "信任后无 confirm 也放行");
  const done2 = await waitDone(routes, json(res).runId);
  assert.equal(done2.state, "done", done2.error);
  assert.equal(routes.runner.active().length, 0);
});

test("信任门:trust 拒绝相对路径/不存在的目录", async () => {
  const trustFile = path.join(tmp(), "trust.json");
  const routes = make({ defaultCwd: os.tmpdir(), trustFile });
  let res = await run(routes, { method: "POST", parts: ["api", "scripts", "trust"], url: new URL("http://x/api/scripts/trust"), body: { cwd: "relative/path" } });
  assert.equal(res.code, 400);
  res = await run(routes, { method: "POST", parts: ["api", "scripts", "trust"], url: new URL("http://x/api/scripts/trust"), body: { cwd: "/no/such/dir-xyz" } });
  assert.equal(res.code, 400);
  assert.equal(fs.existsSync(trustFile), false, "拒绝时不应落盘");
});

test("信任门:trustFile 坏 JSON/缺失一律视为未信任,不崩", async () => {
  const dir = tmp();
  write(path.join(dir, ".agents/scripts/hi.sh"), "# @title 打招呼\necho hi\n");
  const trustFile = path.join(tmp(), "trust.json");
  fs.writeFileSync(trustFile, "{not json");
  const routes = make({ defaultCwd: dir, trustFile });
  const res = await run(routes, { method: "POST", parts: ["api", "scripts", "run"], url: new URL(`http://x/api/scripts/run?cwd=${encodeURIComponent(dir)}&id=hi`), body: { params: [] } });
  assert.equal(res.code, 400);
  assert.equal(json(res).error, "confirm");
});

test("disableScripts 总开关:run 与 trust 都 403,GET 列表标 disabled:true", async () => {
  const dir = tmp();
  write(path.join(dir, ".agents/scripts/hi.sh"), "# @title 打招呼\necho hi\n");
  const routes = make({ defaultCwd: dir, disableScripts: true });
  let res = await run(routes, { method: "POST", parts: ["api", "scripts", "run"], url: new URL(`http://x/api/scripts/run?cwd=${encodeURIComponent(dir)}&id=hi`), body: { params: [], confirm: true } });
  assert.equal(res.code, 403);
  assert.equal(json(res).error, "disabled");
  res = await run(routes, { method: "POST", parts: ["api", "scripts", "trust"], url: new URL("http://x/api/scripts/trust"), body: { cwd: dir } });
  assert.equal(res.code, 403);
  res = await run(routes, { parts: ["api", "scripts"], url: new URL(`http://x/api/scripts?cwd=${encodeURIComponent(dir)}`) });
  assert.equal(json(res).disabled, true);
});

test("产物历史:跑完落索引,GET /outputs 返回 exists 现查;别 cwd 不串;空索引不崩", async () => {
  const dir = tmp();
  write(
    path.join(dir, ".agents/scripts/mk.sh"),
    "#!/usr/bin/env bash\n# @title 造产物\n# @output out/*.txt\n\nmkdir -p out && echo v1 > out/a.txt\n",
  );
  const runsDir = path.join(tmp(), "runs");
  const routes = make({ defaultCwd: dir, trustFile: path.join(tmp(), "trust.json"), runsDir });
  let res = await run(routes, {
    method: "POST",
    parts: ["api", "scripts", "run"],
    url: new URL(`http://x/api/scripts/run?cwd=${encodeURIComponent(dir)}&id=mk`),
    body: { params: [], confirm: true }, // 测试目录不在 trust.json,显式确认过门禁
  });
  assert.equal(res.code, 200);
  await waitDone(routes, json(res).runId);
  res = await run(routes, { parts: ["api", "scripts", "outputs"], url: new URL(`http://x/api/scripts/outputs?cwd=${encodeURIComponent(dir)}`) });
  assert.equal(res.code, 200);
  const list = json(res).outputs;
  assert.equal(list.length, 1);
  assert.equal(list[0].title, "造产物");
  assert.equal(list[0].cwd, dir);
  assert.equal(list[0].outputs[0].name, "a.txt");
  assert.equal(list[0].outputs[0].fresh, true, "刚跑完的产物算 fresh");
  assert.equal(list[0].outputs[0].exists, true);
  // 文件被后续构建清掉 → exists 现查变 false,记录还在
  fs.rmSync(path.join(dir, "out"), { recursive: true });
  res = await run(routes, { parts: ["api", "scripts", "outputs"], url: new URL(`http://x/api/scripts/outputs?cwd=${encodeURIComponent(dir)}`) });
  assert.equal(json(res).outputs[0].outputs[0].exists, false);
  // 别的 cwd 看不到
  res = await run(routes, { parts: ["api", "scripts", "outputs"], url: new URL(`http://x/api/scripts/outputs?cwd=${encodeURIComponent(tmp())}`) });
  assert.deepEqual(json(res).outputs, []);
  // 全新 runsDir(没有索引文件)→ 空数组不崩
  const routes2 = make({ defaultCwd: dir, trustFile: path.join(tmp(), "trust.json"), runsDir: path.join(tmp(), "runs-empty") });
  res = await run(routes2, { parts: ["api", "scripts", "outputs"], url: new URL(`http://x/api/scripts/outputs?cwd=${encodeURIComponent(dir)}`) });
  assert.deepEqual(json(res).outputs, []);
});
