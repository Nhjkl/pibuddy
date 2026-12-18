// fsutil.mjs — 跨域文件小工具:realpath 兜底、env 布尔、settings.json 路径与备份。
// 只收「两个以上域都要用」的助手(会话/技能/包/脚本/工作区),单域逻辑留在各自域文件;零 HTTP/SSE 依赖。
import fs from "node:fs";
import path from "node:path";
import { getAgentDir } from "@earendil-works/pi-coding-agent";

// realpath 失败退回字面 resolve:目录刚被删时仍能按字面路径继续匹配(会话 slug 匹配、路径去重键等)
export function safeReal(p) {
  try {
    return fs.realpathSync.native(p);
  } catch {
    return path.resolve(p);
  }
}

// realpath 且必须是目录,否则 null(脚本目录向上搜索用:非目录不算)
export function safeDir(p) {
  try {
    const r = fs.realpathSync(p);
    return fs.statSync(r).isDirectory() ? r : null;
  } catch {
    return null;
  }
}

// 指令值布尔(@long/@hidden 裸旗标 = 空串也算开):1/true/yes/on
export function truthy(v) {
  const s = String(v ?? "").trim();
  return s === "" || /^(1|true|yes|on)$/i.test(s);
}

const BACKUP_KEEP = 10; // settings.json.bak-<ts> 只留最近这么多份

// 改 settings 前留一份带时间戳的备份,同一文件只留最近 BACKUP_KEEP 份(skill 启停/包安装卸载共用)
export function backup(file) {
  if (!fs.existsSync(file)) return;
  const bak = `${file}.bak-${localStamp()}`;
  try {
    fs.copyFileSync(file, bak);
    const dir = path.dirname(file);
    const old = fs
      .readdirSync(dir)
      .filter((n) => n.startsWith(`${path.basename(file)}.bak-`))
      .sort()
      .slice(0, -BACKUP_KEEP);
    for (const n of old) fs.rmSync(path.join(dir, n), { force: true });
  } catch {
    // 备份/清理旧份是尽力而为:失败不阻断主写流程
  }
  return bak;
}

// 备份/回收站文件名里的时间戳:本地时间 YYYYMMDD-HHMMSS(与 ls -l 看到的一致,不用心算时区)
export function localStamp(d = new Date()) {
  const p = (n) => String(n).padStart(2, "0");
  return `${d.getFullYear()}${p(d.getMonth() + 1)}${p(d.getDate())}-${p(d.getHours())}${p(d.getMinutes())}${p(d.getSeconds())}`;
}

// 移进回收站:同文件系统 rename;跨盘(EXDEV)退回 cp+rm(skills / agents 两域共用)
export function moveToTrash(src, trashDir) {
  fs.mkdirSync(trashDir, { recursive: true });
  const dest = path.join(trashDir, `${path.basename(src)}-${localStamp()}`);
  try {
    fs.renameSync(src, dest);
  } catch (e) {
    if (e?.code !== "EXDEV") throw e;
    fs.cpSync(src, dest, { recursive: true });
    fs.rmSync(src, { recursive: true, force: true });
  }
  return dest;
}

// scope → settings.json 路径:project 写 <cwd>/.pi/settings.json,user 写全局(skill 启停与包安装同一份)
export const settingsFileFor = (cwd, scope) =>
  scope === "project" ? path.join(cwd, ".pi", "settings.json") : path.join(getAgentDir(), "settings.json");
