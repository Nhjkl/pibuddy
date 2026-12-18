// extensions.mjs — /api/extensions:设置页插件(扩展)列表
// 与真实会话同源(DefaultResourceLoader 加载后枚举,会执行扩展代码)优先,cwd 级 TTL 缓存 + 在途去重;
// loader 失败退回 ~/.pi/agent/extensions + <cwd>/.pi/extensions 纯文件扫描(只找路径不执行代码)。
// 展示是锦上添花,不能挂——与 skills.mjs 同一套兜底结构。
import fs from "node:fs";
import path from "node:path";
import { getAgentDir } from "@earendil-works/pi-coding-agent";
import { send } from "./http.mjs";
import { createTtlCache } from "./concurrency.mjs";
import { makeResourceEnv } from "./resource_env.mjs";

const EXT_TTL = 60_000;

// 路径 → 展示名:文件名去 .ts/.js;SDK 自动发现的入口常叫 index.*,取父目录名
function displayNameFromPath(p) {
  const base = path.basename(p).replace(/\.(ts|js)$/, "");
  if (base !== "index") return base;
  return path.basename(path.dirname(p)) || base;
}

// 展示名:包来源(origin=package)优先用包名(sourceInfo.source 去 npm: 前缀),其余按路径
function displayName(e) {
  const si = e.sourceInfo;
  if (si?.origin === "package" && si.source) return si.source.replace(/^npm:/, "");
  return displayNameFromPath(e.resolvedPath ?? e.path);
}

// 两种 scope:sourceInfo.scope 是 user/project/temporary,客户端徽标只认 project/global
const toClient = (e) => ({
  name: displayName(e),
  scope: e.sourceInfo?.scope === "project" ? "project" : "global",
  path: e.path,
  tools: [...(e.tools?.keys() ?? [])],
  commands: [...(e.commands?.keys() ?? [])],
});

// —— 兜底扫描:发现规则对齐 SDK collectAutoExtensionEntries(一层深):
// 顶层 *.ts/*.js;子目录 package.json 的 pi.extensions(字符串数组)→ index.ts → index.js;
// 跳过点开头目录与 node_modules
function resolveEntryDir(dir) {
  try {
    const manifest = JSON.parse(fs.readFileSync(path.join(dir, "package.json"), "utf8"));
    const list = manifest?.pi?.extensions;
    if (Array.isArray(list) && list.length) {
      const hits = list.map((p) => path.resolve(dir, p)).filter((p) => fs.existsSync(p));
      if (hits.length) return hits;
    }
  } catch {
    // 无 manifest 或损坏:退回 index.ts/js 约定入口
  }
  for (const f of ["index.ts", "index.js"]) {
    const p = path.join(dir, f);
    if (fs.existsSync(p)) return [p];
  }
  return null;
}

export function scanExtensionsDir(dir, scope) {
  const root = resolveEntryDir(dir);
  if (root) {
    return root.map((p) => ({ name: displayNameFromPath(p), scope, path: p, tools: [], commands: [] }));
  }
  const out = [];
  let entries;
  try {
    entries = fs.readdirSync(dir, { withFileTypes: true });
  } catch {
    return out; // 目录不存在/不可读即空,不报错
  }
  for (const ent of entries) {
    if (ent.name.startsWith(".") || ent.name === "node_modules") continue;
    const full = path.join(dir, ent.name);
    if (ent.isFile() && /\.(ts|js)$/.test(ent.name)) {
      out.push({ name: ent.name.replace(/\.(ts|js)$/, ""), scope, path: full, tools: [], commands: [] });
    } else if (ent.isDirectory()) {
      const hits = resolveEntryDir(full);
      if (hits) out.push(...hits.map((p) => ({ name: displayNameFromPath(p), scope, path: p, tools: [], commands: [] })));
    }
  }
  return out;
}

// 返回 handle(req, res, url):命中 /api/extensions 回包并返回 true。缓存与在途表按实例持有(可测、可多实例)
export function createExtensions({ defaultCwd }) {
  const cache = createTtlCache(EXT_TTL); // 失败不落缓存:下次请求重试,成了才缓存 60s

  async function listExtensionsFull(cwd) {
    try {
      return await cache.get(cwd, async () => {
        // 扩展就是列表本体,必须加载;模板/主题/上下文文件进不了插件列表,白费工夫
        const { resourceLoader: loader } = makeResourceEnv(cwd, {
          noPromptTemplates: true,
          noThemes: true,
          noContextFiles: true,
        });
        await loader.reload();
        const r = loader.getExtensions();
        return {
          extensions: r.extensions.filter((e) => !e.hidden).map(toClient),
          errors: (r.errors ?? []).map((e) => ({ path: e.path, error: e.error })),
        };
      });
    } catch {
      return null; // 调用方退回纯文件扫描
    }
  }

  const handleExtensionsApi = async function handleExtensionsApi(req, res, url) {
    if (url.pathname !== "/api/extensions" || req.method !== "GET") return false;
    const cwd = url.searchParams.get("cwd") || defaultCwd;
    let ext = await listExtensionsFull(cwd);
    if (!ext) {
      const all = [
        ...scanExtensionsDir(path.join(getAgentDir(), "extensions"), "global"),
        ...scanExtensionsDir(path.join(cwd, ".pi", "extensions"), "project"),
      ];
      ext = { extensions: all, errors: [] };
    }
    send(res, 200, ext);
    return true;
  };
  handleExtensionsApi.clearCache = () => cache.clear();
  // /api/overview 摘要取数器:复用 listExtensionsFull 缓存
  handleExtensionsApi.overview = async (cwd) => {
    const r = await listExtensionsFull(cwd);
    return r ? { count: r.extensions.length, errors: r.errors.length } : null;
  };
  return handleExtensionsApi;
}
