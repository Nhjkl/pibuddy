// upload.mjs — 附件上传/回显:临时目录 + TTL 清理 + 白名单回显
//
// 从 lib.mjs(纯工具)与 index.mjs(/api/upload、/api/file 路由)拆出。
// handleUploadApi 返回 true = 已处理(路由链终止),false = 不归它管。

import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { randomBytes } from "node:crypto";
import { send, readRaw } from "./http.mjs";

// ---------- 附件上传 ----------
// 上传目录:系统临时目录下独占一层(AI 用绝对路径读;48h 清理)
export const UPLOAD_DIR = path.join(os.tmpdir(), "pibuddy");
export const UPLOAD_MAX = 15 * 1024 * 1024;
export const UPLOAD_TTL_MS = 48 * 3600e3;

// 保留扩展名 + 中文等 Unicode(原名对 AI 有信息量);只去掉会让路径出错的部分:
// 路径分隔符 / 控制字符 / 空白(消息里路径按空白切分,bash 里也要引号)。限长防超 NAME_MAX。
export function safeUploadName(raw) {
  let name = String(raw ?? "")
    .trim()
    .replace(/[\\/]/g, "_")
    .replace(/[\u0000-\u001f\u007f]/g, "")
    .replace(/\s+/g, "_")
    .replace(/^[.]+/, "") // 不允许隐藏文件 / ..
    .replace(/^_+|_+$/g, "");
  if (name.length > 120) {
    const ext = path.extname(name).slice(0, 16);
    name = name.slice(0, 120 - ext.length) + ext;
  }
  return name || "file"; // 全是空白/点 → 兜底名(扩展名丢失也无妨,AI 用 file 辨类型)
}

export function uploadMime(name) {
  return (
    {
      ".jpg": "image/jpeg",
      ".jpeg": "image/jpeg",
      ".png": "image/png",
      ".gif": "image/gif",
      ".webp": "image/webp",
      ".bmp": "image/bmp",
      ".pdf": "application/pdf",
      ".txt": "text/plain",
      ".md": "text/markdown",
      ".csv": "text/csv",
      ".json": "application/json",
      ".zip": "application/zip",
      ".mp3": "audio/mpeg",
      ".mp4": "video/mp4",
      ".wav": "audio/wav",
      ".ogg": "audio/ogg",
      ".m4a": "audio/mp4",
    }[path.extname(name).toLowerCase()] || "application/octet-stream"
  );
}

export async function handleUploadApi(req, res, url) {
  // 附件上传(图片 / 任意文件):存临时目录返回绝对路径,消息里以路径引用
  // (图片 AI 用 read 工具直接看;其它文件 AI 按扩展名选工具:pdftotext / unzip / read …)
  if (url.pathname === "/api/upload" && req.method === "POST") {
    const name = safeUploadName(url.searchParams.get("name"));
    await fs.promises.mkdir(UPLOAD_DIR, { recursive: true });
    // 顺手清理 48h 前的旧附件,防临时目录无限膨胀
    for (const f of await fs.promises.readdir(UPLOAD_DIR)) {
      const p = path.join(UPLOAD_DIR, f);
      const st = await fs.promises.stat(p).catch(() => null);
      if (st?.isFile() && Date.now() - st.mtimeMs > UPLOAD_TTL_MS) await fs.promises.rm(p, { force: true });
    }
    const buf = await readRaw(req, UPLOAD_MAX);
    const id = `${Date.now().toString(36)}${randomBytes(3).toString("hex")}`;
    const file = path.join(UPLOAD_DIR, `${id}-${name}`);
    await fs.promises.writeFile(file, buf, { flag: "wx" });
    return send(res, 200, { path: file, size: buf.length, name });
    return true;
  }

  // 回显已上传的附件(仅限上传目录内,防任意文件读取):图片内联,其它类型按下载处理
  if (url.pathname === "/api/file" && req.method === "GET") {
    const base = path.basename(url.searchParams.get("path") || "");
    const file = path.resolve(UPLOAD_DIR, base);
    const mime = uploadMime(file);
    if (!file.startsWith(UPLOAD_DIR + path.sep) || !fs.existsSync(file) || !fs.statSync(file).isFile()) {
      return send(res, 404, { error: "not found" });
    }
    const inline = mime.startsWith("image/");
    res.writeHead(200, {
      "content-type": mime,
      "content-length": fs.statSync(file).size,
      "content-disposition": inline ? "inline" : `attachment; filename*=UTF-8''${encodeURIComponent(base)}`,
    });
    fs.createReadStream(file).pipe(res);
    return true;
  }
  return false;
}
