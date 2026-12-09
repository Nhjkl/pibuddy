import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createScriptsRoutes } from "../scripts_routes.mjs";

// /api/scripts 路由:@confirm 门禁 + disableScripts 总开关 + 产物历史

const tmp = () => fs.mkdtempSync(path.join(os.tmpdir(), "pbs-routes-"));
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

test("@confirm 门禁:带 @confirm 的脚本必须 confirm:true;无 @confirm 直接跑;trust 路由已下线", async () => {
  const dir = tmp();
  write(path.join(dir, ".agents/scripts/hi.sh"), "#!/usr/bin/env bash\n# @title 打招呼\n# @confirm 真的要打招呼?\n\necho hi\n");
  write(path.join(dir, ".agents/scripts/plain.sh"), "# @title 无确认\necho ok\n");
  const routes = make({ defaultCwd: dir });

  // 有 @confirm 却没 confirm → 400 confirm,带 message;不带 trust 字段(信任门已删)
  let res = await run(routes, { method: "POST", parts: ["api", "scripts", "run"], url: new URL(`http://x/api/scripts/run?cwd=${encodeURIComponent(dir)}&id=hi`), body: { params: [] } });
  assert.equal(res.code, 400);
  assert.equal(json(res).error, "confirm");
  assert.equal(json(res).message, "真的要打招呼?");
  assert.equal(json(res).trust, undefined);

  // confirm:true → 放行(runner 真会起进程;等子进程退净再走,免得 stdio 管道钉住事件循环)
  res = await run(routes, { method: "POST", parts: ["api", "scripts", "run"], url: new URL(`http://x/api/scripts/run?cwd=${encodeURIComponent(dir)}&id=hi`), body: { params: [], confirm: true } });
  assert.equal(res.code, 200);
  const done1 = await waitDone(routes, json(res).runId);
  assert.equal(done1.state, "done", done1.error);

  // 无 @confirm 不需要 confirm
  res = await run(routes, { method: "POST", parts: ["api", "scripts", "run"], url: new URL(`http://x/api/scripts/run?cwd=${encodeURIComponent(dir)}&id=plain`), body: { params: [] } });
  assert.equal(res.code, 200);
  assert.equal((await waitDone(routes, json(res).runId)).state, "done");

  // GET 列表只带 disabled 标志;trust 路由 404
  res = await run(routes, { parts: ["api", "scripts"], url: new URL(`http://x/api/scripts?cwd=${encodeURIComponent(dir)}`) });
  assert.equal(json(res).disabled, false);
  assert.equal(json(res).trusted, undefined);
  res = await run(routes, { method: "POST", parts: ["api", "scripts", "trust"], url: new URL("http://x/api/scripts/trust"), body: { cwd: dir } });
  assert.equal(res.code, 0, "trust 路由不再处理(交 index 404 兜底)");
  assert.equal(routes.runner.active().length, 0);
});

test("disableScripts 总开关:run 403,GET 列表标 disabled:true", async () => {
  const dir = tmp();
  write(path.join(dir, ".agents/scripts/hi.sh"), "# @title 打招呼\necho hi\n");
  const routes = make({ defaultCwd: dir, disableScripts: true });
  const res = await run(routes, { method: "POST", parts: ["api", "scripts", "run"], url: new URL(`http://x/api/scripts/run?cwd=${encodeURIComponent(dir)}&id=hi`), body: { params: [] } });
  assert.equal(res.code, 403);
  assert.equal(json(res).error, "disabled");
  const list = await run(routes, { parts: ["api", "scripts"], url: new URL(`http://x/api/scripts?cwd=${encodeURIComponent(dir)}`) });
  assert.equal(json(list).disabled, true);
});

test("产物历史:跑完落索引,GET /outputs 返回 exists 现查;别 cwd 不串;空索引不崩", async () => {
  const dir = tmp();
  write(
    path.join(dir, ".agents/scripts/mk.sh"),
    "#!/usr/bin/env bash\n# @title 造产物\n# @output out/*.txt\n\nmkdir -p out && echo v1 > out/a.txt\n",
  );
  const runsDir = path.join(tmp(), "runs");
  const routes = make({ defaultCwd: dir, runsDir });
  let res = await run(routes, {
    method: "POST",
    parts: ["api", "scripts", "run"],
    url: new URL(`http://x/api/scripts/run?cwd=${encodeURIComponent(dir)}&id=mk`),
    body: { params: [] },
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
  const routes2 = make({ defaultCwd: dir, runsDir: path.join(tmp(), "runs-empty") });
  res = await run(routes2, { parts: ["api", "scripts", "outputs"], url: new URL(`http://x/api/scripts/outputs?cwd=${encodeURIComponent(dir)}`) });
  assert.deepEqual(json(res).outputs, []);
});
