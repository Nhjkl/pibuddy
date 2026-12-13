// scripts_routes.mjs — /api/scripts:项目快捷按钮(.agents/scripts 规范)
//   GET  /api/scripts?cwd=                    → {scripts, dir, root, disabled}(generatePrompt 等固定文案改由客户端自持,不再回传)
//   POST /api/scripts/run?cwd=&id=           → {runId};body {params?: string[], confirm?: bool};4xx 为 @confirm 确认/disabled/running/缺参数
//   GET  /api/scripts/runs/:runId            → 附着到运行(SSE,先补快照)
//   POST /api/scripts/runs/:runId/abort      → 停止
//   GET  /api/scripts/outputs?cwd=          → {outputs:[…]} 产物历史(索引文件跨重启在,exists 现查)
//   GET  /api/scripts/file?cwd=&path=        → 下载 @output 白名单内的产物
// 运行器 + 目录监听在这里持有;目录变了走全局通道 scripts_changed(客户端自动刷新按钮菜单),
// gSend 经 createScriptsRoutes({ gSend, defaultCwd }) 注入;openSession 侧脚本目录签名检查调 settled(cwd)。
import os from "node:os";
import path from "node:path";
import fs from "node:fs";
import { describeScripts, scanScripts, resolveOutputFile, createScriptRunner, createScriptsWatcher } from "./project_scripts.mjs";
import { send, readBody } from "./http.mjs";

export function createScriptsRoutes({ gSend, defaultCwd, disableScripts = false, runsDir }) {
  const scriptRunner = createScriptRunner({ runsDir: runsDir || path.join(os.tmpdir(), "pibuddy", "runs") });
  const scriptsWatcher = createScriptsWatcher((cwd) => gSend({ t: "scripts_changed", cwd }));

  function settled(cwd) {
    scriptsWatcher.settled(cwd); // AI 可能刚写了 .agents/scripts:签名变了才广播
  }

  // 命中并回包返回 true;未命中返回 false,由 index 继续404 兜底
  async function handle(req, res, url, parts) {
    if (parts[0] !== "api" || parts[1] !== "scripts") return false;
    const cwd = url.searchParams.get("cwd") || defaultCwd;
    if (parts[2] === "run" && req.method === "POST") {
      if (disableScripts) {
        send(res, 403, { error: "disabled", message: "快捷按钮已在服务端禁用(PIBUDDY_DISABLE_SCRIPTS)" });
        return true;
      }
      const body = await readBody(req).catch(() => ({}));
      const script = scanScripts(cwd).scripts.find((s) => s.id === url.searchParams.get("id"));
      if (!script) {
        send(res, 404, { error: "脚本不存在" });
        return true;
      }
      if (script.type !== "run") {
        send(res, 400, { error: "该按钮不在服务端运行" });
        return true;
      }
      const running = scriptRunner.active().find((r) => r.script.file === script.file);
      if (running) {
        send(res, 409, { error: "running", runId: running.id });
        return true;
      }
      const params = (Array.isArray(body.params) ? body.params : []).map((v) => String(v ?? "")).slice(0, script.params.length);
      const missing = script.params.find((p, i) => p.required && !(params[i] ?? p.default ?? "").trim());
      if (missing) {
        send(res, 400, { error: "缺少必填参数", param: missing.name });
        return true;
      }
      if (script.confirm && body.confirm !== true) {
        // @confirm 指令:客户端弹确认框后带 confirm:true 回来;服务端只认这个硬标志
        send(res, 400, { error: "confirm", message: script.confirm });
        return true;
      }
      const args = script.params.map((p, i) => params[i] ?? p.default ?? "");
      const run = scriptRunner.start(script, args, cwd);
      send(res, 200, { runId: run.id }); // 客户端再 GET runs/:id 附着推流(hello 带快照,不丢行)
      return true;
    }
    if (parts[2] === "file" && req.method === "GET") {
      const r = resolveOutputFile(cwd, url.searchParams.get("path"));
      if (!r) {
        send(res, 404, { error: "不在 @output 白名单内" });
        return true;
      }
      res.setHeader("content-type", "application/octet-stream");
      res.setHeader("content-disposition", `attachment; filename="${path.basename(r.file)}"`);
      fs.createReadStream(r.file).on("error", () => res.end()).pipe(res);
      return true;
    }
    if (parts[2] === "outputs" && req.method === "GET") {
      send(res, 200, { outputs: scriptRunner.outputsIndexEntries(cwd) });
      return true;
    }
    if (parts[2] === "runs" && parts[3]) {
      const run = scriptRunner.get(parts[3]);
      if (!run) {
        send(res, 404, { error: "运行记录不存在" });
        return true;
      }
      if (parts[4] === "abort" && req.method === "POST") {
        scriptRunner.abort(run);
        // 带上快照:客户端点「停止」时若运行其实已结束(流断过),拿快照直接收尾,不会卡在运行中
        send(res, 200, { ok: true, run: scriptRunner.snapshot(run) });
        return true;
      }
      if (!parts[4] && req.method === "GET") {
        scriptRunner.attach(run, req, res);
        return true;
      }
    }
    if (!parts[2] && req.method === "GET") {
      const d = describeScripts(cwd, scriptRunner);
      scriptsWatcher.watch(d.dirs.map((x) => x.dir));
      send(res, 200, { ...d, disabled: !!disableScripts });
      return true;
    }
    return false;
  }

  // runner/closeWatcher 暴露给测试:等子进程退净、关 recursive fs.watch(Linux 上 unref 无效,不关则事件循环悬挂)
  return { handle, settled, runner: scriptRunner, closeWatcher: () => scriptsWatcher.close() };
}
