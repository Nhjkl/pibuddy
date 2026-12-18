// helpers.mjs — 测试公共工具。文件名不带 .test/_test 后缀,
// 不会被 `node --test test/*.test.mjs test/*_test.mjs` 当测试加载。
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

// 建临时目录并在本用例结束时自动清理(t.after 断言失败也会执行),杜绝 /tmp 遗留。
// prefix 不带尾横线(内部补 "-"),如 tmpDir(t, "pibuddy-cwd") → /tmp/pibuddy-cwd-XXXX
export function tmpDir(t, prefix = "pibuddy") {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), prefix + "-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  return dir;
}
