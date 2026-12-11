// Skill 使用统计:只读增量扫 ~/.pi/agent/sessions/**/*.jsonl,数每个 skill 被用过几次。
// 只认会话文件里真实存在的三类痕迹(样本来自本机 96 个会话):
//  - 用户消息正文里的 <skill name="x" location="/abs/SKILL.md"> 块(/skill:x 展开后的落盘样子)→ command
//  - 用户消息正文以 /skill:x 开头(没被展开的原样命令)→ command
//  - 助手 toolCall read <…/SKILL.md>(模型按描述自己匹配后读正文)→ model
// 不看 toolResult / system(里面全是"提到 SKILL.md"的噪音)。每个文件记住扫到的字节偏移:会话只追加,
// 重扫只读新增部分;文件变小(被重建)就从头重来。不写会话文件,也不碰 SDK。
import fs from "node:fs";
import path from "node:path";
import { StringDecoder } from "node:string_decoder";

const USAGE_TTL = 60_000;
const CHUNK = 4 << 20;
const SKILL_TAG = /<skill\b[^>]*>/g; // /skill:x 展开后落盘的块头:<skill name="x" location="/abs/SKILL.md">
const TAG_ATTR = (tag, key) => tag.match(new RegExp(`\\b${key}="([^"]*)"`))?.[1];
const SKILL_CMD = /(?:^|\n)\s*\/skill:([^\s]+)/g;
const isSkillMd = (p) => typeof p === "string" && /(^|[\\/])SKILL\.md$/i.test(p);

export function createSkillUsage({ agentDir, ttlMs = USAGE_TTL } = {}) {
  const root = path.join(agentDir, "sessions");
  const files = new Map(); // 文件 → { size, offset, cwd, usage: Map }
  let cached = null;
  let at = 0;
  let inflight = null;

  const bump = (u, ts) => {
    if (ts && (!u.last || ts > u.last)) u.last = ts;
  };

  // 一行一条记录;预筛关键词把绝大多数行(工具输出、系统提示)挡在 JSON.parse 之外
  function consumeLine(line, st) {
    if (!line) return;
    if (st.cwd === undefined && line.startsWith('{"type":"session"')) {
      try {
        st.cwd = JSON.parse(line).cwd;
      } catch {}
      return;
    }
    if (!line.includes("<skill ") && !line.includes("/skill:") && !line.includes("SKILL.md")) return;
    let e;
    try {
      e = JSON.parse(line);
    } catch {
      return;
    }
    const m = e.message;
    if (!m || (m.role !== "user" && m.role !== "assistant")) return;
    const ts = e.timestamp ?? m.timestamp;
    if (m.role === "user") {
      for (const b of m.content ?? []) {
        if (b?.type !== "text" || typeof b.text !== "string") continue;
        for (const hit of b.text.matchAll(SKILL_TAG)) record(st, TAG_ATTR(hit[0], "name"), TAG_ATTR(hit[0], "location"), "command", ts);
        for (const hit of b.text.matchAll(SKILL_CMD)) record(st, hit[1], undefined, "command", ts);
      }
      return;
    }
    for (const b of m.content ?? []) {
      if (b?.type !== "toolCall" || b.name !== "read") continue;
      const p = b.arguments?.path;
      if (isSkillMd(p)) record(st, undefined, st.cwd ? path.resolve(st.cwd, p) : path.resolve(p), "model", ts);
    }
  }

  // key 优先用 SKILL.md 绝对路径(与 /api/skills 的 path 对得上),拿不到路径才退到 name:<名字>
  function record(st, name, loc, kind, ts) {
    let file;
    if (loc && isSkillMd(loc)) file = path.resolve(st.cwd ?? "/", loc);
    const key = file ?? (name ? `name:${name}` : undefined);
    if (!key) return;
    let u = st.usage.get(key);
    if (!u) {
      u = { key, name, path: file, command: 0, model: 0, last: null };
      st.usage.set(key, u);
    }
    if (name && !u.name) u.name = name;
    if (file && !u.path) u.path = file;
    if (!u.name && file) u.name = path.basename(path.dirname(file)); // 模型自己读的没有 name 字段:拿目录名兜底
    u[kind] += 1;
    bump(u, ts);
  }

  function scanFile(file, prev) {
    const size = fs.statSync(file).size;
    // 被截断/重建(比上次记的还短)就当新文件
    let st = size < prev.size ? undefined : prev;
    if (!st) st = { size: 0, offset: 0, cwd: undefined, usage: new Map() };
    if (size > st.offset) {
      const fd = fs.openSync(file, "r");
      const decoder = new StringDecoder("utf8"); // 多字节字符跨块时不被切成乱码
      try {
        let pos = st.offset;
        let carry = "";
        while (pos < size) {
          const buf = Buffer.allocUnsafe(Math.min(CHUNK, size - pos));
          const n = fs.readSync(fd, buf, 0, buf.length, pos);
          if (n <= 0) break;
          pos += n;
          const text = carry + decoder.write(buf);
          const cut = text.lastIndexOf("\n");
          if (cut < 0) {
            carry = text;
            continue;
          }
          carry = text.slice(cut + 1);
          for (const line of text.slice(0, cut).split("\n")) consumeLine(line, st);
          st.offset = pos - Buffer.byteLength(carry);
        }
        // 文件尾部没有换行的残行:下次追加时再算;这里把解码器里攒的半个字符接回 carry,偏移不动
        carry += decoder.end();
        st.offset = pos - Buffer.byteLength(carry);
        if (st.offset < 0) st.offset = pos;
      } finally {
        fs.closeSync(fd);
      }
    }
    st.size = size;
    return st;
  }

  function collect(dir, out) {
    let entries;
    try {
      entries = fs.readdirSync(dir, { withFileTypes: true });
    } catch {
      return;
    }
    for (const e of entries) {
      const p = path.join(dir, e.name);
      if (e.isDirectory()) collect(p, out);
      else if (e.isFile() && e.name.endsWith(".jsonl")) out.push(p);
    }
  }

  async function build() {
    const t0 = Date.now();
    const list = [];
    collect(root, list);
    const seen = new Set();
    let bytes = 0;
    for (const file of list) {
      seen.add(file);
      const prev = files.get(file) ?? { size: 0, offset: 0, cwd: undefined, usage: new Map() };
      const st = scanFile(file, prev);
      files.set(file, st);
      bytes += st.offset - prev.offset;
    }
    for (const f of files.keys()) if (!seen.has(f)) files.delete(f);
    // 跨文件按 key 合并;只有名字、没有路径的条目并不到同名的路径条目上(同名不同目录的 skill 是两个东西)
    const merged = new Map();
    for (const st of files.values()) {
      for (const u of st.usage.values()) {
        const m = merged.get(u.key) ?? { key: u.key, name: u.name, path: u.path, command: 0, model: 0, total: 0, last: null };
        m.command += u.command;
        m.model += u.model;
        bump(m, u.last);
        if (!m.name && u.name) m.name = u.name;
        if (!m.path && u.path) m.path = u.path;
        merged.set(u.key, m);      }
    }
    const usage = [...merged.values()].map((m) => ({ ...m, total: m.command + m.model }));
    usage.sort((a, b) => b.total - a.total || String(a.name).localeCompare(String(b.name)));
    return { usage, files: list.length, ms: Date.now() - t0 };
  }

  async function scan({ force = false } = {}) {
    if (!force && cached && Date.now() - at < ttlMs) return cached;
    if (!inflight) {
      inflight = build()
        .then((r) => (cached = r))
        .finally(() => {
          at = Date.now();
          inflight = null;
        });
    }
    return inflight;
  }

  return { scan, root };
}

// 同一 agentDir 共用一个扫描器(状态里有每文件偏移);agentDir 由调用方按当前环境取
export function skillUsageFor(agentDir, cache = new Map()) {
  if (!cache.has(agentDir)) cache.set(agentDir, createSkillUsage({ agentDir }));
  return cache.get(agentDir);
}
