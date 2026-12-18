import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/settings.dart';

import 'support/fake_server.dart';

WorkspaceInfo ws(String cwd, {int modified = 0, int sessionCount = 1}) =>
    WorkspaceInfo(
      cwd: cwd,
      name: cwd.split('/').last,
      parent: '/x',
      modified: modified,
      sessionCount: sessionCount,
    );

void main() {
  tearDown(resetTestEnv);
  test('置顶按 pins 顺序排最前,其余按最近会话时间倒序', () {
    final list = [
      ws('/a', modified: 3),
      ws('/b', modified: 2),
      ws('/c', modified: 1),
    ];
    final out = orderWorkspaces(list, ['/c', '/a'], []);
    expect(out.map((w) => w.cwd).toList(), ['/c', '/a', '/b']);
  });

  test('recent 次于置顶、按客户端切换顺序', () {
    final list = [
      ws('/a', modified: 1),
      ws('/b', modified: 9),
      ws('/r1'),
      ws('/r2'),
      ws('/c', modified: 5),
    ];
    final out = orderWorkspaces(list, [], ['/r2', '/r1']);
    expect(out.map((w) => w.cwd).toList(), ['/r2', '/r1', '/b', '/c', '/a']);
  });

  test('同 cwd 只保留一条,pins 与 recent 重复引用不重复输出', () {
    final list = [ws('/a', modified: 1), ws('/a', modified: 2), ws('/b')];
    final out = orderWorkspaces(list, ['/a'], ['/a']);
    expect(out.map((w) => w.cwd).toList(), ['/a', '/b']);
  });

  test('pins/recent 里没有的条目沉底,空列表不炸', () {
    expect(orderWorkspaces([], [], []), isEmpty);
    final out = orderWorkspaces([ws('/a')], ['/gone'], ['/nope']);
    expect(out.map((w) => w.cwd).toList(), ['/a']);
  });

  test('ServerProfile.fromJson 容忍缺字段(老配置升级)', () {
    final p = ServerProfile.fromJson({'id': 'x'});
    expect(p.recentCwds, isEmpty);
    expect(p.lastSession, isEmpty);
    final q = ServerProfile.fromJson({
      'id': 'x',
      'recentCwds': ['/a', 42, '/b'],
      'lastSession': {'/a': '/p/a.jsonl', 'bad': 3},
    });
    expect(q.recentCwds, ['/a', '/b']);
    expect(q.lastSession, {'/a': '/p/a.jsonl'});
  });
}
