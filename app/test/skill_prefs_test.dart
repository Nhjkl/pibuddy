import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/skill_info.dart';
import 'package:pibuddy_app/skill_prefs.dart';
import 'package:pibuddy_app/store.dart';

import 'support/fake_server.dart';

import 'support/prefs.dart';

SkillInfo _sk(String name, [String desc = '']) =>
    SkillInfo(name: name, description: desc);

void main() {
  tearDown(resetTestEnv);
  test('togglePin / markUsed 持久化到 Store,load() 完整还原', () async {
    final mem = MemStore.install();
    var now = DateTime(2026, 6, 1, 12, 0);
    final prefs = SkillPrefs(clock: () => now);

    await prefs.togglePin('beta');
    await prefs.togglePin('alpha');
    expect(prefs.pins, ['beta', 'alpha']);
    expect(mem.list(K.skillPins), ['beta', 'alpha']);

    await prefs.markUsed('gamma');
    now = now.add(const Duration(minutes: 5));
    await prefs.markUsed('delta');
    expect(jsonDecode(mem[K.skillRecent]!), isA<Map>());

    // 重新构造实例从同一个 MemStore 读回
    final restored = SkillPrefs(clock: () => now);
    await restored.load();
    expect(restored.pins, ['beta', 'alpha']);
    expect(restored.isPinned('beta'), isTrue);
    expect(restored.lastUsed('delta'), now);
    expect(restored.isRecent('gamma'), isTrue);

    // 再点一次取消置顶
    await restored.togglePin('beta');
    expect(restored.pins, ['alpha']);
    expect(mem.list(K.skillPins), ['alpha']);
  });

  test('compareForPanel:无查询词按 置顶(顺序) → 最近(30天内倒序) → 名称;超 30 天退回普通', () async {
    MemStore.install();
    var now = DateTime(2026, 6, 1, 12, 0);
    final prefs = SkillPrefs(clock: () => now);

    await prefs.markUsed('stale'); // 31 天前,将落出窗口
    now = now.add(const Duration(days: 20));
    await prefs.markUsed('recent-old');
    now = now.add(const Duration(days: 10));
    await prefs.markUsed('recent-new');
    now = now.add(const Duration(days: 1)); // stale 已 31 天前
    await prefs.togglePin('pin-z');
    await prefs.togglePin('pin-a');

    final list = [
      _sk('plain-b'),
      _sk('stale'),
      _sk('recent-old'),
      _sk('pin-a'),
      _sk('plain-a'),
      _sk('recent-new'),
      _sk('pin-z'),
    ];
    list.sort((a, b) => prefs.compareForPanel(a, b, ''));
    expect(list.map((s) => s.name).toList(), [
      'pin-z',
      'pin-a',
      'recent-new',
      'recent-old',
      'plain-a',
      'plain-b',
      'stale',
    ]);
    expect(prefs.isRecent('stale'), isFalse);
    expect(prefs.lastUsed('stale'), isNotNull); // 90 天保留期内仍可查「上次用」
  });

  test('compareForPanel:有查询词时名称前缀优先,同匹配度内仍按 置顶 → 最近 → 名称', () async {
    MemStore.install();
    var now = DateTime(2026, 6, 1, 12, 0);
    final prefs = SkillPrefs(clock: () => now);
    await prefs.togglePin('desc-hit'); // 仅描述命中 tok
    await prefs.togglePin('tok-pin');
    await prefs.markUsed('tok-recent');

    final list = [
      _sk('desc-hit', 'tok helper'),
      _sk('tok-aaa'),
      _sk('tok-recent'),
      _sk('tok-pin'),
    ];
    list.sort((a, b) => prefs.compareForPanel(a, b, 'tok'));
    expect(list.map((s) => s.name).toList(), [
      'tok-pin',
      'tok-recent',
      'tok-aaa',
      'desc-hit',
    ]);
  });

  test('markUsed 自动清理超过 90 天的旧条目', () async {
    MemStore.install();
    var now = DateTime(2026, 1, 1);
    final prefs = SkillPrefs(clock: () => now);
    await prefs.markUsed('ancient');
    now = now.add(const Duration(days: 95));
    await prefs.markUsed('fresh');
    expect(prefs.lastUsed('ancient'), isNull);
    expect(prefs.lastUsed('fresh'), now);
  });
}
