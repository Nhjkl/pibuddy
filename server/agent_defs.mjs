// agent_defs.mjs — /api/agents:子代理定义的管理(列表 / 新建覆盖 / 启停 / 删除)
// 定义就是 agents/*.md 纯文件:列表 = listAgentDefs 全量(含禁用与被遮蔽);与运行时(subagents.mjs)
// 同一份解析。写后 resetAgentCache() 即对 subagent 工具的名册生效(它每次调用现查),活会话无需 reload;
// 同时广播 agents_changed(客户端管理页可据此重拉,当前客户端用响应刷新,不依赖到达时序)。
// 启停 = 原子改 frontmatter 的 enabled;删除 = 移进 ~/.pi/agent/agents-trash(可手动恢复)。
import fs from "node:fs";
import path from "node:path";
import { getAgentDir } from "@earendil-works/pi-coding-agent";
import { send, readBody } from "./http.mjs";
import { safeReal, localStamp, moveToTrash } from "./fsutil.mjs";
import { isProjectTrusted } from "./trust.mjs";
import { parseAgentMeta, listAgentDefs, resetAgentCache } from "./subagents.mjs";

const NAME_RE = /^[a-z0-9][a-z0-9_-]{0,31}$/;

// 字段 → 文件文本。只输出有值的键;enabled 恒写(toggle 之后行一定存在);tools 单行逗号分隔;
// 行内值不能带换行(调用方已收口),首尾引号剥掉——parseAgentMeta 读回时会剥,写时先剥保证往返一致
export function renderAgentFile(f) {
  const val = (s) => String(s ?? "").replace(/\r?\n/g, " ").replace(/^["']+|["']+$/g, "").trim();
  const lines = ["---", `name: ${val(f.name)}`];
  if (f.description) lines.push(`description: ${val(f.description)}`);
  if (f.model) lines.push(`model: ${val(f.model)}`);
  if (f.thinking) lines.push(`thinking: ${val(f.thinking)}`);
  if (f.readonly) lines.push("readonly: true");
  lines.push(`enabled: ${f.enabled === false ? "false" : "true"}`);
  const tools = Array.isArray(f.tools) ? f.tools.filter(Boolean) : [];
  // readonly 时不写 tools:运行时对 readonly 锁回只读白名单,文件与运行时口径一致
  if (!f.readonly && tools.length) lines.push(`tools: ${tools.join(", ")}`);
  lines.push("---", "");
  const body = String(f.body ?? "").trim();
  return lines.join("\n") + (body ? `${body}\n` : "");
}

// 翻转 frontmatter 的 enabled:已有行改值,缺行插到块首;无 frontmatter 补一个只含 enabled 的块
export function setAgentEnabled(raw, next) {
  const v = next ? "true" : "false";
  const m = /^---\r?\n([\s\S]*?)\r?\n---/.exec(raw);
  if (!m) return `---\nenabled: ${v}\n---\n\n${raw}`;
  const re = /^([ \t]*enabled[ \t]*:)[ \t]*[^\r\n]*$/im;
  const fm = re.test(m[1]) ? m[1].replace(re, (_, k) => `${k} ${v}`) : `enabled: ${v}\n${m[1]}`;
  return `${raw.slice(0, m.index)}---\n${fm}\n---${raw.slice(m.index + m[0].length)}`;
}

export function createAgentDefs({ defaultCwd, gSend = () => {} } = {}) {
  // 全量 payload:parseAgentMeta 字段平铺 + scope/path/shadowed;含禁用与被遮蔽(管理页要看得全);
  // userDir 给客户端拼 AI 创建提示词里的目标目录(客户端不自己猜家目录)
  function payload(cwd) {
    const agentDir = getAgentDir();
    const agents = listAgentDefs(cwd, agentDir).map((a) => ({
      name: a.name,
      description: a.description,
      scope: a.origin, // user | project
      path: a.source,
      tools: a.tools,
      model: a.model,
      thinking: a.thinking,
      enabled: a.enabled,
      readonly: a.readonly,
      shadowed: a.shadowed,
      body: a.body,
    }));
    return { agents, trusted: isProjectTrusted(cwd, agentDir), cwd, userDir: path.join(getAgentDir(), "agents") };
  }

  function dirFor(scope, cwd) {
    return scope === "project" ? path.join(cwd, ".pi", "agents") : path.join(getAgentDir(), "agents");
  }

  // toggle/delete 的 path 必须落在两个 agents 目录内,否则 400(防借管理接口动任意文件)
  function checkPath(cwd, p) {
    if (!p || !path.isAbsolute(String(p))) return { code: 400, error: "path 必须是 agents 目录内的绝对路径" };
    const real = safeReal(String(p));
    const roots = [path.join(getAgentDir(), "agents"), path.join(cwd, ".pi", "agents")].map(safeReal);
    if (!roots.some((r) => real === r || real.startsWith(r + path.sep)))
      return { code: 400, error: "只能操作 agents 目录内的文件" };
    if (!real.endsWith(".md")) return { code: 400, error: "只能操作 .md 文件" };
    return null;
  }

  function upsert(cwd, b = {}) {
    const scope = b.scope === "project" ? "project" : "user";
    const name = String(b.name ?? "").trim();
    const description = String(b.description ?? "").replace(/\r?\n/g, " ").trim();
    if (!NAME_RE.test(name)) return { code: 400, error: "名称只能用小写字母、数字、-、_,字母或数字开头,最长 32 字符" };
    if (!description) return { code: 400, error: "描述不能为空" };
    if (description.length > 500) return { code: 400, error: "描述过长(≤500 字)" };
    if (scope === "project" && !isProjectTrusted(cwd, getAgentDir()))
      return { code: 400, error: "项目未被信任:先信任本项目,再建项目级子代理" };
    const readonly = !!b.readonly;
    if (b.tools != null && !Array.isArray(b.tools)) return { code: 400, error: "tools 必须是数组" };
    let tools = Array.isArray(b.tools) ? b.tools.map((t) => String(t).trim()).filter(Boolean) : [];
    if (tools.some((t) => !/^[a-z_][a-z0-9_-]*$/i.test(t))) return { code: 400, error: "工具名不合法" };
    if (readonly) tools = []; // readonly 由运行时锁回只读白名单,文件不写 tools
    const body = String(b.body ?? "");
    if (body.length > 64 * 1024) return { code: 400, error: "正文过长(≤64KB)" };
    const file = path.join(dirFor(scope, cwd), `${name}.md`);
    if (fs.existsSync(file) && b.overwrite !== true) return { code: 409, error: `${name} 已存在:覆盖需带 overwrite` };
    try {
      fs.mkdirSync(path.dirname(file), { recursive: true });
      const tmp = `${file}.tmp-${localStamp()}`;
      fs.writeFileSync(tmp, renderAgentFile({
        name, description, tools, readonly, body,
        model: String(b.model ?? "").trim(),
        thinking: String(b.thinking ?? "").trim(),
        enabled: b.enabled !== false,
      }));
      fs.renameSync(tmp, file);
    } catch (e) {
      return { code: 500, error: `写入失败:${e?.message ?? e}` };
    }
    resetAgentCache();
    gSend({ t: "agents_changed", cwd });
    return { ok: true, ...(payload(cwd)) };
  }

  function toggle(cwd, b = {}) {
    const p = String(b.path ?? "");
    const guard = checkPath(cwd, p);
    if (guard) return guard;
    let raw;
    try {
      raw = fs.readFileSync(p, "utf8");
    } catch {
      return { code: 404, error: "文件不存在" };
    }
    const next = !parseAgentMeta(raw, p).enabled;
    try {
      const tmp = `${p}.tmp-${localStamp()}`;
      fs.writeFileSync(tmp, setAgentEnabled(raw, next));
      fs.renameSync(tmp, p);
    } catch (e) {
      return { code: 500, error: `写入失败:${e?.message ?? e}` };
    }
    resetAgentCache();
    gSend({ t: "agents_changed", cwd });
    return { ok: true, enabled: next, ...(payload(cwd)) };
  }

  function remove(cwd, p) {
    const guard = checkPath(cwd, p);
    if (guard) return guard;
    let trash;
    try {
      trash = moveToTrash(String(p), path.join(getAgentDir(), "agents-trash"));
    } catch (e) {
      return { code: 500, error: `删除失败:${e?.message ?? e}` };
    }
    resetAgentCache();
    gSend({ t: "agents_changed", cwd });
    return { ok: true, trash, ...(payload(cwd)) };
  }

  const handle = async function handleAgentsApi(req, res, url) {
    if (!url.pathname.startsWith("/api/agent")) return false;
    const cwd = url.searchParams.get("cwd") || defaultCwd;
    if (url.pathname === "/api/agents" && req.method === "GET") {
      send(res, 200, payload(cwd)); // 无缓存:管理页每次打开都要看到磁盘最新状态
      return true;
    }
    if (url.pathname === "/api/agent" && req.method === "POST") {
      const r = upsert(cwd, await readBody(req));
      send(res, r.code ?? 200, r);
      return true;
    }
    if (url.pathname === "/api/agent/toggle" && req.method === "POST") {
      const r = toggle(cwd, await readBody(req));
      send(res, r.code ?? 200, r);
      return true;
    }
    if (url.pathname === "/api/agent" && req.method === "DELETE") {
      const r = remove(cwd, url.searchParams.get("path") ?? "");
      send(res, r.code ?? 200, r);
      return true;
    }
    return false;
  };

  // /api/overview 摘要取数器:count 含禁用与被遮蔽,enabled 是运行时真正可用的数目;失败返回 null(客户端隐藏计数)
  handle.overview = async (cwd) => {
    try {
      const all = listAgentDefs(cwd, getAgentDir());
      return { count: all.length, enabled: all.filter((a) => a.enabled && !a.shadowed).length };
    } catch {
      return null;
    }
  };
  return handle;
}
