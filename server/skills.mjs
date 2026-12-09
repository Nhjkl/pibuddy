// skills.mjs — /api/skills:输入框技能联想
// 与真实会话同源(DefaultResourceLoader 全量)优先,cwd 级 TTL 缓存 + 在途去重;
// 失败退回旧的两目录纯文件扫描——联想是锦上添花,不能挂。prompt() 内部默认展开 /skill:name。
import path from "node:path";
import { DefaultResourceLoader, getAgentDir, loadSkillsFromDir } from "@earendil-works/pi-coding-agent";
import { send } from "./http.mjs";
import { createInflight } from "./concurrency.mjs";

const SKILL_TTL = 60_000;

// 两种来源字段略异:loader 给 sourceInfo.scope,纯扫描给 source;客户端徽标只认 project/global
const toClient = (s) => ({
  name: s.name,
  description: s.description,
  source: (s.sourceInfo?.scope ?? s.source) === "project" ? "project" : "global",
  path: s.filePath,
  disableModelInvocation: !!s.disableModelInvocation,
});

// 返回 handle(req, res, url):命中 /api/skills 回包并返回 true。缓存与在途表按实例持有(可测、可多实例)
export function createSkills({ defaultCwd }) {
  const cache = new Map(); // cwd -> { at, skills }
  const inflight = createInflight(); // 同 cwd 并发请求只扫一次

  async function listSkillsFull(cwd) {
    const hit = cache.get(cwd);
    if (hit && Date.now() - hit.at < SKILL_TTL) return hit.skills;
    try {
      const skills = await inflight.run(cwd, async () => {
        const loader = new DefaultResourceLoader({
          cwd,
          agentDir: getAgentDir(),
          // 不加载扩展/模板/主题/上下文文件:都进不了 skill 列表,白费工夫
          noExtensions: true,
          noPromptTemplates: true,
          noThemes: true,
          noContextFiles: true,
        });
        await loader.reload();
        return loader.getSkills().skills.map(toClient);
      });
      cache.set(cwd, { at: Date.now(), skills });
      return skills;
    } catch {
      return null; // 调用方退回纯文件扫描
    }
  }

  return async function handleSkillsApi(req, res, url) {
    if (url.pathname !== "/api/skills" || req.method !== "GET") return false;
    // 纯扫 ~/.pi/agent/skills + 项目 .pi/skills 会漏掉 ~/.agents/skills、祖先目录 .agents/skills、package 自带 skill 等。
    // 不传 extensionFactories(MCP/codemode/tool_search 只贡献工具不贡献 skill),cwd 级 TTL 缓存避免每请求重扫;
    const cwd = url.searchParams.get("cwd") || defaultCwd;
    let skills = await listSkillsFull(cwd);
    if (!skills) {
      const scan = (dir, source) => {
        try {
          return loadSkillsFromDir({ dir, source }).skills;
        } catch {
          return []; // 目录不存在/不可读即空,不报错
        }
      };
      const all = [...scan(path.join(getAgentDir(), "skills"), "global"), ...scan(path.join(cwd, ".pi", "skills"), "project")];
      skills = [...new Map(all.map((s) => [s.name, s])).values()].map(toClient);
    }
    send(res, 200, { skills });
    return true;
  };
}
