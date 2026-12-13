import test from 'node:test';
import assert from 'node:assert/strict';
import { sanitizeTitle, stripTitleNoise, lastUserPrompt } from '../naming.mjs';

// ---------- A4:标题/预览剥离 <skill> 注入块与 XML 标记 ----------

test('sanitizeTitle: 剥掉 <skill> 展开块,只留用户问题', () => {
  const raw = '<skill name="ui-ux-pro-max" location="/x/SKILL.md">很长的技能全文…</skill>\n仔细看一下全局还有什么进化的地方?';
  assert.equal(sanitizeTitle(raw), '仔细看一下全局还有什么进化的地方');
});

test('sanitizeTitle: 只有开头未闭合的 <skill …>(首轮被截断)也剥干净', () => {
  const raw = '<skill name="toktok-debug" location="/y/SKILL.md">排查 bug 的第一步';
  assert.equal(sanitizeTitle(raw), '排查 bug 的第一步');
});

test('sanitizeTitle: 全是标签/标点 → 兜底「新会话」而不是原始 XML', () => {
  assert.equal(sanitizeTitle('<skill name="a"> </skill>'), '新会话');
  assert.equal(sanitizeTitle(''), '新会话');
  assert.equal(sanitizeTitle(null), '新会话');
  assert.equal(sanitizeTitle('<div><br/></div>'), '新会话');
});

// ---------- 桌面小组件列表行:显示用户最后一条指令,不是会话标题 ----------

test('lastUserPrompt: 取最后一条用户消息,压平换行,忽略其后的助手/工具消息', () => {
  const msgs = [
    { role: 'user', content: '第一\n  条指令' },
    { role: 'assistant', content: [{ type: 'text', text: '好的' }] },
    { role: 'user', content: [{ type: 'text', text: '把小组件改成列表' }] },
    { role: 'toolResult', toolCallId: 'c1', content: [{ type: 'text', text: 'x'.repeat(200) }] },
    { role: 'assistant', content: [{ type: 'text', text: '正在改' }] },
  ];
  assert.equal(lastUserPrompt(msgs), '把小组件改成列表');
});

test('lastUserPrompt: 剥 [附件] 路径与 <skill> 块;超 40 字截断加省略号', () => {
  assert.equal(lastUserPrompt([{ role: 'user', content: '[附件] /tmp/a.png\n帮我看看   这个界面' }]), '帮我看看 这个界面');
  assert.equal(
    lastUserPrompt([{ role: 'user', content: '<skill name="x" location="/y/SKILL.md">全文</skill>\n仔细看一下' }]),
    '仔细看一下',
  );
  const out = lastUserPrompt([{ role: 'user', content: '字'.repeat(50) }]);
  assert.equal(out.length, 41);
  assert.ok(out.endsWith('…'));
});

test('lastUserPrompt: 没有用户消息 / 正文剥空 / 非数组 → 空串(调用方退回标题)', () => {
  assert.equal(lastUserPrompt([]), '');
  assert.equal(lastUserPrompt(null), '');
  assert.equal(lastUserPrompt([{ role: 'assistant', content: '只有助手' }]), '');
  assert.equal(lastUserPrompt([{ role: 'user', content: '[附件] /tmp/a.png' }]), '');
  assert.equal(lastUserPrompt([{ role: 'user', content: [{ type: 'image', data: 'q' }] }]), '');
});

test('sanitizeTitle: 普通标题原样保留(去首尾引号标点,截 24 字)', () => {
  assert.equal(sanitizeTitle('帮我看看登录页'), '帮我看看登录页');
  assert.equal(sanitizeTitle('"加个深色模式"'), '加个深色模式');
  const long = '一二三四五六七八九十一二三四五六七八九十一二三四五六七八九';
  assert.equal(sanitizeTitle(long).length, 24);
});

test('stripTitleNoise: 其它 XML 标签一并剥掉,预览不漏原始标记', () => {
  assert.equal(stripTitleNoise('<think>嗯</think>答案'), ' 答案');
  assert.ok(!stripTitleNoise('<b>粗</b>体').includes('<'));
});

// ---------- 未读凭据:readSessionTail 读尾部 pibuddy:settled 标记行(与预览一次读出) ----------
import fs from "node:fs";
import os from "node:os";
import path from 'node:path';
import { readSessionTail } from '../naming.mjs';

test('readSessionTail: 无标记返回 {at:0};有标记取 at/aborted;标记后追加消息/坏行不影响', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'settled-'));
  const f = path.join(dir, 's.jsonl');
  try {
    fs.writeFileSync(f, '{"type":"message","timestamp":"2026-01-01T00:00:00Z","message":{"role":"user","content":"hi"}}\n');
    assert.deepEqual(await readSessionTail(f), { preview: 'hi', at: 0, aborted: false });
    fs.appendFileSync(f, JSON.stringify({ type: 'custom', customType: 'pibuddy:settled', data: { aborted: true, at: 1234 } }) + '\n');
    // 只落了标记、预览还没变:一次读出时 preview 仍是 'hi',标记已更新
    assert.deepEqual(await readSessionTail(f), { preview: 'hi', at: 1234, aborted: true });
    fs.appendFileSync(f, '{"type":"message","timestamp":"2026-01-01T00:02:00Z","message":{"role":"assistant","content":"ok"}}\nnot-json\n');
    assert.deepEqual(await readSessionTail(f), { preview: 'ok', at: 1234, aborted: true });
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
