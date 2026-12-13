// resource_env.mjs — SettingsManager / DefaultResourceLoader 的统一构造。
// 全服务端各处构造(会话打开、自动命名、技能解析、扩展列表、包管理)共享同一信任口径:
// trust.json 的显式决定优先(含「拒绝」),没记过看项目里有没有需信任的资源——与终端 pi 一致。
// 集中在一处是为了「未信任项目不加载 .pi 配置」这条规则只写一遍,别处调口径不会漏。
import { DefaultResourceLoader, SettingsManager, getAgentDir } from "@earendil-works/pi-coding-agent";
import { isProjectTrusted } from "./trust.mjs";

// trusted 省略 = 按当前信任态探测;显式 false = 强制不信任(全局视角 resolveAll 用,不是走默认)
export function makeSettings(cwd, { trusted } = {}) {
  return SettingsManager.create(cwd, getAgentDir(), { projectTrusted: trusted ?? isProjectTrusted(cwd, getAgentDir()) });
}

// 会话/命名/扩展共用的 loader;loaderOpts 透传 SDK 选项(noExtensions、noPromptTemplates、
// noThemes、noContextFiles、extensionFactories)。何时 reload 由调用方决定。
export function makeResourceEnv(cwd, loaderOpts = {}) {
  const settingsManager = makeSettings(cwd);
  return {
    settingsManager,
    resourceLoader: new DefaultResourceLoader({ cwd, agentDir: getAgentDir(), settingsManager, ...loaderOpts }),
  };
}
