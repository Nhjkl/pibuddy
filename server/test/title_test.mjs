import test from 'node:test';
import assert from 'node:assert/strict';
import { sanitizeTitle, stripTitleNoise } from '../naming.mjs';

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

// ---------- 未读凭据:lastSettledAt 读尾部 pibuddy:settled 标记行 ----------
import fs from "node:fs";
import os from "node:os";
import path from 'node:path';
import { lastSettledAt } from '../naming.mjs';

test('lastSettledAt: 无标记返回 {at:0};有标记取 at/aborted;标记后追加消息/坏行不影响', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'settled-'));
  const f = path.join(dir, 's.jsonl');
  try {
    fs.writeFileSync(f, '{"type":"message","timestamp":"2026-01-01T00:00:00Z","message":{"role":"user","content":"hi"}}\n');
    assert.deepEqual(await lastSettledAt(f), { at: 0, aborted: false });
    fs.appendFileSync(f, JSON.stringify({ type: 'custom', customType: 'pibuddy:settled', data: { aborted: true, at: 1234 } }) + '\n');
    assert.deepEqual(await lastSettledAt(f), { at: 1234, aborted: true });
    fs.appendFileSync(f, '{"type":"message","timestamp":"2026-01-01T00:02:00Z","message":{"role":"assistant","content":"ok"}}\nnot-json\n');
    assert.deepEqual(await lastSettledAt(f), { at: 1234, aborted: true });
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
