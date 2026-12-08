import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import { spawn } from "node:child_process";
import readline from "node:readline";

// 项目脚本(project-scripts 规范)的服务端实现:发现 → 解析头 → 执行 → 推流。
// 规范本身(给 AI 看的版本)在 ~/.agents/skills/project-scripts/SKILL.md,字段语义以那份为准:
//   <root>/.agents/scripts/<id>.{sh,py,js,mjs,cjs,rb,md}  文件名即 id;头部 `# @key value`(.md 还可用 front matter / <!-- @key -->)
//   从 cwd 向上找 .agents/scripts(最近的优先,同名覆盖),最后追加全局 ~/.agents/scripts
//   stdout 里 `## 名称` 行 = 步骤;退出码 = 成败;@long 长驻不判超时;@output glob 产物;日志落 runsDir/<runId>.log
// 纯模块零 HTTP:路由在 index.mjs,这里可单测。

export const EXTS = new Set(["sh", "bash", "zsh", "py", "js", "mjs", "cjs", "rb", "md"]);
const INTERP = { sh: "bash", bash: "bash", zsh: "zsh", py: "python3", js: "node", mjs: "node", cjs: "node", rb: "ruby" };
const MAX_LINES = 2000; // 内存里保留的日志行数(完整日志在文件)
const LIVE_RATE = 150; // 每秒最多推给客户端的行数(进度条刷屏保护),超出只落文件
const DEFAULT_TIMEOUT = 1800;

const isDir = (p) => {
  try {
    return fs.statSync(p).isDirectory();
  } catch {
    return false;
  }
};
const isFile = (p) => {
  try {
    return fs.statSync(p).isFile();
  } catch {
    return false;
  }
};
const intOr = (v, d) => {
  const n = parseInt(String(v ?? "").trim(), 10);
  return Number.isFinite(n) ? n : d;
};
const truthy = (v) => v.trim() === "" || /^(1|true|yes|on)$/i.test(v.trim());

// ---------- 头部解析 ----------

// `@param name=说明` / `@param name=[默认] 说明` / `@param name=(a|b|c) 说明` / `@param name!=说明`(必填)
export function parseParam(raw) {
  const m = /^([A-Za-z_][\w-]*)(!?)\s*=\s*(.*)$/.exec(String(raw).trim());
  if (!m) return null;
  const p = { name: m[1], required: m[2] === "!", desc: "", default: "", choices: [] };
  let rest = m[3].trim();
  let d;
  if ((d = /^\[(.*?)\]\s*(.*)$/.exec(rest))) {
    p.default = d[1];
    p.hasDefault = true; // 显式给了默认(含空串 = 留空也算合法输入),客户端可跳表单
    rest = d[2];
  } else if ((d = /^\((.*?)\)\s*(.*)$/.exec(rest))) {
    p.choices = d[1].split("|").map((s) => s.trim()).filter(Boolean);
    rest = d[2];
  }
  p.desc = rest.trim();
  return p;
}

function emptyHeader() {
  return {
    title: "", desc: "", group: "", order: 100, icon: "", params: [], confirm: "",
    long: false, port: 0, cwd: "", env: {}, shell: "", timeout: DEFAULT_TIMEOUT,
    outputs: [], then: "", send: false, open: "", hidden: false,
  };
}

function applyDirective(h, body, bare) {
  let key, val;
  if (bare) {
    const m = /^([A-Za-z][\w-]*)\s*:\s*(.*)$/.exec(body);
    if (!m) return;
    key = m[1].toLowerCase();
    val = m[2].trim().replace(/^["']|["']$/g, "");
  } else {
    const m = /^@([A-Za-z][\w-]*)\s*(.*)$/.exec(body);
    if (!m) return;
    key = m[1].toLowerCase();
    val = m[2].trim();
  }
  switch (key) {
    case "param": {
      const p = parseParam(val);
      if (p) h.params.push(p);
      return;
    }
    case "env": {
      const m = /^([A-Za-z_]\w*)=(.*)$/.exec(val);
      if (m) h.env[m[1]] = m[2];
      return;
    }
    case "output":
      if (val) h.outputs.push(val);
      return;
    case "order":
      h.order = intOr(val, 100);
      return;
    case "port":
      h.port = intOr(val, 0);
      return;
    case "timeout":
      h.timeout = intOr(val, DEFAULT_TIMEOUT);
      return;
    case "long":
    case "send":
    case "hidden":
      h[key] = truthy(val);
      return;
    case "title":
    case "desc":
    case "group":
    case "icon":
    case "confirm":
    case "cwd":
    case "shell":
    case "then":
    case "open":
      h[key] = val;
      return;
    default:
      return; // 未知字段一律忽略(向前兼容)
  }
}

// 头部 = 文件开头连续的注释行(# 或 //),到第一条非注释行为止;.md 另支持 front matter 与单行 <!-- @key -->
export function parseHeader(text, { md = false } = {}) {
  const h = emptyHeader();
  const lines = String(text ?? "").split(/\r?\n/);
  let i = 0;
  if (md && lines[0]?.trim() === "---") {
    let j = 1;
    while (j < lines.length && lines[j].trim() !== "---") applyDirective(h, lines[j++].trim(), true);
    return h;
  }
  if (!md && lines[0]?.startsWith("#!")) i = 1;
  for (; i < lines.length; i++) {
    const t = lines[i].trimStart();
    if (md) {
      const html = /^<!--\s*(.*?)\s*-->$/.exec(t);
      if (html) {
        applyDirective(h, html[1].trim(), false);
        continue;
      }
      // .md 里 `# @key value` 也是指令(AI 爱这么写);普通 `# 标题` 是正文
      const at = /^(#|\/\/)\s*(@.*)$/.exec(t);
      if (at) {
        applyDirective(h, at[2].trim(), false);
        continue;
      }
      break;
    }
    const cm = /^(#|\/\/)\s?(.*)$/.exec(t);
    if (!cm) break;
    const body = cm[2].trim();
    if (body.startsWith("@")) applyDirective(h, body, false);
    // 不以 @ 开头的普通注释:跳过,头不中断(版权/说明行不挡字段)
  }
  return h;
}

// 头部之后的正文(.md 的 @send 提示词);去掉 front matter 与 <!-- @… --> 指令行
export function bodyOf(text, { md = false } = {}) {
  const lines = String(text ?? "").split(/\r?\n/);
  let i = 0;
  if (md && lines[0]?.trim() === "---") {
    i = 1;
    while (i < lines.length && lines[i].trim() !== "---") i++;
    i++;
  } else if (lines[0]?.startsWith("#!")) i = 1;
  if (md) {
    while (i < lines.length && (/^<!--.*-->$/.test(lines[i].trim()) || /^(#|\/\/)\s*@/.test(lines[i].trimStart()))) i++;
  } else {
    while (i < lines.length && /^(#|\/\/)/.test(lines[i].trimStart())) i++;
  }
  return lines.slice(i).join("\n").trim();
}

// ---------- 发现 ----------

// 从 cwd 向上找 .agents/scripts,最近的在前;~/.agents 单独算全局(跳过,避免项目在 HOME 下时把 HOME 当 root)
export function scriptDirs(cwd) {
  const dirs = [];
  const home = os.homedir();
  let cur = safeReal(cwd);
  if (!cur) return dirs;
  for (;;) {
    if (cur !== home) {
      const d = path.join(cur, ".agents", "scripts");
      if (isDir(d)) dirs.push({ dir: d, root: cur });
    }
    const parent = path.dirname(cur);
    if (parent === cur) break;
    cur = parent;
  }
  return dirs;
}

function safeReal(p) {
  try {
    const r = fs.realpathSync(p);
    return isDir(r) ? r : null;
  } catch {
    return null;
  }
}

export function globalScriptsDir() {
  return path.join(os.homedir(), ".agents", "scripts");
}

// 一个文件 → 脚本对象;不合法(扩展名不支持/空 .md)返回 null
export function loadScriptFile(file, root) {
  const base = path.basename(file);
  if (base.startsWith(".") || base.startsWith("_")) return null; // ._ 前缀 = 私有/辅助,不成按钮
  const ext = path.extname(base).slice(1).toLowerCase();
  let st;
  try {
    st = fs.statSync(file);
  } catch {
    return null;
  }
  if (!st.isFile()) return null;
  const executable = !!(st.mode & 0o111);
  if (!EXTS.has(ext) && !(executable && ext === "")) return null;
  let text;
  try {
    text = fs.readFileSync(file, "utf8");
  } catch {
    return null;
  }
  const md = ext === "md";
  const h = parseHeader(text, { md });
  if (h.hidden) return null;
  const id = ext && ext !== "md" ? base.slice(0, -(ext.length + 1)) : base;
  const type = h.open ? "open" : md ? "send" : "run";
  const prompt = type === "send" ? bodyOf(text, { md }) : "";
  if (type === "send" && !prompt) return null;
  return {
    id, file, dir: path.dirname(file), root, ext, executable, type,
    title: h.title || (md ? id.replace(/\.md$/i, "") : id),
    desc: h.desc, group: h.group, order: h.order, icon: h.icon,
    params: h.params, confirm: h.confirm, long: h.long, port: h.port, cwd: h.cwd,
    env: h.env, shell: h.shell, timeout: h.timeout, outputs: h.outputs, then: h.then,
    open: h.open, prompt,
    mtime: st.mtimeMs,
  };
}

// 全部脚本:全局 < 远祖先 < 近目录(同名后者覆盖),按 order/title 排序
export function scanScripts(cwd) {
  const project = scriptDirs(cwd);
  const ordered = [];
  const g = globalScriptsDir();
  if (isDir(g)) ordered.push({ dir: g, root: "" }); // 全局脚本以请求的 cwd 为 root
  for (const d of project.slice().reverse()) ordered.push(d);
  const byId = new Map();
  for (const { dir, root } of ordered) {
    let names = [];
    try {
      names = fs.readdirSync(dir).sort();
    } catch {
      continue;
    }
    for (const n of names) {
      const s = loadScriptFile(path.join(dir, n), root);
      if (s) byId.set(s.id, s);
    }
  }
  const scripts = [...byId.values()].sort(
    (a, b) => a.order - b.order || a.title.localeCompare(b.title, "zh") || a.id.localeCompare(b.id),
  );
  return {
    root: project[0]?.root || cwd,
    dir: project[0]?.dir || (isDir(g) ? g : ""),
    scripts,
    dirs: ordered,
  };
}

// 目录内容签名(文件名+mtime+大小):agent_settled / fs.watch 时比对,变了才广播
export function scriptsSignature(cwd) {
  const parts = [];
  const dirs = scriptDirs(cwd).map((d) => d.dir);
  if (isDir(globalScriptsDir())) dirs.push(globalScriptsDir());
  for (const dir of dirs) {
    try {
      for (const n of fs.readdirSync(dir).sort()) {
        const st = fs.statSync(path.join(dir, n));
        parts.push(`${dir}/${n}:${st.mtimeMs}:${st.size}`);
      }
    } catch {}
  }
  return parts.join("|");
}

// ---------- glob(仅 @output 用:*, ?, **) ----------

export function globToRegExp(glob) {
  let re = "";
  for (let i = 0; i < glob.length; i++) {
    const c = glob[i];
    if (c === "*") {
      if (glob[i + 1] === "*") {
        i++;
        if (glob[i + 1] === "/") i++;
        re += "(?:.*/)?";
      } else re += "[^/]*";
    } else if (c === "?") re += "[^/]";
    else re += c.replace(/[.+^${}()|[\]\\]/g, "\\$&");
  }
  return new RegExp(`^${re}$`);
}

// 展开 root 下的 glob 为文件列表(限深/限量,防大仓库扫爆)
export function expandGlob(root, glob, { maxDepth = 10, maxEntries = 5000, maxFiles = 200 } = {}) {
  const re = globToRegExp(glob);
  const w = glob.search(/[*?]/);
  if (w < 0) {
    const f = path.join(root, glob);
    return isFile(f) ? [f] : [];
  }
  const fixed = glob.slice(0, w);
  const start = path.join(root, fixed.endsWith("/") ? fixed : path.dirname(fixed));
  // 没有 ** 的 glob 只扫固定深度(dist/*.apk 不递归)
  const depthLimit = glob.includes("**") ? maxDepth : glob.split("/").length - 1;
  const out = [];
  let seen = 0;
  const walk = (d, depth) => {
    if (out.length >= maxFiles || depth > depthLimit) return;
    let ents;
    try {
      ents = fs.readdirSync(d, { withFileTypes: true });
    } catch {
      return;
    }
    for (const e of ents) {
      if (++seen > maxEntries) return;
      const p = path.join(d, e.name);
      const rel = path.relative(root, p).split(path.sep).join("/");
      if (e.isDirectory()) {
        if (!e.name.startsWith(".") && e.name !== "node_modules") walk(p, depth + 1);
      } else if (e.isFile() && re.test(rel)) out.push(p);
    }
  };
  if (isDir(start)) walk(start, 0);
  return out;
}

// @output 文件下载白名单:路径必须在某脚本的 root 内且匹配其声明的 glob
export function resolveOutputFile(cwd, filePath) {
  const p = path.resolve(String(filePath || ""));
  for (const s of scanScripts(cwd).scripts) {
    if (!s.outputs.length) continue;
    const root = s.root || cwd;
    if (!p.startsWith(root + path.sep)) continue;
    const rel = path.relative(root, p).split(path.sep).join("/");
    if (s.outputs.some((g) => globToRegExp(g).test(rel))) return { file: p, root };
  }
  return null;
}

// 产物历史索引读取:最新在前,只留指定 cwd 的;exists 现查(产物可能已被后续构建清掉)
export function readOutputsIndex(file, cwd, limit = 60) {
  const root = path.resolve(String(cwd || ""));
  let lines;
  try {
    lines = fs.readFileSync(file, "utf8").split("\n").filter(Boolean);
  } catch {
    return [];
  }
  const out = [];
  for (let i = lines.length - 1; i >= 0 && out.length < limit; i--) {
    let e;
    try {
      e = JSON.parse(lines[i]);
    } catch {
      continue;
    }
    if (path.resolve(String(e.cwd || "")) !== root) continue;
    e.outputs = (e.outputs || []).map((o) => ({ ...o, exists: fs.existsSync(o.path) }));
    out.push(e);
  }
  return out;
}

// ---------- 监听:目录变化 / agent 收工 → 签名比对 → 只在真的变了时回调 ----------

export function createScriptsWatcher(onChange, { debounceMs = 300 } = {}) {
  const watchers = new Map(); // dir → Watcher
  const last = new Map(); // cwd → signature
  const timers = new Map(); // key → timer
  const fire = (key, cwd) => {
    clearTimeout(timers.get(key));
    timers.set(
      key,
      setTimeout(() => {
        timers.delete(key);
        const sig = scriptsSignature(cwd);
        if (last.get(cwd) === sig) return;
        last.set(cwd, sig);
        try {
          onChange(cwd);
        } catch {}
      }, debounceMs).unref(),
    );
  };
  return {
    // agent_settled 时调用:项目脚本变了才通知
    settled(cwd) {
      if (!scriptDirs(cwd).length) {
        last.delete(cwd);
        return;
      }
      const sig = scriptsSignature(cwd);
      if (last.get(cwd) === sig) return;
      const first = !last.has(cwd);
      last.set(cwd, sig);
      // 首次通常只记签名;但首次就已有脚本(AI 刚生成完 / 服务重启后首轮)也要广播,
      // 否则空项目生成按钮后菜单不刷新(生成前目录不存在,fs.watch 挂不上)
      if (!first || sig) onChange(cwd);
    },
    // 客户端拉列表时调用:确保相关目录都在监听
    watch(dirs) {
      for (const dir of dirs) {
        if (watchers.has(dir)) continue;
        try {
          const w = fs.watch(dir, { recursive: true }, () => fire(dir, dir));
          w.unref?.(); // 单测能自然退出的辅助(Linux 上 recursive watch 的 unref 实际无效,彻底释放靠 close())
          w.on("error", () => {});
          w.on("close", () => watchers.delete(dir));
          watchers.set(dir, w);
        } catch {}
      }
    },
    close() {
      for (const w of watchers.values()) w.close();
      for (const t of timers.values()) clearTimeout(t);
    },
  };
}

// ---------- 运行 ----------

function launchCommand(s) {
  if (s.executable) return [s.file];
  const interp = INTERP[s.ext] || "bash";
  return [interp, s.file];
}

function shLike(shell) {
  return /(^|\/)(ba|z|da|k)?sh$/.test(shell);
}

// 运行记录内存态:events 推给已连接的客户端;hello 快照带 steps + 末尾 300 行,新连接先补快照再收直播
// 用户级工具目录(只收存在的):交互 shell 的 rc 里有、服务的非交互登录 shell 里没有的那部分
export function userPathExtras(home = os.homedir()) {
  return [
    ".local/share/mise/shims", // mise:按所在目录的 mise.toml 解析 flutter/node/java…
    ".asdf/shims",
    ".local/bin",
    ".cargo/bin",
    "go/bin",
    ".npm-global/bin",
  ].map((c) => path.join(home, c)).filter((p) => isDir(p));
}

export function createScriptRunner({ runsDir, maxFinished = 30, ttlMs = 30 * 60_000, now = Date.now }) {
  fs.mkdirSync(runsDir, { recursive: true });
  const runs = new Map();
  // 产物历史索引:内存里的 run 30 分钟就 sweep,手机上晚点才来拿 APK 就没了 →
  // 跑完把产物落一行 JSONL(跨重启在);读的时候现查 exists(构建产物可能已被清理)
  const outputsIndex = path.join(runsDir, "outputs.jsonl");
  let counter = 0;

  // 启动清理:7 天前的日志
  try {
    for (const n of fs.readdirSync(runsDir)) {
      const p = path.join(runsDir, n);
      if (n.endsWith(".log") && now() - fs.statSync(p).mtimeMs > 7 * 24 * 3600e3) fs.unlinkSync(p);
    }
  } catch {}

  const genId = () => `r${now().toString(36)}${(counter++).toString(36)}`;

  function snapshot(run) {
    return {
      id: run.id, scriptId: run.script.id, title: run.script.title, state: run.state,
      startedAt: run.startedAt, endedAt: run.endedAt, ms: run.ms, code: run.code,
      timedOut: run.timedOut, aborted: run.aborted, steps: run.steps,
      lines: run.lines.slice(-300), dropped: run.dropped, outputs: run.outputs,
      logFile: run.logFile, long: !!run.script.long, port: run.script.port || 0,
      cwd: run.cwd,
    };
  }

  function emit(run, obj) {
    obj.seq = ++run.seq;
    const data = `data: ${JSON.stringify(obj)}\n\n`;
    for (const res of run.clients) {
      try {
        res.write(data);
      } catch {}
    }
  }

  function kill(run) {
    const child = run.child;
    if (!child || child.exitCode !== null) return;
    try {
      process.kill(-child.pid, "SIGTERM");
    } catch {
      try {
        child.kill("SIGTERM");
      } catch {}
    }
    setTimeout(() => {
      try {
        process.kill(-child.pid, "SIGKILL");
      } catch {
        try {
          child.kill("SIGKILL");
        } catch {}
      }
    }, 5000).unref();
  }

  function pushLine(run, s, line) {
    const t = now();
    if (t - run.win.t > 1000) {
      run.win.t = t;
      run.win.n = 0;
    }
    const k = run.steps.length - 1; // 所属步骤下标(首个 ## 之前 = -1),客户端结束后的分步折叠用
    run.lines.push({ s, line, k });
    if (run.lines.length > MAX_LINES) {
      run.lines.shift();
      run.dropped++;
    }
    if (++run.win.n > LIVE_RATE) return; // 刷屏保护:文件里有,不推流
    emit(run, { t: "log", s, line, k });
  }

  function finish(run, { code, signal, error }) {
    if (run.state !== "running") return;
    clearTimeout(run.timer);
    run.endedAt = now();
    run.ms = run.endedAt - run.startedAt;
    run.code = code;
    run.error = error || "";
    run.state = run.timedOut ? "timeout" : run.aborted ? "aborted" : code === 0 && !error ? "done" : "failed";
    if (run.state === "done" && run.script.outputs.length) {
      const root = run.script.root || run.cwd;
      const seen = new Set();
      for (const g of run.script.outputs) {
        for (const f of expandGlob(root, g)) {
          if (seen.has(f)) continue;
          seen.add(f);
          let st;
          try {
            st = fs.statSync(f);
          } catch {
            continue;
          }
          run.outputs.push({
            path: f, name: path.basename(f), rel: path.relative(root, f), size: st.size,
            fresh: st.mtimeMs >= run.startedAt - 1000,
          });
        }
      }
      run.outputs.sort((a, b) => Number(b.fresh) - Number(a.fresh) || b.name.localeCompare(a.name));
      run.outputs = run.outputs.slice(0, 30);
      indexRun(run);
    }
    emit(run, {
      t: "done", state: run.state, code: run.code, ms: run.ms, timedOut: run.timedOut, aborted: run.aborted,
      outputs: run.outputs, logFile: run.logFile, error: run.error,
    });
    const ls = run.logStream;
    run.logStream = null;
    ls?.end();
    for (const res of run.clients) {
      try {
        res.end();
      } catch {}
    }
    run.clients.clear();
    sweep();
  }

  async function spawnRun(run) {
    const s = run.script;
    const root = s.root || run.cwd;
    const cwd = path.resolve(root, s.cwd || ".");
    if (!isDir(cwd)) throw new Error(`cwd 不存在: ${cwd}`);
    const env = {
      ...process.env,
      PB_PROJECT: root,
      PB_SCRIPT: s.file,
      PB_RUN_ID: run.id,
      PB_RUN_LOG: run.logFile,
    };
    run.args.forEach((v, i) => {
      const p = s.params[i];
      if (p) env["PB_PARAM_" + p.name.toUpperCase().replace(/\W/g, "_")] = v;
    });
    Object.assign(env, s.env);
    // systemd 拉起的服务环境很瘦:补上用户级工具目录,让脚本里的 flutter/node/java… 和用户在终端里敲到的是同一份
    const have = new Set(String(env.PATH || "").split(path.delimiter));
    const extra = userPathExtras().filter((p) => !have.has(p));
    if (extra.length) env.PATH = [...extra, env.PATH || ""].filter(Boolean).join(path.delimiter);
    const cmd = launchCommand(s);
    const shell = s.shell || process.env.SHELL || "/bin/bash";
    run.logStream = fs.createWriteStream(run.logFile, { flags: "a" });
    run.logStream.on("error", () => {});
    run.logStream.write(`# ${new Date(run.startedAt).toISOString()} ${s.file} ${run.args.map((a) => JSON.stringify(a)).join(" ")}\n`);
    let child;
    if (shLike(shell)) {
      // 登录 shell 加载用户 profile(mise/nvm/venv);$0/$@ 传命令与参数,免拼接转义
      child = spawn(shell, ["-lc", 'exec "$0" "$@"', ...cmd, ...run.args], { cwd, env, detached: true, stdio: ["ignore", "pipe", "pipe"] });
    } else {
      child = spawn(cmd[0], [...cmd.slice(1), ...run.args], { cwd, env, detached: true, stdio: ["ignore", "pipe", "pipe"] });
    }
    run.child = child;
    const onLine = (st) => (line) => {
      run.logStream?.write(line + "\n");
      const sm = /^##\s+(.+?)\s*$/.exec(line);
      if (sm) {
        run.steps.push(sm[1]);
        emit(run, { t: "step", name: sm[1] });
        return;
      }
      pushLine(run, st, line);
    };
    readline.createInterface({ input: child.stdout }).on("line", onLine("out"));
    readline.createInterface({ input: child.stderr }).on("line", onLine("err"));
    if (!s.long && s.timeout > 0) {
      run.timer = setTimeout(() => {
        run.timedOut = true;
        kill(run);
      }, s.timeout * 1000);
    }
    child.on("error", (err) => finish(run, { code: -1, error: String(err?.message || err) }));
    child.on("close", (code, signal) => finish(run, { code: code ?? (signal ? 128 : 0), signal }));
  }

  function start(script, args = [], cwd) {
    const id = genId();
    const run = {
      id, script, args: args.map(String), cwd,
      state: "running", startedAt: now(), endedAt: 0, ms: 0, code: null, error: "",
      timedOut: false, aborted: false, steps: [], lines: [], dropped: 0, outputs: [],
      logFile: path.join(runsDir, `${id}.log`), clients: new Set(), seq: 0,
      child: null, timer: null, logStream: null, win: { t: 0, n: 0 },
    };
    runs.set(id, run);
    emit(run, { t: "start", id, scriptId: script.id, title: script.title, startedAt: run.startedAt, long: !!script.long });
    spawnRun(run).catch((err) => finish(run, { code: -1, error: String(err?.message || err) }));
    return run;
  }

  function abort(run) {
    if (run.state !== "running") return;
    run.aborted = true;
    kill(run);
  }

  // SSE:先补快照再直播;已结束的直接给快照后收尾
  function attach(run, req, res) {
    res.writeHead(200, {
      "content-type": "text/event-stream",
      "cache-control": "no-cache",
      connection: "keep-alive",
      "access-control-allow-origin": "*",
    });
    res.write(`data: ${JSON.stringify({ t: "hello", run: snapshot(run) })}\n\n`);
    if (run.state !== "running") return res.end();
    run.clients.add(res);
    const hb = setInterval(() => {
      try {
        res.write(": hb\n\n");
      } catch {}
    }, 15000);
    req.on("close", () => {
      clearInterval(hb);
      run.clients.delete(res);
    });
  }

  function sweep() {
    const finished = [...runs.values()].filter((r) => r.state !== "running").sort((a, b) => a.endedAt - b.endedAt);
    for (const r of finished) if (now() - r.endedAt > ttlMs) runs.delete(r.id);
    const left = finished.filter((r) => runs.has(r.id));
    for (const r of left.slice(0, Math.max(0, left.length - maxFinished))) runs.delete(r.id);
  }

  function indexRun(run) {
    if (!run.outputs.length) return;
    try {
      fs.appendFileSync(
        outputsIndex,
        JSON.stringify({
          runId: run.id, scriptId: run.script.id, title: run.script.title, state: run.state,
          startedAt: run.startedAt, endedAt: run.endedAt, cwd: run.cwd, outputs: run.outputs,
        }) + "\n",
      );
      const lines = fs.readFileSync(outputsIndex, "utf8").split("\n").filter(Boolean);
      if (lines.length > 200) fs.writeFileSync(outputsIndex, lines.slice(-200).join("\n") + "\n");
    } catch {}
  }

  const sweeper = setInterval(sweep, 60_000);
  sweeper.unref();

  return {
    start, abort, attach, snapshot, sweep,
    get: (id) => runs.get(id) || null,
    active: () => [...runs.values()].filter((r) => r.state === "running"),
    outputsIndexEntries: (cwd, limit) => readOutputsIndex(outputsIndex, cwd, limit),
  };
}

// ---------- 预置提示词(空态 chip / 「+」菜单发给 AI 的消息,与规范同源) ----------

export const GENERATE_PROMPT = [
  "请按 project-scripts 规范为当前项目配置快捷按钮(先加载 skill:project-scripts,按其中的规则与自检清单执行)。",
  "要求:",
  "1. 先扫描项目已有的命令与流程:package.json scripts、Makefile/justfile、CI 配置、README、现有脚本、CLAUDE.md/AGENTS.md 的「常用命令」;已有的优先用 stub 包装,不要重写。",
  "2. 在 .agents/scripts/ 下生成常用按钮:dev / test / build 等项目有的才建,有发布流程再建 release 并加 @confirm;每个脚本写 @title/@desc,长驻服务标 @long 和 @port,产物标 @output,需要 AI 判断而非确定性执行的流程用 .md + @send。",
  "3. 写完自检:头部字段合法、bash -n 语法通过、能空跑的(--help 等)跑一次;不要执行有副作用的命令(构建/发布/安装/部署)。",
  "4. 最后逐个说明生成了哪些按钮、用途、哪些需要参数或确认。按钮会自动出现在 PiBuddy 输入框上方,不用让用户手动刷新。",
].join("\n");

export function regeneratePrompt(titles) {
  const list = titles.length ? titles.join("、") : "(无)";
  return [
    "请按 project-scripts 规范(先加载 skill:project-scripts)重新扫描当前项目,补齐缺失的快捷按钮。",
    `现有按钮:${list}。只补缺失的,不删不改已有的(除非明显有错)。`,
    "写完自检(头部字段合法、bash -n、能空跑的跑一次;不要执行有副作用的命令),然后说明新增了哪些按钮。",
  ].join("\n");
}

// GET /api/scripts 的响应体
export function describeScripts(cwd, runner) {
  const sc = scanScripts(cwd);
  const active = runner ? runner.active() : [];
  return {
    root: sc.root,
    dir: sc.dir,
    dirs: sc.dirs, // 调用方据此挂 fs.watch
    scripts: sc.scripts.map((s) => {
      const run = active.find((r) => r.script.file === s.file);
      return { ...s, running: run ? run.id : null };
    }),
    generatePrompt: GENERATE_PROMPT,
    regeneratePrompt: regeneratePrompt(sc.scripts.map((s) => s.title)),
  };
}
