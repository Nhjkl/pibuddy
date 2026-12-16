// agent_defs.mjs — /api/agents:子代理定义的管理(列表 / 新建覆盖 / 启停 / 删除)
// 定义就是 agents/*.md 纯文件:列表 = listAgentDefs 全量(含禁用与被遮蔽);与运行时(subagents.mjs)
// 同一份解析。写后 resetAgentCache() 即对 subagent 工具的名册生效(它每次调用现查),活会话无需 reload;
// 同时广播 agents_changed(客户端管理页可据此重拉,当前客户端用响应刷新,不依赖到达时序)。
// 启停 = 原子改 frontmatter 的 enabled;删除 = 移进 ~/.pi/agent/agents-trash(可手动恢复)。
import fs from "node:fs";
import path from "node:path";
import { createAgentSession, SessionManager, getAgentDir } from "@earendil-works/pi-coding-agent";
import { send, readBody } from "./http.mjs";
import { safeReal, localStamp, moveToTrash } from "./fsutil.mjs";
import { isProjectTrusted } from "./trust.mjs";
import { makeResourceEnv } from "./resource_env.mjs";
import { extractText } from "./messages.mjs";
import { parseAgentMeta, listAgentDefs, resetAgentCache } from "./subagents.mjs";

const NAME_RE = /^[a-z0-9][a-z0-9_-]{0,31}$/;

// 生成器可用工具全集(与客户端创建页/编辑页的工具口径一致);readonly 由运行时锁白名单
const GEN_TOOLS = ["read", "grep", "find", "ls", "bash", "write", "edit"];

// 从模型回复里抠出 JSON 对象。先剥 <think> 推理块(思考里常带示例花括号,会污染贪心匹配)
// 与 markdown 围栏;优先整段首个 { 到末个 } 尝试解析,不行再退而求其次找能解析的小块
function tryParse(s) {
  try {
    return JSON.parse(s);
  } catch {
    return null;
  }
}

export function extractJson(text) {
  const t = String(text ?? "")
    .replace(/<think\b[^>]*>[\s\S]*?<\/think\s*>/gi, " ")
    .replace(/```(?:json)?/gi, "\n");
  const first = t.indexOf("{");
  const last = t.lastIndexOf("}");
  if (first < 0 || last <= first) return null;
  const whole = tryParse(t.slice(first, last + 1));
  if (whole) return whole;
  for (const m of t.matchAll(/\{[^{}]*\}/g)) {
    const r = tryParse(m[0]);
    if (r && typeof r === "object") return r;
  }
  return null;
}

// 一次性零工具小会话(naming.mjs 同范式)让模型产出子代理定义 JSON;90s 超时;返回解析后的对象或 null
async function llmGenerate(cwd, { prompt, model, getModelRuntime }) {
  let out = "";
  let tmp = null;
  try {
    const tmpSm = SessionManager.inMemory(cwd);
    // noExtensions:扩展的 before_provider_request 钩子在 session_start 前未初始化,带扩展会换掉请求体导致 400
    const { resourceLoader: loader } = makeResourceEnv(cwd, { noExtensions: true });
    await loader.reload();
    tmp = (await createAgentSession({
      cwd,
      modelRuntime: getModelRuntime() || undefined,
      sessionManager: tmpSm,
      noTools: "all",
      resourceLoader: loader,
    })).session;
    if (model) await tmp.setModel(model);
    tmp.subscribe((ev) => {
      if (ev.type === "message_end" && ev.message?.role === "assistant") out += extractText(ev.message.content ?? "");
    });
    await Promise.race([
      tmp.prompt(
        `你在为一个 AI 编程助手生成「子代理」定义。子代理是被主代理通过 task 工具委派的独立小代理,有自己的工具、模型与系统提示。\n` +
        `根据用户描述产出定义。只输出一个 JSON 对象:不要 markdown 代码围栏、不要解释、JSON 外不得有任何字符。字段:\n` +
        `- name: 标识名,小写字母/数字/-/_,字母或数字开头,不超过 32 字符,体现职责\n` +
        `- description: 一句话说明它擅长什么、什么时候该委派给它(第三人称,不超过 500 字),供主代理判断何时使用\n` +
        `- tools: 可用工具名数组,只能从 ${GEN_TOOLS.join(",")} 里选;纯调研/审查类给只读组合(read,grep,find,ls)\n` +
        `- readonly: 布尔。纯调研/审查/规划类 true;需要写文件或执行命令产生副作用的 false\n` +
        `- body: 系统提示(Markdown,中文),写清职责边界、工作方法、输出要求,500-2000 字\n\n` +
        `<用户描述>\n${prompt}\n</用户描述>`,
      ),
      new Promise((_, rej) => setTimeout(() => rej(new Error("generate timeout")), 90000)),
    ]);
  } finally {
    if (tmp) tmp.dispose()?.catch(() => {}); // dispose() 可能返回 undefined,不能直接链
  }
  const r = extractJson(out);
  if (!r) console.error(`[agent-generate] 模型输出无法解析为 JSON(共 ${out.length} 字):${out.slice(0, 300).replace(/\s+/g, " ")}`);
  return r;
}

// 生成的字段 → 可落盘的规范化值(与 upsert 同规;name 冲突加 -2/-3 后缀)
export function sanitizeGenerated(b, exists) {
  const slug =
    String(b.name ?? "")
      .toLowerCase()
      .replace(/[^a-z0-9_-]+/g, "-")
      .replace(/^[^a-z0-9]+/, "")
      .replace(/-+$/g, "")
      .slice(0, 32) || `agent-${localStamp()}`;
  let name = slug;
  for (let i = 2; exists(`${name}.md`) && i < 50; i++) name = `${slug}-${i}`;
  const readonly = b.readonly === true;
  let tools = Array.isArray(b.tools)
    ? b.tools.map((t) => String(t).trim()).filter((t) => GEN_TOOLS.includes(t))
    : [];
  if (readonly) tools = [];
  if (!readonly && !tools.length) tools = ["read", "grep", "find", "ls"]; // 模型没给工具:兜底只读组合
  return {
    name,
    description: String(b.description ?? "").replace(/\r?\n/g, " ").trim().slice(0, 500),
    tools,
    readonly,
    body: String(b.body ?? "").trim().slice(0, 64 * 1024),
    model: String(b.model ?? "").trim(),
    thinking: String(b.thinking ?? "").trim(),
  };
}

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

export function createAgentDefs({ defaultCwd, gSend = () => {}, getModelRuntime = () => null, generateDefinition } = {}) {
  // 全量 payload:parseAgentMeta 字段平铺 + scope/path/shadowed;含禁用与被遮蔽(管理页要看得全)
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
    return { agents, trusted: isProjectTrusted(cwd, agentDir), cwd };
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

  // 极简创建:一句话描述 + 可选 model/thinking,其余字段由一次性零工具小会话生成 JSON,
  // sanitize 后直接落盘(名字冲突自动后缀);generateDefinition 仅供测试注入假生成器
  async function generate(cwd, b = {}) {
    const prompt = String(b.prompt ?? "").trim();
    if (!prompt) return { code: 400, error: "描述不能为空" };
    if (prompt.length > 2000) return { code: 400, error: "描述过长(≤2000 字)" };
    const scope = b.scope === "project" ? "project" : "user";
    if (scope === "project" && !isProjectTrusted(cwd, getAgentDir()))
      return { code: 400, error: "项目未被信任:先信任本项目,再建项目级子代理" };
    const genOpts = { prompt, model: String(b.model ?? "").trim(), getModelRuntime };
    let parsed;
    try {
      parsed = await (generateDefinition ?? llmGenerate)(cwd, genOpts);
    } catch (e) {
      return { code: 502, error: `生成失败:${e?.message ?? e}` };
    }
    if (!parsed || typeof parsed !== "object" || (!parsed.name && !parsed.description))
      return { code: 502, error: "模型没有返回有效的定义,请换个说法重试" };
    const dir = dirFor(scope, cwd);
    const g = sanitizeGenerated(parsed, (f) => fs.existsSync(path.join(dir, f)));
    const file = path.join(dir, `${g.name}.md`);
    try {
      fs.mkdirSync(dir, { recursive: true });
      const tmp = `${file}.tmp-${localStamp()}`;
      fs.writeFileSync(tmp, renderAgentFile({ ...g, enabled: true }));
      fs.renameSync(tmp, file);
    } catch (e) {
      return { code: 500, error: `写入失败:${e?.message ?? e}` };
    }
    resetAgentCache();
    gSend({ t: "agents_changed", cwd });
    return { ok: true, name: g.name, ...(payload(cwd)) };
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
    if (url.pathname === "/api/agent/generate" && req.method === "POST") {
      const r = await generate(cwd, await readBody(req));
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
