import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';

import 'support/fake_server.dart';

/// / 联想列表只收启用且有效的 skill;skills_changed(管理页刚启停)作废 60s 缓存立即重拉
void main() {
  initTestEnv();

  test(
    'ensureSkills 过滤 enabled=false / valid=false;invalidateSkills 强制重拉',
    () async {
      final api = FakeApi()
        ..onGet = (p) => p == '/api/skills'
            ? {
                'skills': [
                  {
                    'name': 'on',
                    'description': '',
                    'enabled': true,
                    'valid': true,
                  },
                  {
                    'name': 'off',
                    'description': '',
                    'enabled': false,
                    'valid': true,
                  },
                  {
                    'name': 'broken',
                    'description': '',
                    'enabled': true,
                    'valid': false,
                  },
                  {
                    'name': 'legacy',
                    'description': '',
                  }, // 旧服务端:没 enabled/valid 字段 = 当启用
                ],
              }
            : <String, dynamic>{};
      final c = ChatController()..api = api;
      addTearDown(c.dispose);
      int skillGets() => api.gets.where((g) => g == '/api/skills').length;
      await c.ensureSkills();
      expect(c.skills.map((s) => s.name), ['on', 'legacy']);
      expect(c.skills.first.enabled, isTrue);

      await c.ensureSkills();
      expect(skillGets(), 1, reason: '60s 内不重拉');
      c.invalidateSkills();
      await c.ensureSkills();
      expect(skillGets(), 2);
    },
  );

  test('全局 SSE skills_changed → 联想列表重拉(不管 60s TTL)', () async {
    final fake = await FakeServer.start();
    fake.holdEvents = true;
    addTearDown(fake.close);
    fake.skills = [
      {'name': 'a', 'description': '', 'enabled': true},
    ];
    final c = ctrlFor(fake);
    addTearDown(c.dispose);
    await c.applySettings();
    expect(await until(() => c.gConnected), isTrue);
    await c.ensureSkills();
    expect(c.skills.map((s) => s.name), ['a']);
    expect(fake.hitsOf('GET', '/api/skills'), 1);

    fake.skills = [
      {'name': 'a', 'description': '', 'enabled': false}, // 管理页刚关掉
    ];
    fake.push({'t': 'skills_changed', 'cwd': c.settings.cwd});
    expect(
      await until(() => c.skills.isEmpty),
      isTrue,
      reason: '事件到达即作废缓存重拉,关掉的 skill 从联想里消失',
    );
    expect(fake.hitsOf('GET', '/api/skills'), 2);
  });
}
