// lib.mjs — 会话命名工具(纯逻辑,零依赖,可单测)
// 原"大杂烩"纯工具库已按领域拆出:concurrency(锁/在途去重)、messages(消息精简)、
// ask_user(决策卡)、upload(附件),closeClients 在 http.mjs;本文件只剩命名,第 2 步并入 naming.mjs。

// ---------- 会话命名工具 ----------
// 剥掉客户端展开的 <skill …>…</skill> 注入块与其它 XML 标签:标题/预览不展示原始标记
export function stripTitleNoise(raw) {
  return String(raw || "")
    .replace(/<skill\b[^>]*>[\s\S]*?<\/skill\s*>/gi, " ")
    .replace(/<skill\b[^>]*>[\s\S]*$/i, " ") // 只有开头(首轮未完成/被截断)也剥
    .replace(/<\/?[a-zA-Z][^\s>/]{0,40}[^>]*>/g, " ");
}

export function sanitizeTitle(raw) {
  const t = stripTitleNoise(raw)
    .split("\n")[0]
    .replace(/^[\s"'“”«»「」『』:：、,，]+/, "")
    .replace(/[\s"'“”«»「」『』:：、,，。.]+$/, "")
    .trim()
    .slice(0, 24);
  return t || "新会话"; // 全是标签/符号 → 兜底名,不再显示原始 XML
}

