// 长历史 messages GET 增量简化基准:全量重算 vs createSimplifyCache 增量
// 运行: node server/test/bench-simplify.mjs
import { performance } from "node:perf_hooks";
import { simplifyMessage, createSimplifyCache } from "../messages.mjs";

function synth(n) {
  const msgs = [];
  for (let i = 0; i < n; i++) {
    const k = i % 3;
    if (k === 0) msgs.push({ role: "user", content: `问题 ${i} ${"x".repeat(200)}`, timestamp: i });
    else if (k === 1) msgs.push({
      role: "assistant",
      content: [
        { type: "thinking", thinking: "思".repeat(150) },
        { type: "toolCall", id: `t${i}`, name: "bash", arguments: { command: "ls -la /tmp && wc -l somefile" } },
        { type: "text", text: "答".repeat(300) + i },
      ],
      timestamp: i,
      usage: { input: 1000, cacheRead: 0, cacheWrite: 0, output: 500 },
    });
    else msgs.push({ role: "toolResult", toolCallId: `t${i - 1}`, toolName: "bash", content: "o".repeat(400), isError: false, timestamp: i });
  }
  return msgs;
}

const N = 5000;
const src = synth(N);

// ① 全量重算(旧实现):entry.s.messages.map(simplifyMessage)
let t0 = performance.now();
for (let r = 0; r < 20; r++) src.map(simplifyMessage).filter(Boolean);
const fullAvg = (performance.now() - t0) / 20;

// ② 增量缓存(新实现):首 GET 建缓存,之后每次只真简化尾条
const simplify = createSimplifyCache();
t0 = performance.now();
simplify(src);
const coldMs = performance.now() - t0;
// 模拟流式:尾条文本每次增长 4 字,连测 200 次 GET(等价 200 条 delta 期间各一次客户端快照)
for (let r = 0; r < 200; r++) {
  if (src[N - 1].role === "assistant") src[N - 1].content[2].text += "增长";
  else src[N - 1].content += "增长";
  simplify(src);
}
t0 = performance.now();
for (let r = 0; r < 200; r++) {
  if (src[N - 1].role === "assistant") src[N - 1].content[2].text += "增长";
  else src[N - 1].content += "增长";
  simplify(src);
}
const warmAvg = (performance.now() - t0) / 200;

console.log(`消息数: ${N}`);
console.log(`全量重算:      ${fullAvg.toFixed(2)} ms/GET`);
console.log(`增量缓存 冷启动: ${coldMs.toFixed(2)} ms(一次)`);
console.log(`增量缓存 温路径: ${warmAvg.toFixed(3)} ms/GET  (${(fullAvg / warmAvg).toFixed(0)}x)`);
