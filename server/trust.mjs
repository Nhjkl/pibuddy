// 项目信任:与 Pi TUI 同一口径——trust.json 里的显式决定(含"拒绝")优先;没记过就只看目录里有没有
// 需要信任的资源(.pi/settings.json、.pi/mcp.json 等,或 cwd 及祖先的 .agents/skills)。
// SDK 的 SettingsManager.create 默认 projectTrusted=true,照默认走等于 PiBuddy 把所有项目都当已信任:
// 项目里的 packages/扩展/MCP 配置不经确认就加载,与终端里的 pi 不一致。
import { hasTrustRequiringProjectResources, ProjectTrustStore } from "@earendil-works/pi-coding-agent";

/** 这个 cwd 当前算不算已信任(只读,不写 trust.json) */
export function isProjectTrusted(cwd, agentDir) {
  const decided = new ProjectTrustStore(agentDir).get(cwd); // true | false | null(没记过)
  return decided ?? !hasTrustRequiringProjectResources(cwd);
}

/** 记下信任(写 ~/.pi/agent/trust.json,与 TUI 共用同一份) */
export function trustProject(cwd, agentDir) {
  new ProjectTrustStore(agentDir).set(cwd, true);
}
