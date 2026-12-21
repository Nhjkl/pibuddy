// skills.mjs — /api/skills:技能列表(输入框联想 + 设置页管理)与启停
// 列表与真实会话同源:DefaultPackageManager.resolve() 给全量(含禁用项 + enabled 标志),再逐个用 loadSkillsFromDir
// 解析 SKILL.md 取 description/disableModelInvocation(顺带拿到 SDK 的校验诊断);cwd 级 TTL 缓存 + 在途去重;
// 失败退回两目录纯文件扫描——联想是锦上添花,不能挂。
// 启停直接写 Pi 原生 settings(skills 数组的 !glob/+path/-path、packages[i].skills),规则与 `pi config` 同构:
// 与 TUI 互通、真实会话 reload 即生效,不另存一套 PiBuddy 私有开关(两套状态会漂)。
// 增删改(P1):改/建交给会话里的 AI(客户端只预填提示词),服务端只做两件确定性的事——
// 「仅命令触发」原子改 frontmatter 的 disable-model-invocation;删除 = 整个目录移进 ~/.pi/agent/skills-trash(可手动恢复)。
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { DefaultPackageManager, getAgentDir, loadSkillsFromDir } from "@earendil-works/pi-coding-agent";
import { send, readBody } from "./http.mjs";
import { createTtlCache } from "./concurrency.mjs";
import { isProjectTrusted, trustProject } from "./trust.mjs";
import { safeReal, backup, localStamp, settingsFileFor, moveToTrash } from "./fsutil.mjs";
import { makeSettings } from "./resource_env.mjs";

const SKILL_TTL = 60_000;
const DETAIL_MAX_CHARS = 20_000;
const DETAIL_MAX_FILES = 200;
const SKIP_DIRS = new Set([".git", "node_modules", "__pycache__"]);
const RESOURCE_KEYS = ["extensions", "skills", "prompts", "themes"];

const isOverride = (e) => e.startsWith("!") || e.startsWith("+") || e.startsWith("-");
const entryTarget = (e) => (isOverride(e) ? e.slice(1) : e);
const itemScope = (md) => (md.scope === "project" ? "project" : "user");
const isLocalPath = (s) => path.isAbsolute(s) || s === "." || s.startsWith("./") || s.startsWith("../");
const topLevelBaseDir = (scope, cwd, agentDir) => (scope === "project" ? path.join(cwd, ".pi") : agentDir);

// pi config getResourcePatternForScope 同构:写入层 ≠ 来源层(跨层引用)用绝对路径,否则相对 baseDir
export function patternFor(md, p, scope, cwd, agentDir) {
  const src = itemScope(md);
  if (scope !== src || md.source === "builtin") return p;
  return path.relative(md.baseDir ?? topLevelBaseDir(src, cwd, agentDir), p);
}
const packagePattern = (md, p) => path.relative(md.baseDir ?? path.dirname(p), p);
// 一次切换要清掉的旧条目目标(相对写入层 / 绝对 / 相对写入层 baseDir / 相对来源 baseDir),pi config getTopLevelOverridePatterns 同款
function topLevelTargets(md, p, scope, cwd, agentDir) {
  const set = new Set([patternFor(md, p, scope, cwd, agentDir), p, path.relative(topLevelBaseDir(scope, cwd, agentDir), p)]);
  if (md.baseDir) set.add(path.relative(md.baseDir, p));
  return set;
}
// pi config getOverrideStateFromEntries:命中目标的条目里 !/- → unload,其余(+ 或裸路径)→ load,取最后一个命中
function overrideState(entries, patterns, emptyIsUnload = false) {
  if (entries.length === 0 && emptyIsUnload) return "unload";
  let state = "inherit";
  for (const e of entries) {
    if (patterns.has(entryTarget(e))) state = e.startsWith("!") || e.startsWith("-") ? "unload" : "load";
  }
  return state;
}
// 包身份:npm/git 按源串相等,本地路径按各自层 baseDir 解析后比绝对路径(pi config packageSourceStringMatches)
function samePackageSource(a, aScope, b, bScope, cwd, agentDir) {
  if (a === b) return true;
  if (!isLocalPath(a) || !isLocalPath(b)) return false;
  return path.resolve(topLevelBaseDir(aScope, cwd, agentDir), a) === path.resolve(topLevelBaseDir(bScope, cwd, agentDir), b);
}
const hasResourceKeys = (pkg) => RESOURCE_KEYS.some((k) => pkg[k] !== undefined);
// 没有任何资源过滤键的包条目还原成裸源串(与 pi 手写 settings 的形态一致)
const normalizePackage = (pkg) => (hasResourceKeys(pkg) ? pkg : pkg.source);

// 用户/全局视图开关,top-level(pi config toggleTopLevelResource):清掉同目标旧条目,再 push -pat / +pat
export function applyTopLevelToggle(current, pattern, enabled) {
  const updated = (current ?? []).filter((e) => entryTarget(e) !== pattern);
  updated.push(`${enabled ? "+" : "-"}${pattern}`);
  return updated;
}
// 项目视图三态,top-level(pi config setProjectTopLevelOverride):继承全局的项(含项目 settings 用裸路径引用进来的全局项)用绝对路径,
// 并补一条裸路径让它进项目候选;住在项目里的项相对 .pi
export function applyProjectTopLevelOverride(current, md, p, state, cwd, agentDir, inherited = itemScope(md) === "user") {
  const pattern = inherited ? p : patternFor(md, p, "project", cwd, agentDir);
  const patterns = topLevelTargets(md, p, "project", cwd, agentDir);
  const updated = (current ?? []).filter((e) => {
    const t = entryTarget(e);
    if (isOverride(e) && patterns.has(t)) return false;
    return !(state === "inherit" && inherited && t === pattern);
  });
  if (state !== "inherit") {
    if (inherited && md.source !== "builtin" && !updated.includes(pattern)) updated.push(pattern);
    updated.push(`${state === "load" ? "+" : "-"}${pattern}`);
  }
  return updated;
}
// 用户/全局视图开关,包内 skill(pi config togglePackageResource):包条目字符串 → 对象,skills 过滤键记 +/-pat
export function applyPackageToggle(packages, source, pattern, enabled) {
  const list = [...(packages ?? [])];
  const idx = list.findIndex((x) => (typeof x === "string" ? x : x.source) === source);
  if (idx === -1) return null;
  const pkg = typeof list[idx] === "string" ? { source: list[idx] } : { ...list[idx] };
  const updated = (pkg.skills ?? []).filter((e) => entryTarget(e) !== pattern);
  updated.push(`${enabled ? "+" : "-"}${pattern}`);
  pkg.skills = updated.length ? updated : undefined;
  list[idx] = normalizePackage(pkg);
  return list;
}
// 项目视图三态,包内 skill(pi config setProjectPackageOverride):项目 settings 没这条包就补一条 autoload:false 的过滤增量
export function applyProjectPackageOverride(packages, md, p, state, cwd, agentDir) {
  const list = [...(packages ?? [])];
  const src = itemScope(md);
  let idx = list.findIndex((x) => samePackageSource(md.source, src, typeof x === "string" ? x : x.source, "project", cwd, agentDir));
  if (idx === -1) {
    if (state === "inherit") return null;
    list.push({ source: md.source, autoload: false });
    idx = list.length - 1;
  }
  const pkg = typeof list[idx] === "string" ? { source: list[idx] } : { ...list[idx] };
  const pattern = packagePattern(md, p);
  const updated = (pkg.skills ?? []).filter((e) => entryTarget(e) !== pattern);
  if (state !== "inherit") updated.push(`${state === "load" ? "+" : "-"}${pattern}`);
  pkg.skills = updated.length ? updated : undefined;
  if (hasResourceKeys(pkg)) list[idx] = pkg;
  else if (pkg.autoload === false) list.splice(idx, 1);
  else list[idx] = pkg.source;
  return list;
}

// 单个 SKILL.md 的解析 + 校验交给 SDK(规则:缺 description / 畸形 frontmatter 不加载),目录含 SKILL.md 即 skill 根
function describe(p) {
  try {
    const r = loadSkillsFromDir({ dir: path.dirname(p), source: "probe" });
    const key = safeReal(p);
    return { skill: r.skills.find((s) => safeReal(s.filePath) === key) ?? null, diagnostics: r.diagnostics ?? [] };
  } catch (e) {
    return { skill: null, diagnostics: [{ type: "error", path: p, message: String(e?.message || e) }] };
  }
}

function walkFiles(dir, base = dir, out = [], depth = 0) {
  let names;
  try {
    names = fs.readdirSync(dir, { withFileTypes: true });
  } catch {
    return out; // 子目录读不了:返回已收集部分,详情文件列表尽力而为
  }
  for (const d of names) {
    if (out.length >= DETAIL_MAX_FILES) break;
    if (SKIP_DIRS.has(d.name) || d.name === ".git") continue;
    const full = path.join(dir, d.name);
    if (d.isDirectory()) {
      if (depth < 4) walkFiles(full, base, out, depth + 1);
    } else if (d.isFile()) {
      try {
        out.push({ rel: path.relative(base, full), size: fs.statSync(full).size });
      } catch (e) {
        // 刚列出的文件 stat 失败(被并发删走):跳过并记日志,别无声少文件
        console.warn("skill 文件 stat 失败:", e?.message ?? e);
      }
    }
  }
  return out;
}

// 改写 SKILL.md frontmatter 的一个键:已有该键就替换/删除那一行,没有就追加;false 等价于删行(缺省即 false);
// 正文与其余行原样保留。没有 frontmatter 且要删 → 不动文件(没什么可删)
export function setFrontmatterFlag(src, key, value) {
  const m = src.match(/^---\r?\n([\s\S]*?)\r?\n---\r?\n?/);
  if (!m && value === false) return src;
  const nl = m && m[0].includes("\r\n") ? "\r\n" : "\n";
  const re = new RegExp(`^${key}\\s*:.*$`);
  const lines = (m ? m[1].split(/\r?\n/) : []).filter((l) => !re.test(l));
  if (value !== false) lines.push(`${key}: ${String(value)}`);
  return `---${nl}${lines.join(nl)}${nl}---${nl}${m ? src.slice(m[0].length) : src}`;
}

// 返回 handle(req, res, url):命中 /api/skills* 回包并返回 true。缓存与在途表按实例持有(可测、可多实例)
export function createSkills({ defaultCwd, gSend = () => {}, onSkillsChanged = () => {} }) {
  const cache = createTtlCache(SKILL_TTL); // 解析失败不落缓存,调用方退回纯文件扫描

  async function resolveAll(cwd, agentDir, { project = true, trusted = true } = {}) {
    // 全局视角(忽略项目设置)用 agentDir 当 cwd:那里没有 .pi/settings.json 也未被信任,项目层即为空
    const pm = new DefaultPackageManager({
      cwd: project ? cwd : agentDir,
      agentDir,
      settingsManager: makeSettings(project ? cwd : agentDir, { trusted: project && trusted }),
    });
    const resolved = await pm.resolve(() => Promise.resolve("skip")); // 缺包不装不报:列表/开关不能被一个坏包挂住
    return resolved;
  }

  // 两份解析:合并视图(真实会话看到的)+ 全局视图(忽略项目设置,项目三态的"继承态"从这里算)
  async function resolveViews(cwd, { trusted = isProjectTrusted(cwd, getAgentDir()) } = {}) {
    const agentDir = getAgentDir();
    const [main, inherited] = await Promise.all([
      resolveAll(cwd, agentDir, { trusted }),
      resolveAll(cwd, agentDir, { project: false }),
    ]);
    return { agentDir, main, inherited };
  }

  async function buildPayload(cwd) {
    const agentDir = getAgentDir();
    // 未信任的项目:SDK 不读它的 .pi/settings.json,项目 skill/包也不解析——和真实会话、终端 pi 一致
    const { main, inherited } = await resolveViews(cwd, { trusted: isProjectTrusted(cwd, agentDir) });
    const settingsManager = makeSettings(cwd);
    const project = settingsManager.getProjectSettings() ?? {};
    const inheritedByKey = new Map(inherited.skills.map((r) => [safeReal(r.path), r.enabled]));
    const diagnostics = [];
    const skills = main.skills.map((r) => {
      const md = r.metadata;
      const scope = itemScope(md);
      const { skill, diagnostics: diags } = describe(r.path);
      diagnostics.push(...diags);
      const valid = !!skill?.description;
      return {
        name: skill?.name ?? path.basename(path.dirname(r.path)),
        description: skill?.description ?? "",
        path: r.path,
        dir: path.dirname(r.path),
        source: scope === "project" ? "project" : "global",
        scope,
        origin: md.origin,
        package: md.origin === "package" ? md.source : undefined,
        enabled: r.enabled,
        // 项目层没写这条时,继承态就是它自己的 enabled;写了才算得出真实继承值
        inheritedEnabled: inheritedByKey.has(safeReal(r.path)) ? inheritedByKey.get(safeReal(r.path)) : r.enabled,
        // 合并视图是 user 级,或全局视图里本就有它:全局开关轮得到它(客户端把被项目数组引进的全局项放回全局组)
        inheritedGlobal: scope === "user" || inheritedByKey.has(safeReal(r.path)),
        projectState: md.origin === "top-level"
          ? overrideState(project.skills ?? [], topLevelTargets(md, r.path, "project", cwd, agentDir))
          : packageProjectState(md, r.path, project, cwd, agentDir),
        valid,
        disableModelInvocation: !!skill?.disableModelInvocation,
      };
    });
    for (const f of main.installFailures ?? []) diagnostics.push({ type: "error", path: f.source, message: f.message ?? String(f) });
    return { skills, diagnostics, trusted: settingsManager.isProjectTrusted(), cwd };
  }

  function packageProjectState(md, p, project, cwd, agentDir) {
    const pkg = (project.packages ?? [])
      .map((x) => (typeof x === "string" ? { source: x } : x))
      .find((x) => samePackageSource(md.source, itemScope(md), x.source, "project", cwd, agentDir));
    if (!pkg || pkg.skills === undefined) return "inherit";
    return overrideState(pkg.skills, new Set([packagePattern(md, p)]), pkg.autoload !== false);
  }

  async function listFull(cwd, { force = false } = {}) {
    try {
      return await cache.get(cwd, () => buildPayload(cwd), { force });
    } catch {
      return scanFallback(cwd); // 调用方退回纯文件扫描(会漏掉包内 skill,但联想不能挂)
    }
  }

  // 纯扫 ~/.pi/agent/skills + 项目 .pi/skills:会漏掉 ~/.agents/skills、祖先 .agents/skills、包内 skill,但联想不能挂
  function scanFallback(cwd) {
    const scan = (dir, source) => {
      try {
        return loadSkillsFromDir({ dir, source }).skills;
      } catch {
        return []; // 目录不存在/不可读:该级为空
      }
    };
    const all = [...scan(path.join(getAgentDir(), "skills"), "user"), ...scan(path.join(cwd, ".pi", "skills"), "project")];
    const skills = [...new Map(all.map((s) => [s.name, s])).values()].map((s) => ({
      name: s.name,
      description: s.description ?? "",
      path: s.filePath,
      dir: path.dirname(s.filePath),
      source: s.sourceInfo?.scope === "project" ? "project" : "global",
      scope: s.sourceInfo?.scope === "project" ? "project" : "user",
      origin: "top-level",
      inheritedGlobal: s.sourceInfo?.scope !== "project",
      enabled: true,
      inheritedEnabled: true,
      projectState: "inherit",
      valid: true,
      disableModelInvocation: !!s.disableModelInvocation,
    }));
    return { skills, diagnostics: [], trusted: false, cwd, fallback: true };
  }

  async function detail(cwd, p) {
    const payload = await listFull(cwd);
    const item = payload.skills.find((s) => safeReal(s.path) === safeReal(p));
    if (!item) return null; // 只给列表里有的 skill 看详情:不做任意路径读取
    const skillPath = item.path;
    let body = "";
    try {
      body = fs.readFileSync(skillPath, "utf8");
    } catch {
      // 文件读不到(刚被删/权限):详情页正文留空,列表数据不受影响
    }
    const stripped = body.replace(/^---\n[\s\S]*?\n---\n?/, "");
    const st = fs.existsSync(skillPath) ? fs.statSync(skillPath) : null;
    return {
      ...item,
      body: stripped.slice(0, DETAIL_MAX_CHARS),
      truncated: stripped.length > DETAIL_MAX_CHARS,
      files: walkFiles(item.dir),
      mtime: st ? st.mtime.toISOString() : null,
    };
  }

  async function notifyChanged(cwd, global) {
    if (global) cache.clear();
    else cache.delete(cwd);
    await onSkillsChanged(cwd, { global });
    gSend({ t: "skills_changed", cwd });
  }

  async function toggle(cwd, body) {
    const p = String(body?.path ?? "");
    const scope = body?.scope === "project" ? "project" : "user";
    if (!p) return { code: 400, error: "path required" };
    const agentDir = getAgentDir();
    const { main, inherited } = await resolveViews(cwd);
    const hit = main.skills.find((r) => safeReal(r.path) === safeReal(p));
    if (!hit) return { code: 404, error: "skill not found" };
    const md = hit.metadata;
    // 项目 settings 用裸路径把全局项引进项目后,合并视图里它的 metadata 会变成 project:继承态要靠全局视图判定
    const inheritedGlobal = itemScope(md) === "user" || inherited.skills.some((r) => safeReal(r.path) === safeReal(p));
    // 项目视图的开关是用户对着本项目明确按的:按下去就等于信任,写 .pi/settings.json 的前提也是已信任
    if (scope === "project") trustProject(cwd, agentDir);
    const settingsManager = makeSettings(cwd, { trusted: scope === "project" || isProjectTrusted(cwd, agentDir) });
    const settingsFile = settingsFileFor(cwd, scope);
    let write;
    if (scope === "user") {
      if (typeof body?.enabled !== "boolean") return { code: 400, error: "enabled (boolean) required" };
      // 纯项目 skill(全局视图里没有)不能在全局视图切换
      if (!inheritedGlobal) return { code: 400, error: "项目 skill 不能在全局视图切换" };
      // 全局开关只读写原始全局数组:getSkillPaths()/getPackages() 是合并视图,项目定义 skills/packages 键时会把项目数组拷进全局文件
      // pattern/source 取继承视图的 metadata:项目裸路径引进的全局项,合并视图的 baseDir/source 在项目层,pattern 与包标识都会算错
      const inh = inherited.skills.find((r) => safeReal(r.path) === safeReal(p));
      const g = settingsManager.getGlobalSettings();
      const bak = backup(settingsFile);
      if (md.origin === "top-level") {
        const pattern = patternFor(inh?.metadata ?? md, hit.path, "user", cwd, agentDir);
        settingsManager.setSkillPaths(applyTopLevelToggle(g.skills ?? [], pattern, body.enabled));
      } else {
        const next = applyPackageToggle(g.packages ?? [], inh?.metadata?.source ?? md.source, packagePattern(inh?.metadata ?? md, hit.path), body.enabled);
        if (!next) return { code: 409, error: "package source not in settings" };
        settingsManager.setPackages(next);
      }
      write = { bak };
    } else {
      const state = body?.state;
      if (!["inherit", "load", "unload"].includes(state)) return { code: 400, error: "state must be inherit|load|unload" };
      backup(settingsFile);
      const project = settingsManager.getProjectSettings() ?? {};
      if (md.origin === "top-level") {
        settingsManager.setProjectSkillPaths(applyProjectTopLevelOverride(project.skills, md, hit.path, state, cwd, agentDir, inheritedGlobal));
      } else {
        const next = applyProjectPackageOverride(project.packages, md, hit.path, state, cwd, agentDir);
        if (next) settingsManager.setProjectPackages(next);
      }
    }
    await notifyChanged(cwd, scope === "user");
    return { ok: true, ...(await listFull(cwd, { force: true })) };
  }

  // 列表里找一项(先强制重扫,免得刚建的 skill 被 60s 缓存挡住);只认列表内路径,不做任意路径写/删
  async function findItem(cwd, p) {
    if (!p) return { code: 400, error: "path required" };
    const payload = await listFull(cwd, { force: true });
    const item = payload.skills.find((s) => safeReal(s.path) === safeReal(p));
    return item ? { item } : { code: 404, error: "skill not found" };
  }

  // 「仅命令触发」:原子改 SKILL.md 的 disable-model-invocation(临时文件 + rename,保留原权限);包内 skill 不能改
  async function invocation(cwd, body) {
    if (typeof body?.disable !== "boolean") return { code: 400, error: "disable (boolean) required" };
    const found = await findItem(cwd, String(body?.path ?? ""));
    if (!found.item) return found;
    const { item } = found;
    if (item.origin === "package") return { code: 400, error: "包内 skill 不能改:升级包或联系作者;只想禁用请用开关" };
    let src;
    try {
      src = fs.readFileSync(item.path, "utf8");
    } catch (e) {
      return { code: 500, error: `读取失败:${e?.message ?? e}` };
    }
    const next = setFrontmatterFlag(src, "disable-model-invocation", body.disable);
    try {
      const tmp = `${item.path}.pibuddy-tmp`;
      fs.writeFileSync(tmp, next);
      fs.chmodSync(tmp, fs.statSync(item.path).mode);
      fs.renameSync(tmp, item.path);
    } catch (e) {
      return { code: 500, error: `写入失败:${e?.message ?? e}` };
    }
    await notifyChanged(cwd, item.scope === "user");
    return { ok: true, ...(await listFull(cwd, { force: true })) };
  }

  // 自动发现根目录本身永远不是删除目标(根目录直接放 SKILL.md 时 item.dir 会等于根,整根进回收站就全没了)
  function isSkillRoot(dir, cwd, agentDir) {
    const roots = [path.join(agentDir, "skills"), path.join(cwd, ".pi", "skills"), path.join(os.homedir(), ".agents", "skills")];
    for (let d = cwd; ; d = path.dirname(d)) {
      roots.push(path.join(d, ".agents", "skills"));
      if (d === path.dirname(d)) break;
    }
    return roots.some((r) => safeReal(r) === safeReal(dir));
  }

  // 删除:目录型 skill(<dir>/SKILL.md)整个目录进回收站;skills 根下的裸 .md 只动那个文件;包内 skill 不能删
  async function removeSkill(cwd, p) {
    const found = await findItem(cwd, p);
    if (!found.item) return found;
    const { item } = found;
    if (item.origin === "package") return { code: 400, error: "包内 skill 不能删:用开关禁用,或在终端 pi remove 卸载整个包" };
    const isDirSkill = path.basename(item.path) === "SKILL.md";
    if (isDirSkill && isSkillRoot(item.dir, cwd, getAgentDir())) return { code: 400, error: "这是发现根目录,不能删除" };
    const target = isDirSkill ? item.dir : item.path;
    let trash;
    try {
      trash = moveToTrash(target, path.join(getAgentDir(), "skills-trash"));
    } catch (e) {
      return { code: 500, error: `删除失败:${e?.message ?? e}` };
    }
    await notifyChanged(cwd, item.scope === "user");
    return { ok: true, trash, ...(await listFull(cwd, { force: true })) };
  }

  const handleSkillsApi = async function handleSkillsApi(req, res, url) {
    if (!url.pathname.startsWith("/api/skill")) return false;
    const cwd = url.searchParams.get("cwd") || defaultCwd;
    if (url.pathname === "/api/skills" && req.method === "GET") {
      // fresh=1:管理页打开/刷新/诊断时绕过 60s 缓存(AI 刚建好 skill 就回来核对,不能等缓存过期)
      send(res, 200, await listFull(cwd, { force: url.searchParams.get("fresh") === "1" }));
      return true;
    }
    if (url.pathname === "/api/skill" && req.method === "GET") {
      const d = await detail(cwd, url.searchParams.get("path") ?? "");
      if (!d) return send(res, 404, { error: "skill not found" }), true;
      send(res, 200, d);
      return true;
    }
    if (url.pathname === "/api/skill" && req.method === "DELETE") {
      const r = await removeSkill(cwd, url.searchParams.get("path") ?? "");
      send(res, r.code ?? 200, r);
      return true;
    }
    if (url.pathname === "/api/skills/usage" && req.method === "GET") {
      // 已下线:客户端若仍请求只回空,不扫描
      send(res, 200, { usage: [], files: 0, ms: 0 });
      return true;
    }
    if (url.pathname === "/api/skills/trust" && req.method === "POST") {
      trustProject(cwd, getAgentDir());
      await notifyChanged(cwd, false);
      send(res, 200, { ok: true, ...(await listFull(cwd, { force: true })) });
      return true;
    }
    if (url.pathname === "/api/skills/toggle" && req.method === "POST") {
      const r = await toggle(cwd, await readBody(req));
      send(res, r.code ?? 200, r);
      return true;
    }
    if (url.pathname === "/api/skill/invocation" && req.method === "POST") {
      const r = await invocation(cwd, await readBody(req));
      send(res, r.code ?? 200, r);
      return true;
    }
    return false;
  };
  handleSkillsApi.clearCache = () => cache.clear();
  // /api/overview 摘要取数器:复用 listFull 缓存,只取计数;失败返回 null(客户端隐藏卡片)
  handleSkillsApi.overview = async (cwd) => {
    try {
      const r = await listFull(cwd);
      return {
        total: r.skills.length,
        enabled: r.skills.filter((s) => s.enabled !== false && s.valid !== false).length,
        diagnostics: r.diagnostics.length,
      };
    } catch {
      return null;
    }
  };
  return handleSkillsApi;
}

// 活会话的 settingsManager 建会话时按当时的信任态建的;之后项目被信任了(trust.json 有记录),reload 前先把它翻过来,
// 项目级 packages/扩展/MCP 才会跟着进来。只往"信任"方向翻:取消信任要新开会话才算
function syncTrust(e) {
  try {
    if (e.settingsManager && !e.settingsManager.isProjectTrusted() && isProjectTrusted(e.cwd, getAgentDir())) {
      e.settingsManager.setProjectTrusted(true);
    }
  } catch (e) {
    // 翻信任态失败:项目级 packages/扩展/MCP 进不来,用户只会在 reload 后发现少了东西
    console.warn("同步项目信任态失败:", e?.message ?? e);
  }
}

// 技能变动同步到活会话:
// - global=true 代表改了全局 skill/settings,影响所有活会话;否则只刷同 cwd
// - 空闲(非 streaming/compacting)进 cmdLock 立即 reload;在跑的记 skillsDirty,等 agent_settled 后由 flushDirtySkills 补刷
export async function syncSkillsToSessions(live, cwd, { global = false, cmdLock } = {}) {
  for (const [id, e] of live.entries()) {
    if (!global && e.cwd !== cwd) continue;
    if (e.s.isStreaming || e.s.isCompacting) {
      e.skillsDirty = true;
      continue;
    }
    const run = async () => {
      if (live.get(id) !== e) return;
      if (e.s.isStreaming || e.s.isCompacting) {
        e.skillsDirty = true;
        return;
      }
      e.skillsDirty = false;
      syncTrust(e);
      await e.s.reload();
    };
    await (cmdLock ? cmdLock.run(id, run) : run()).catch(() => {});
  }
}

// agent_settled 后调用:若运行期间曾有技能变动,此刻补一次 reload,免得活会话一直停在旧列表
export async function flushDirtySkills(entry) {
  if (!entry?.skillsDirty) return false;
  if (entry.s.isStreaming || entry.s.isCompacting) return false;
  entry.skillsDirty = false;
  try {
    syncTrust(entry);
    await entry.s.reload();
    return true;
  } catch {
    return false; // 补刷失败:活会话留在旧列表,下次变动或新会话再对齐
  }
}
