// worktrees.mjs — git worktree 工作区:对指定 repo 创建/列表/移除 pibuddy 自管 worktree
// 约束:repo 入参一律先归一到 toplevel(从任何子目录问同一 repo 得同一份集合);
// worktree 存 <top父>/<top名>-wt/<name>/(repo 外同级,主 checkout 的 git status 看不到它);
// 分支 pibuddy/<name>,移除时分支一律保留;git 全部走 execFile,零 npm 依赖。
// 占用检查优先于一切:worktree 内有活会话(getLive)或进行中 worker(occupied)时
// remove 一律 409,force 只放宽 dirty 检查;信任只继承不放大:仅当源 top 已信才 trustProject。
import path from "node:path";
import fs from "node:fs";
import crypto from "node:crypto";
import { execFile } from "node:child_process";
import { getAgentDir } from "@earendil-works/pi-coding-agent";
import { send, readBody } from "./http.mjs";
import { isProjectTrusted, trustProject } from "./trust.mjs";

const BRANCH_PREFIX = "pibuddy/";
// include 复制表:创建后把源 top 里存在的新 worktree 也补一份(未跟踪也复制);
// 阶段 1 固定默认表,配置化是阶段 2 的事
const INCLUDE_FILES = [".env", ".env.local", ".env.development", ".env.production", ".env.test"];

export function slugify(s) {
  const slug = String(s ?? "")
    .toLowerCase() // 先转小写再过滤,中英混排任务名("Fix-Login")不会丢掉大写词
    .split("")
    .filter((c) => /[a-z0-9\-_]/.test(c))
    .join("")
    .slice(0, 24);
  return slug || "wt";
}

const git = (cwd, ...args) =>
  new Promise((resolve, reject) => {
    execFile("git", args, { cwd }, (e, stdout, stderr) => {
      if (e) {
        e.stdout = String(stdout);
        e.stderr = String(stderr);
        reject(e);
      } else resolve(String(stdout));
    });
  });

// repo 入参归一:非绝对路径/非 git 工作树 → status 400;返回 toplevel 绝对路径
async function resolveTop(repo) {
  if (typeof repo !== "string" || !path.isAbsolute(repo)) {
    const err = new Error("repo must be absolute path");
    err.status = 400;
    throw err;
  }
  try {
    return (await git(repo, "rev-parse", "--show-toplevel")).trim();
  } catch (e) {
    const err = new Error(`not a git work tree: ${repo}${e.stderr ? ` (${e.stderr.trim()})` : ""}`);
    err.status = 400;
    throw err;
  }
}

const wtRootOf = (top) => path.join(path.dirname(top), path.basename(top) + "-wt");
const wtPathOf = (top, name) => path.join(wtRootOf(top), name);

// porcelain 解析:worktree <path> 开新条目,branch <ref>/detached 修饰当前条目(git ≥2.20)
function parseWorktreeList(out) {
  const items = [];
  let cur = null;
  for (const line of out.split("\n")) {
    if (line.startsWith("worktree ")) {
      cur = { path: line.slice("worktree ".length), branch: null };
      items.push(cur);
    } else if (cur && line.startsWith("branch ")) {
      cur.branch = line.slice("branch ".length).replace(/^refs\/heads\//, "");
    } else if (cur && line === "detached") {
      cur.branch = null;
    }
  }
  return items;
}

async function isDirty(wtPath) {
  try {
    return (await git(wtPath, "status", "--porcelain")).length > 0;
  } catch {
    return false; // 目录已损坏/被外部删除:按 clean 对待,交给 worktree remove 自行报错
  }
}

// 占用:live 表里任一会话 cwd 落在 wtPath(或其子路径)下即命中(realpath 归一,
// 软链路径也能对上);occupied 回调由装配方注入 subagent 运行注册表的判定
async function isOccupied(wtPath, getLive, occupied) {
  if (occupied?.(wtPath)) return true;
  let real;
  try {
    real = await fs.promises.realpath(wtPath);
  } catch {
    return false;
  }
  for (const e of getLive().values()) {
    if (typeof e?.cwd !== "string" || !e.cwd) continue;
    const realCwd = await fs.promises.realpath(e.cwd).catch(() => null);
    if (realCwd && (realCwd === real || realCwd.startsWith(real + path.sep))) return true;
  }
  return false;
}

export function createWorktrees({ getLive = () => new Map(), occupied = () => false } = {}) {
  // include 复制:普通文件才复制(软链跳过防指错目标,目录跳过防递归覆盖);
  // COPYFILE_EXCL:目标已存在则跳过
  async function copyIncludes(top, wtPath) {
    for (const f of INCLUDE_FILES) {
      const src = path.join(top, f);
      let st;
      try {
        st = await fs.promises.lstat(src);
      } catch {
        continue; // 不存在就不复制
      }
      if (!st.isFile() || st.isSymbolicLink()) continue;
      await fs.promises
        .copyFile(src, path.join(wtPath, f), fs.constants.COPYFILE_EXCL)
        .catch(() => {}); // 病态情况(权限等)不挡创建
    }
  }

  async function create({ repo, name } = {}) {
    const top = await resolveTop(repo);
    const slug = typeof name === "string" && name ? slugify(name) : slugify("wt");
    const finalName =
      typeof name === "string" && name ? slug : `${slug}-${crypto.randomBytes(2).toString("hex")}`;
    const wtPath = wtPathOf(top, finalName);
    if (fs.existsSync(wtPath)) {
      const err = new Error(`worktree already exists: ${wtPath}`);
      err.status = 409;
      throw err;
    }
    await fs.promises.mkdir(wtRootOf(top), { recursive: true });
    try {
      // --no-track:分支基于 toplevel HEAD,不跟随远程跟踪配置(Orca 教训)
      await git(top, "worktree", "add", "--no-track", "-b", BRANCH_PREFIX + finalName, wtPath);
    } catch (e) {
      // 失败回滚:清半建目录,不留僵尸登记
      await git(top, "worktree", "prune").catch(() => {});
      await fs.promises.rm(wtPath, { recursive: true, force: true }).catch(() => {});
      const err = new Error(`git worktree add failed: ${e.stderr?.trim() || e.message}`);
      err.status = /already exists/i.test(e.stderr || "") ? 409 : 500;
      throw err;
    }
    await copyIncludes(top, wtPath);
    // 信任继承:仅当源 top 已信(或无需信)才信任新 worktree,绝不放大
    const agentDir = getAgentDir();
    if (isProjectTrusted(top, agentDir)) trustProject(wtPath, agentDir);
    // rel:入参目录相对 toplevel 的路径(入参即 top 时为空串);realpath 归一软链,
    // 保证与 top 同前缀可比较
    let rel = "";
    try {
      rel = path.relative(top, await fs.promises.realpath(path.resolve(repo)));
    } catch {
      rel = path.relative(top, path.resolve(repo));
    }
    return { name: finalName, path: wtPath, branch: BRANCH_PREFIX + finalName, top, rel };
  }

  async function list(repo) {
    const top = await resolveTop(repo);
    const root = wtRootOf(top);
    const items = parseWorktreeList(await git(top, "worktree", "list", "--porcelain"))
      // 只列 pibuddy 自管目录下的条目:外部手工 worktree 不列出也不管理
      .filter((w) => w.path.startsWith(root + path.sep));
    for (const w of items) {
      w.name = path.basename(w.path);
      w.dirty = await isDirty(w.path);
    }
    return items.map(({ name, path: p, branch, dirty }) => ({ name, path: p, branch, dirty }));
  }

  async function remove(repo, name, force = false) {
    const top = await resolveTop(repo);
    if (typeof name !== "string" || !name) {
      const err = new Error("name required");
      err.status = 400;
      throw err;
    }
    const wtPath = wtPathOf(top, name);
    // 包含性断言(先于占用检查):name 被原样 join,可携带 ../ 把解析结果逃出 -wt 根,
    // 误把外部手工 worktree 甚至任意目录当移除目标;resolve 归一后必须落在 -wt 根内
    const root = wtRootOf(top);
    const r = path.resolve(wtPath);
    if (r !== root && !r.startsWith(root + path.sep)) {
      const err = new Error(`worktree not found: ${wtPath}`);
      err.status = 404;
      throw err;
    }
    // 占用检查优先于一切:活会话/进行中 worker 脚下绝不抽目录,force 不豁免
    if (await isOccupied(wtPath, getLive, occupied)) {
      const err = new Error(`worktree occupied by a live session: ${wtPath}`);
      err.status = 409;
      throw err;
    }
    if (!fs.existsSync(wtPath)) {
      const err = new Error(`worktree not found: ${wtPath}`);
      err.status = 404;
      throw err;
    }
    let dirtyCount = 0;
    try {
      dirtyCount = (await git(wtPath, "status", "--porcelain")).split("\n").filter(Boolean).length;
    } catch {
      dirtyCount = 0;
    }
    if (dirtyCount > 0 && !force) {
      const err = new Error(`worktree dirty (${dirtyCount} entries), retry with force`);
      err.status = 409;
      err.dirty = dirtyCount;
      throw err;
    }
    await git(top, "worktree", "remove", ...(force ? ["--force"] : []), wtPath);
    await git(top, "worktree", "prune").catch(() => {});
    // 分支 pibuddy/<name> 一律保留:提交是劳动成果,由用户自行 git branch -d
    return { ok: true };
  }

  async function handle(req, res, url) {
    if (url.pathname === "/api/worktrees" && req.method === "GET") {
      try {
        send(res, 200, { worktrees: await list(url.searchParams.get("repo") || "") });
      } catch (e) {
        send(res, e.status || 500, { error: e.message });
      }
      return true;
    }
    if (url.pathname === "/api/worktrees" && req.method === "POST") {
      const body = await readBody(req);
      try {
        send(res, 200, await create(body));
      } catch (e) {
        send(res, e.status || 500, { error: e.message });
      }
      return true;
    }
    if (url.pathname === "/api/worktrees/remove" && req.method === "POST") {
      const body = await readBody(req);
      try {
        send(res, 200, await remove(body.repo, body.name, body.force === true));
      } catch (e) {
        send(res, e.status || 500, { error: e.message, dirty: e.dirty });
      }
      return true;
    }
    return false;
  }

  return { handle, create, list, remove };
}
