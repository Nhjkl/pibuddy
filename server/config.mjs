// config.mjs — 环境变量 → 运行配置(全服务唯一读 process.env 的地方;测试可注入 env)
import os from "node:os";
import path from "node:path";

export function loadConfig(env = process.env) {
  return {
    host: env.PIBUDDY_HOST || "0.0.0.0",
    port: Number(env.PIBUDDY_PORT || 8788),
    // 空串 → 入口随机生成并在启动日志提示(仅打印一次;要固定就设 PIBUDDY_TOKEN)
    token: env.PIBUDDY_TOKEN || "",
    defaultCwd: env.PIBUDDY_HOME || env.HOME,
    // 临时会话工作目录(与客户端 ChatController.tempCwd 同值):/tmp 下独占一层,不和系统临时目录杂项混放
    tempCwd: path.join(os.tmpdir(), "pibuddy-scratch"),
    idleTtlMs: 30 * 60_000, // live 会话 TTL 回收阈值:30 分钟未用且不在跑、无待答决策 → dispose 断流
    sweepIntervalMs: 5 * 60_000,
    // 快捷按钮总开关:设 1/true 时 /api/scripts/run 一律 403(克隆陌生仓库时的保险闸;改 env 需重启服务)
    disableScripts: ["1", "true"].includes((env.PIBUDDY_DISABLE_SCRIPTS || "").toLowerCase()),
  };
}
