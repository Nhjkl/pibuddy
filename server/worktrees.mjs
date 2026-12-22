// worktrees.mjs — git worktree 工作区:对指定 repo 创建/列表/移除 pibuddy 自管 worktree
// 约束:repo 入参一律先归一到 toplevel(从任何子目录问同一 repo 得同一份集合);
// worktree 存 <top父>/<top名>-wt/<name>/(repo 外同级,主 checkout 的 git status 看不到它);
// 分支 pibuddy/<name>,移除时分支一律保留;git 全部走 execFile,零 npm 依赖。
// 占用检查优先于一切:worktree 内有活会话(getLive)或进行中 worker(occupied)时
// remove 一律 409,force 只放宽 dirty 检查;信任只继承不放大:仅当源 top 已信才 trustProject。
// merge 成果回主检出:预检(存在→wt clean→main clean→occupied)→ git merge,冲突
// 先 merge --abort 回滚再报冲突清单;分支与 worktree 目录一律保留(清理走 remove)。
// rename/自动定名:附着会话的工具绑定构造时 cwd,脚下目录不可移动 → 仅无占用无附着可改名;
// 空名建树得 wt-tmp-<4hex>(待定名),子代理全跑完由 maybeAutoRename 按首个任务定名;
// rename 成功后信任随树迁移(旧路径已信才写新路径,只继承不放大)。
// CoW 快路径:reflink 探测通过且 <top>-wt/.template(仓库 detached HEAD 的登记检出)与当前
// HEAD 一致时,--no-checkout 建树后 reflink 复制模板内容秒开;任一步失败清场回退普通路径
// (恒可用,无半态)。无 reflink(ext4/tmpfs):探测 false 整体禁用,不建模板零开销;
// 最后一棵自管树移除时清扫模板,点目录永不进 list。
import path from "node:path";
import fs from "node:fs";
import crypto from "node:crypto";
import { execFile } from "node:child_process";
import { getAgentDir } from "@earendil-works/pi-coding-agent";
import { send, readBody } from "./http.mjs";
import { isProjectTrusted, trustProject } from "./trust.mjs";

const BRANCH_PREFIX = "pibuddy/";
// 待定名前缀:空名建树用它标记「尚未定名」,子代理跑完后 maybeAutoRename 按首个任务改名
const TMP_PREFIX = "wt-tmp-";
// include 复制表:创建后把源 top 里存在的新 worktree 也补一份(未跟踪也复制);
// 阶段 1 固定默认表,配置化是阶段 2 的事
const INCLUDE_FILES = [".env", ".env.local", ".env.development", ".env.production", ".env.test"];
// CoW 模板目录:<root>/.template,仓库当前 HEAD 的 detached 检出(git worktree 登记);
// 点目录身份使它天然被 list() 排除
const TEMPLATE_NAME = ".template";
const templateDirOf = (root) => path.join(root, TEMPLATE_NAME);

export function slugify(s) {
  const slug = String(s ?? "")
    .toLowerCase() // 先转小写再过滤,中英混排任务名("Fix-Login")不会丢掉大写词
    .split("")
    .filter((c) => /[a-z0-9\-_]/.test(c))
    .join("")
    .slice(0, 24);
  return slug || "wt";
}

// 任务 slug(自动定名/rename newName 共用同一规则):trim → 空白折叠为 '-' → 取首个合法段
// /[\p{L}\p{N}][\p{L}\p{N}_-]{0,15}/u(CJK 可,≤16 字符);无可取(全符号/空)→ null。
// 结果不可能含 / 与 ..,故 rename 的 newName 走它即天然免疫穿越
export function taskSlug(s) {
  const t = String(s ?? "").trim().replace(/\s+/g, "-");
  const m = /[\p{L}\p{N}][\p{L}\p{N}_-]{0,15}/u.exec(t);
  return m ? m[0] : null;
}

const run = (cmd, cwd, args) =>
  new Promise((resolve, reject) => {
    execFile(cmd, args, { cwd }, (e, stdout, stderr) => {
      if (e) {
        e.stdout = String(stdout);
        e.stderr = String(stderr);
        reject(e);
      } else resolve(String(stdout));
    });
  });

const git = (cwd, ...args) => run("git", cwd, args);

// dir 的 HEAD sha;不可得(非 git/模板缺失损坏)→ null
async function headSha(dir) {
  try {
    return (await git(dir, "rev-parse", "HEAD")).trim();
  } catch {
    return null;
  }
}

// reflink 真探测:在 root 里写一对小文件跑 cp --reflink=always,内核/FS 任一环不支持
// 都非零退出 → false。ext4/tmpfs 判 false 后 CoW 整体禁用(不建模板、不走快路径)
async function realReflinkProbe(root) {
  const src = path.join(root, ".reflink-probe-a");
  const dst = path.join(root, ".reflink-probe-b");
  try {
    await fs.promises.mkdir(root, { recursive: true });
    await fs.promises.writeFile(src, "pibuddy reflink probe");
    await run("cp", root, ["--reflink=always", src, dst]);
    return true;
  } catch {
    return false;
  } finally {
    await fs.promises.rm(src, { force: true }).catch(() => {});
    await fs.promises.rm(dst, { force: true }).catch(() => {});
  }
}

// 构建/刷新模板到 sha(detached):缺失 → worktree add --detach;在场(过期/损坏)→
// checkout --force,连 checkout 都失败(目录损坏)就清掉整树重建。任何错误 console.warn
// 吞掉返回 null,绝不向上抛(fire-and-forget 契约:模板构建永不影响 create 返回)。
// 导出供测试直接驱动,不必真 sleep 等后台
export async function buildTemplate(top, root, sha) {
  const tpl = templateDirOf(root);
  try {
    await fs.promises.mkdir(root, { recursive: true });
    await git(top, "worktree", "prune").catch(() => {}); // 先清僵尸登记再动模板
    if (fs.existsSync(tpl)) {
      try {
        await git(tpl, "checkout", "--force", sha);
      } catch {
        await fs.promises.rm(tpl, { recursive: true, force: true }).catch(() => {});
        await git(top, "worktree", "prune").catch(() => {});
        await git(top, "worktree", "add", "--detach", tpl, sha);
      }
    } else {
      await git(top, "worktree", "add", "--detach", tpl, sha);
    }
    return tpl;
  } catch (e) {
    console.warn("worktree 模板构建失败(忽略):", e?.stderr?.trim() || e?.message || String(e));
    return null;
  }
}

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

// 已登记 worktree 的绝对路径集合(path.resolve 归一,与 merge/rename 的登记比对同口径)。
// 导出供测试直测;git 不可得(repo 非 git 等)返回空集,调用方按「未登记」语义走原路。
// 用途:并发同名 create 的清场竞态——败者 catch 里若 wtPath 已被胜者登记,rm 会误删
// 胜者刚登记的树,必须跳过
export async function registeredPaths(top) {
  try {
    return new Set(
      parseWorktreeList(await git(top, "worktree", "list", "--porcelain")).map((w) => path.resolve(w.path)),
    );
  } catch {
    return new Set();
  }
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

export function createWorktrees({
  getLive = () => new Map(),
  occupied = () => false,
  occupiedSession = null, // cwd(含子路径)下有在跑 prompt 的活会话时为真;哨兵同源口径,由装配方注入
  reflinkProbe = realReflinkProbe, // 注入点:测试用假探测;默认真探测,结果按 root 缓存
  // async () => Map<cwd,{count,running}>:worktree 会话计数,与工作区派生同源(装配方注入);
  // 缺省 null(独立装配/测试未注入)→ list 条目计数一律 0
  sessionStats = null,
  // () => void(可 async):remove/rename 落盘成功后作废工作区派生缓存(装配方注入
  // wsStore.invalidate),否则 30s TTL 内已删/已改名路径的派生行残影;
  // 缺省 null(独立装配/测试未注入)→ 不作废
  invalidateWs = null,
} = {}) {
  const reflinkOk = new Map(); // wtRoot → boolean(一个根只探一次)
  let tplJob = null; // 最近一次后台模板构建 promise(仅供测试 await;生产无人等)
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

  // CoW 快路径建树(前置:探测通过、模板 HEAD==当前 HEAD、分支无遗留占用):
  // --no-checkout 建分支(不落文件)→ 存 .git 指针 → reflink 复制模板全部内容 →
  // 还原 .git 指针(cp 会拿模板的覆盖)→ read-tree 从 HEAD 装 index(--no-checkout
  // 不写 index;read-tree 只动 index 不动文件)→ update-index --refresh(内容比对回填
  // stat,不改文件)→ copyIncludes(以主检出为准,防模板 env 陈旧)。任一步失败:
  // rm -rf + prune + 删本路径刚建的分支,返回 false 交调用方走普通路径,绝无半态
  async function fastPathCreate(top, wtPath, tpl, finalName) {
    const branch = BRANCH_PREFIX + finalName;
    let treeAdded = false;
    try {
      await git(top, "worktree", "add", "--no-checkout", "--no-track", "-b", branch, wtPath);
      treeAdded = true;
      const dotGitPath = path.join(wtPath, ".git");
      const dotGit = await fs.promises.readFile(dotGitPath, "utf8");
      await run("cp", top, ["-a", "--reflink=auto", tpl + path.sep + ".", wtPath + path.sep]);
      await fs.promises.writeFile(dotGitPath, dotGit);
      await git(wtPath, "read-tree", "HEAD");
      await git(wtPath, "update-index", "--refresh");
      await copyIncludes(top, wtPath);
      return true;
    } catch (e) {
      console.warn("worktree CoW 快路径失败,回退普通路径:", e?.stderr?.trim() || e?.message || String(e));
      // 清场竞态:add 失败(treeAdded=false)时 wtPath 可能已被并发同名 create 的胜者
      // 登记在案,rm 会误删胜者的树 → 已登记则跳过 rm(prune 保留,branch -D 仍按
      // treeAdded 条件;treeAdded=true 时登记必是本路径自己刚建的,短路跳过查询照常清)
      if (treeAdded || !(await registeredPaths(top)).has(path.resolve(wtPath))) {
        await fs.promises.rm(wtPath, { recursive: true, force: true }).catch(() => {});
      }
      await git(top, "worktree", "prune").catch(() => {});
      // 分支是本路径刚建的(前置断言过无遗留)才删,绝不误删 remove 保留的劳动成果
      if (treeAdded) await git(top, "branch", "-D", branch).catch(() => {});
      return false;
    }
  }

  async function create({ repo, name } = {}) {
    const top = await resolveTop(repo);
    const named = typeof name === "string" && !!name;
    // 显式名 slugify(≤24)不变;空名 = 待定名 wt-tmp-<4hex>,子代理跑完自动定名
    const finalName = named
      ? slugify(name)
      : `${TMP_PREFIX}${crypto.randomBytes(2).toString("hex")}`;
    const wtPath = wtPathOf(top, finalName);
    if (fs.existsSync(wtPath)) {
      const err = new Error(`worktree already exists: ${wtPath}`);
      err.status = 409;
      throw err;
    }
    const root = wtRootOf(top);
    await fs.promises.mkdir(root, { recursive: true });
    // CoW 快路径门槛:探测通过 + 模板 HEAD 与当前一致 + 分支无遗留占用(pibuddy/ 分支被
    // remove 保留过时,同名重建交给普通路径按现状报 409)。模板缺失/过期不挡建树:
    // 本树普通路径,成功返回后后台补建,下次起快
    const tpl = templateDirOf(root);
    const cow = await cowEnabled(root);
    const sha = cow ? await headSha(top) : null;
    let fast = false;
    if (sha) {
      const branchFree = await git(
        top,
        "rev-parse",
        "-q",
        "--verify",
        `refs/heads/${BRANCH_PREFIX}${finalName}`,
      ).then(
        () => false,
        () => true,
      );
      if (branchFree && (await headSha(tpl)) === sha) {
        fast = await fastPathCreate(top, wtPath, tpl, finalName);
      }
    }
    if (!fast) {
      try {
        // --no-track:分支基于 toplevel HEAD,不跟随远程跟踪配置(Orca 教训)
        await git(top, "worktree", "add", "--no-track", "-b", BRANCH_PREFIX + finalName, wtPath);
      } catch (e) {
        // 失败回滚:清半建目录,不留僵尸登记;清场竞态:并发同名 create 的胜者可能已把
        // wtPath 登记在案(本路径 add 失败即败者),rm 会误删胜者的树 → 已登记则跳过 rm
        await git(top, "worktree", "prune").catch(() => {});
        if (!(await registeredPaths(top)).has(path.resolve(wtPath))) {
          await fs.promises.rm(wtPath, { recursive: true, force: true }).catch(() => {});
        }
        const err = new Error(`git worktree add failed: ${e.stderr?.trim() || e.message}`);
        err.status = /already exists/i.test(e.stderr || "") ? 409 : 500;
        throw err;
      }
      await copyIncludes(top, wtPath);
    }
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
    // 后台补建/刷新模板(fire-and-forget,仅探测通过时):模板缺失或 HEAD 落后就在
    // 返回后补,绝不阻塞/影响本次返回;错误由 buildTemplate 内部吞掉
    if (sha && (await headSha(tpl)) !== sha) {
      tplJob = buildTemplate(top, root, sha);
    }
    return { name: finalName, path: wtPath, branch: BRANCH_PREFIX + finalName, top, rel };
  }

  async function cowEnabled(root) {
    if (!reflinkOk.has(root)) {
      reflinkOk.set(root, await Promise.resolve(reflinkProbe(root)).catch(() => false));
    }
    return reflinkOk.get(root);
  }

  async function list(repo) {
    const top = await resolveTop(repo);
    const root = wtRootOf(top);
    const items = parseWorktreeList(await git(top, "worktree", "list", "--porcelain"))
      // 只列 pibuddy 自管目录下的条目:外部手工 worktree 不列出也不管理;
      // 点目录(.template 模板等)不是用户树,永不进列表
      .filter((w) => w.path.startsWith(root + path.sep))
      .filter((w) => !path.basename(w.path).startsWith("."));
    for (const w of items) {
      w.name = path.basename(w.path);
      w.dirty = await isDirty(w.path);
    }
    // 会话计数:按 wt.path 精确查 stats map(键是 realpath 口径,树目录不在软链下时两者一致);
    // stats 未注入/派生失败/查不到 → 0。stats 与工作区派生共享 30s TTL 缓存,不新增扫描
    let stats = null;
    if (typeof sessionStats === "function") {
      stats = await sessionStats().catch(() => null);
    }
    return items.map(({ name, path: p, branch, dirty }) => ({
      name,
      path: p,
      branch,
      dirty,
      sessionCount: stats?.get(p)?.count ?? 0,
      running: stats?.get(p)?.running ?? 0,
    }));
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
    // 最后一棵自管树(排除点目录)移除后清扫模板,省手机空间。先等在跑的后台模板构建,
    // 防止清扫后又被补回来;探测关闭的根无模板,rm force 是空操作
    try {
      if (tplJob) await tplJob.catch(() => {});
      const remaining = parseWorktreeList(await git(top, "worktree", "list", "--porcelain")).filter(
        (w) => w.path.startsWith(root + path.sep) && !path.basename(w.path).startsWith("."),
      );
      if (remaining.length === 0) {
        await fs.promises.rm(templateDirOf(root), { recursive: true, force: true }).catch(() => {});
        await git(top, "worktree", "prune").catch(() => {}); // 清掉模板登记
        // 空根不落盘:末树清完模板后 <top>-wt/ 已空就顺势摘掉;rmdir 只吃空目录,
        // 根里还剩别的树/没清干净的文件(ENOTEMPTY)或已缺失(ENOENT)都吞掉不强删
        try {
          fs.rmdirSync(root);
        } catch {}
      }
    } catch (e) {
      console.warn("worktree 模板清扫失败(忽略):", e?.message ?? e);
    }
    // 派生缓存作废:目录已删,30s TTL 内的派生行不能挂着
    invalidateWs?.();
    // 分支 pibuddy/<name> 一律保留:提交是劳动成果,由用户自行 git branch -d
    return { ok: true };
  }

  // merge 预检的占用报单:收集 live 会话里 cwd 落在 dirs(含子路径)下的条目(realpath 归一),
  // 只作 409 cwds 报单;是否算占用由 occupiedSession(懂入口形态/在跑与否)判定
  async function liveCwdsUnder(dirs) {
    const bases = [];
    for (const d of dirs) {
      const real = await fs.promises.realpath(d).catch(() => null);
      if (real) bases.push(real);
    }
    const out = [];
    const seen = new Set();
    for (const e of getLive().values()) {
      if (typeof e?.cwd !== "string" || !e.cwd) continue;
      const real = await fs.promises.realpath(e.cwd).catch(() => null);
      if (!real || seen.has(real)) continue;
      if (bases.some((b) => real === b || real.startsWith(b + path.sep))) {
        seen.add(real);
        out.push(e.cwd);
      }
    }
    return out;
  }

  // 把 worktree 分支合回主检出。预检顺序:包含性断言(先于占用,同 remove)→ 存在 →
  // wt clean → main clean → occupied → merge;err.error 是机器码(客户端文案映射),
  // message 留人读细节
  async function merge({ repo, name } = {}) {
    const top = await resolveTop(repo);
    if (typeof name !== "string" || !name) {
      const err = new Error("name required");
      err.status = 400;
      throw err;
    }
    const wtPath = wtPathOf(top, name);
    // 包含性断言:name 被原样 join,可携带 ../ 逃出 -wt 根,语义同 remove,先于占用检查
    const root = wtRootOf(top);
    const r = path.resolve(wtPath);
    if (r !== root && !r.startsWith(root + path.sep)) {
      const err = new Error(`worktree not found: ${wtPath}`);
      err.status = 404;
      err.error = "not-found";
      throw err;
    }
    // 分支取自 worktree 登记项:必须是登记在案的 pibuddy 自管 worktree,detached 无可合
    const entry = parseWorktreeList(await git(top, "worktree", "list", "--porcelain")).find(
      (w) => path.resolve(w.path) === r,
    );
    if (!fs.existsSync(wtPath) || !entry) {
      const err = new Error(`worktree not found: ${wtPath}`);
      err.status = 404;
      err.error = "not-found";
      throw err;
    }
    const branch = entry.branch;
    if (!branch) {
      const err = new Error(`worktree is detached, nothing to merge: ${wtPath}`);
      err.status = 400;
      throw err;
    }
    if (await isDirty(wtPath)) {
      const err = new Error("worktree has uncommitted changes");
      err.status = 409;
      err.error = "worktree-dirty";
      throw err;
    }
    if (await isDirty(top)) {
      const err = new Error("main checkout has uncommitted changes");
      err.status = 409;
      err.error = "main-dirty";
      throw err;
    }
    const cwds = await liveCwdsUnder([wtPath, top]);
    if (
      cwds.length > 0 ||
      (typeof occupiedSession === "function" &&
        ((await occupiedSession(wtPath)) || (await occupiedSession(top))))
    ) {
      const err = new Error(`occupied by live sessions: ${[...new Set([wtPath, top])].join(", ")}`);
      err.status = 409;
      err.error = "occupied";
      err.cwds = cwds;
      throw err;
    }
    let out;
    try {
      out = await git(top, "merge", branch);
    } catch (e) {
      const all = `${e.stdout || ""}\n${e.stderr || ""}`;
      if (/^CONFLICT \(/m.test(all)) {
        const files = [
          ...new Set(
            [...all.matchAll(/^CONFLICT \([^)]*\): Merge conflict in (.+)$/gm)].map((m) => m[1].trim()),
          ),
        ];
        // 冲突回滚:先确认处于冲突态(MERGE_HEAD)再 abort,不误 reset 非冲突态;
        // abort 失败仓库卡冲突态,交终端处理,不静默吞
        const conflicted = await git(top, "rev-parse", "-q", "--verify", "MERGE_HEAD").then(
          () => true,
          () => false,
        );
        if (conflicted) {
          try {
            await git(top, "merge", "--abort");
          } catch (ae) {
            const err = new Error(`merge --abort failed: ${ae.stderr?.trim() || ae.message}`);
            err.status = 409;
            err.error = "abort-failed";
            err.files = files;
            throw err;
          }
        }
        const err = new Error(`merge conflict in ${files.length} file(s)`);
        err.status = 409;
        err.error = "merge-conflict";
        err.files = files;
        throw err;
      }
      const err = new Error(`git merge failed: ${e.stderr?.trim() || e.message}`);
      err.status = 500;
      throw err;
    }
    const detail = out.trim();
    return {
      merged: true,
      branch,
      ...(/Already up[- ]to[- ]date/i.test(detail) ? { upToDate: true } : {}),
      detail,
    };
  }

  // rename 核心(手动端点与自动定名共用):目标目录已存在 → 409 exists;move 成功后
  // branch -m 失败(remove 保留分支的遗留同名)→ 目录 move 回滚再报 exists(不留半改名态);
  // 成功返回 {renamed:true,name,branch}。占用/附着检查在调用方(手动报错,自动静默跳过)
  async function renameWt(top, name, target) {
    const oldPath = wtPathOf(top, name);
    const newPath = wtPathOf(top, target);
    if (fs.existsSync(newPath)) {
      const err = new Error(`worktree already exists: ${newPath}`);
      err.status = 409;
      err.error = "exists";
      throw err;
    }
    // 信任迁移:旧路径已信才写新路径(只继承不放大)。判定必须在 move 之前——
    // move 后旧目录已不存在,资源检查落空会误判"默认可信",造成未信→信的放大;
    // 同步 API,失败只 warn,不影响改名结果(手动 rename 与自动定名两条路都过这里)
    let wasTrusted = false;
    let agentDir = null;
    try {
      agentDir = getAgentDir();
      wasTrusted = isProjectTrusted(oldPath, agentDir);
    } catch (e) {
      console.warn("worktree 重命名信任迁移判定失败(忽略):", e?.message ?? e);
    }
    try {
      await git(top, "worktree", "move", oldPath, newPath);
    } catch (e) {
      const err = new Error(`git worktree move failed: ${e.stderr?.trim() || e.message}`);
      err.status = 500;
      throw err;
    }
    const newBranch = BRANCH_PREFIX + target;
    try {
      await git(top, "branch", "-m", BRANCH_PREFIX + name, newBranch);
    } catch (e) {
      await git(top, "worktree", "move", newPath, oldPath).catch(() => {}); // 回滚目录
      const err = new Error(`branch already exists: ${newBranch} (${e.stderr?.trim() || e.message})`);
      err.status = 409;
      err.error = "exists";
      throw err;
    }
    try {
      if (wasTrusted && agentDir) trustProject(newPath, agentDir);
    } catch (e) {
      console.warn("worktree 重命名信任迁移失败(忽略):", e?.message ?? e);
    }
    // 派生缓存作废:旧路径的工作区派生行随改名失效(30s TTL 内不残影)
    invalidateWs?.();
    return { renamed: true, name: target, branch: newBranch };
  }

  // 手动重命名。校验序(设计契约):缺失 → 包含性断言(同 remove,防穿越,先于占用检查)→
  // 存在且登记在案(同 merge)→ newName 合法(taskSlug 规则,非法 400 bad-name)→
  // 目标不存在(409 exists)→ 在跑占用(occupied 回调命中,无 force 豁免,409 occupied)→
  // 活会话附着(liveCwdsUnder 含子路径含空闲,409 attached:先切走会话)→ move+branch -m
  async function rename({ repo, name, newName } = {}) {
    const top = await resolveTop(repo);
    if (typeof name !== "string" || !name || typeof newName !== "string" || !newName) {
      const err = new Error("name and newName required");
      err.status = 400;
      err.error = "name-required";
      throw err;
    }
    const wtPath = wtPathOf(top, name);
    const root = wtRootOf(top);
    const r = path.resolve(wtPath);
    if (r !== root && !r.startsWith(root + path.sep)) {
      const err = new Error(`worktree not found: ${wtPath}`);
      err.status = 404;
      err.error = "not-found";
      throw err;
    }
    const entry = parseWorktreeList(await git(top, "worktree", "list", "--porcelain")).find(
      (w) => path.resolve(w.path) === r,
    );
    if (!fs.existsSync(wtPath) || !entry) {
      const err = new Error(`worktree not found: ${wtPath}`);
      err.status = 404;
      err.error = "not-found";
      throw err;
    }
    // newName 必须本身合法(fold 后逐字等于 taskSlug 结果):空/全非法返 null,超 16 截断、
    // 夹带非法尾段则 folded≠target,都报 bad-name(hint 路径才允许截断,人给的名要拒绝)
    const folded = newName.trim().replace(/\s+/g, "-");
    const target = taskSlug(newName);
    if (!target || folded !== target) {
      const err = new Error(`bad worktree name: ${newName}`);
      err.status = 400;
      err.error = "bad-name";
      throw err;
    }
    if (fs.existsSync(wtPathOf(top, target))) {
      const err = new Error(`worktree already exists: ${wtPathOf(top, target)}`);
      err.status = 409;
      err.error = "exists";
      throw err;
    }
    // 在跑占用优先于附着(occupied 回调=进行中 worker 哨兵口径);活会话附着归 attached,
    // 不复用 isOccupied 的 live 循环,保证空闲附着报 attached 而非 occupied
    if (occupied?.(wtPath)) {
      const err = new Error(`worktree occupied by a running worker: ${wtPath}`);
      err.status = 409;
      err.error = "occupied";
      throw err;
    }
    const cwds = await liveCwdsUnder([wtPath]);
    if (cwds.length > 0) {
      const err = new Error(`worktree has attached sessions, switch them away first: ${cwds.join(", ")}`);
      err.status = 409;
      err.error = "attached";
      err.cwds = cwds;
      throw err;
    }
    return renameWt(top, name, target);
  }

  // 自动定名(子代理全跑完后由 subagents fire-and-forget 调):仅 wt-tmp- 前缀、任务名
  // 可生成、无在跑占用、无活会话附着才动;任何一步失败都静默保留 tmp 名(返回 null),
  // console.warn 记日志,绝不阻塞调用方。用 wtInfo 自带 top/path/name,免 resolveTop
  async function maybeAutoRename(wtInfo, hintText) {
    try {
      if (!wtInfo || typeof wtInfo.name !== "string" || !wtInfo.name.startsWith(TMP_PREFIX)) return null;
      if (typeof wtInfo.top !== "string" || !wtInfo.top || typeof wtInfo.path !== "string" || !wtInfo.path) return null;
      const target = taskSlug(hintText);
      if (!target) return null;
      if (occupied?.(wtInfo.path)) return null;
      if ((await liveCwdsUnder([wtInfo.path])).length > 0) return null;
      await renameWt(wtInfo.top, wtInfo.name, target);
      return target;
    } catch (e) {
      console.warn("worktree 自动定名失败:", e?.message ?? e);
      return null;
    }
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
    if (url.pathname === "/api/worktrees/merge" && req.method === "POST") {
      const body = await readBody(req);
      try {
        send(res, 200, await merge(body));
      } catch (e) {
        // cwds/files 仅 occupied/merge-conflict 携带,undefined 字段 JSON 序列化时自然省略
        send(res, e.status || 500, { error: e.error || e.message, cwds: e.cwds, files: e.files });
      }
      return true;
    }
    if (url.pathname === "/api/worktrees/rename" && req.method === "POST") {
      const body = await readBody(req);
      try {
        send(res, 200, await rename(body));
      } catch (e) {
        // cwds 仅 attached 携带,undefined 字段 JSON 序列化时自然省略(样板同 merge)
        send(res, e.status || 500, { error: e.error || e.message, cwds: e.cwds, files: e.files });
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

  return { handle, create, list, remove, merge, rename, maybeAutoRename, _tplJob: () => tplJob };
}
