import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/notices.dart';

import 'package:pibuddy_app/store.dart';

import 'support/fake_server.dart';
import 'support/prefs.dart';

/// 任务完成通知托盘(notices.dart + chat_controller 接线):
/// task_done 入列/合并/置顶,当前会话仅后台收尾才记(但前后台都推 seen),
/// 进会话/左滑/全部已读清掉,持久化按服务器隔离,上限与过期由 decodeNotices 兜底
void main() {
  initTestEnv();

  late FakeServer fake;
  setUp(() async {
    fake = await FakeServer.start();
    fake.holdEvents = true; // 全局流 + 会话流都保持打开
  });
  tearDown(() => fake.close());

  ChatController mk() => ctrlFor(fake)..settings.cwd = '/w';

  test('task_done 入托盘;同会话合并置顶计数,不同会话另起一条', () async {
    final c = mk();
    addTearDown(c.dispose);
    await c.applySettings(); // 启动路径:建 Api + 订阅全局流 + 换载托盘
    expect(await until(() => c.gConnected), isTrue);

    fake.push({
      't': 'task_done',
      'id': 's9',
      'name': '编译修复',
      'cwd': '/home/u/proj',
      'path': '/home/u/proj/s9.jsonl',
    });
    expect(await until(() => c.notices.isNotEmpty), isTrue);
    final e = c.notices.single;
    expect(e.sid, 's9');
    expect(e.name, '编译修复');
    expect(e.cwd, '/home/u/proj');
    expect(e.path, '/home/u/proj/s9.jsonl');
    expect(e.count, 1);
    expect(c.noticeTotal, 1);

    fake.push({
      't': 'task_done',
      'id': 's9',
      'name': '编译修复',
      'cwd': '/home/u/proj',
    });
    expect(await until(() => c.noticeTotal == 2), isTrue);
    expect(c.notices.length, 1, reason: '同会话多次跑完合并为一条');
    expect(c.notices.single.count, 2);

    fake.push({'t': 'task_done', 'id': 's10', 'name': '后台会话B', 'cwd': '/w2'});
    expect(await until(() => c.notices.length == 2), isTrue);
    expect(c.notices.first.sid, 's10', reason: '最新完成的排最上');
  });

  test('aborted 透传;同会话再次完成时以最后状态为准', () async {
    final c = mk();
    addTearDown(c.dispose);
    await c.applySettings();
    expect(await until(() => c.gConnected), isTrue);

    fake.push({
      't': 'task_done',
      'id': 'sa',
      'name': 'X',
      'cwd': '/w',
      'aborted': true,
    });
    expect(await until(() => c.notices.isNotEmpty), isTrue);
    expect(c.notices.single.aborted, isTrue);

    fake.push({'t': 'task_done', 'id': 'sa', 'name': 'X', 'cwd': '/w'});
    expect(await until(() => c.noticeTotal == 2), isTrue);
    expect(c.notices.single.aborted, isFalse, reason: '最近一次收尾状态覆盖');
  });

  test('当前会话收尾:不在前台才记托盘;人点进该会话时未读就地清掉', () async {
    final c = mk();
    addTearDown(c.dispose);
    await c.useSession('s7', '当前'); // 先进会话,再订阅全局流
    await c.applySettings();
    expect(await until(() => c.gConnected), isTrue);

    final binding = WidgetsBinding.instance;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    fake.pushSession('s7', {'t': 'done'});
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(c.notices, isEmpty, reason: '前台收尾全程看着,不记托盘');

    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    fake.pushSession('s7', {'t': 'done'});
    expect(await until(() => c.notices.isNotEmpty), isTrue);
    final e = c.notices.single;
    expect(e.sid, 's7');
    expect(e.name, '当前');
    expect(e.cwd, '/w', reason: 'cwd 兜底取当前工作目录');

    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await c.useSession('s7', '当前');
    expect(c.notices, isEmpty, reason: '进入该会话时它的未读通知清掉');
    final p = Store.instance as MemStore;
    expect(
      await until(() => p[K.notices(fake.baseUrl)] == '[]'),
      isTrue,
      reason: '清除要落盘',
    );
  });

  test('前台看着当前会话收尾:seen 同步推进,切走后扫描不再报成未读', () async {
    final t0 = DateTime.now().millisecondsSinceEpoch - 60000; // 排除客户端钟更早的巧合
    final c = mk();
    addTearDown(c.dispose);
    await c.useSession('s7', '当前');
    await c.applySettings();
    expect(await until(() => c.gConnected), isTrue);
    WidgetsBinding.instance.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

    // 新服务端:done 带 at/aborted(与 jsonl 标记行同源),seen 按服务端时钟推进
    fake.pushSession('s7', {'t': 'done', 'at': t0, 'aborted': true});
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(c.notices, isEmpty, reason: '前台全程看着,不记托盘');
    fake.sessions.add({
      'id': 's7',
      'name': '当前',
      'cwd': '/w',
      'settledAt': t0,
      'running': false,
    });
    await c.useSession('s8', '别处'); // 人切走了
    await c.debugSweepUnread();
    expect(c.notices, isEmpty, reason: '亲眼看着跑完的会话不该再报未读');

    // 老服务端:done 不带 at → 用客户端钟(+估计钟差)推进 seen,同样不重报
    final t1 = DateTime.now().millisecondsSinceEpoch;
    fake.pushSession('s8', {'t': 'done'});
    await Future<void>.delayed(const Duration(milliseconds: 300));
    fake.sessions.add({
      'id': 's8',
      'name': '别处',
      'cwd': '/w',
      'settledAt': t1,
      'running': false,
    });
    await c.useSession('s7', '当前');
    await c.debugSweepUnread();
    expect(c.notices, isEmpty, reason: '无 at 时也不能让下次扫描把它捞回来');
  });

  test('点当前会话的托盘条目:不跳转但视为看过,清掉且扫描不重报', () async {
    final t0 = DateTime.now().millisecondsSinceEpoch - 60000;
    final c = mk();
    addTearDown(c.dispose);
    await c.useSession('s7', '当前');
    await c.applySettings();
    expect(await until(() => c.gConnected), isTrue);

    // 后台收尾入托盘;回到前台时人还在这个会话里,托盘里却是它
    WidgetsBinding.instance.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    fake.pushSession('s7', {'t': 'done', 'at': t0});
    expect(await until(() => c.notices.length == 1), isTrue);
    WidgetsBinding.instance.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

    await c.openSession(sid: 's7', cwd: '/w');
    expect(c.notices, isEmpty, reason: '点它 = 看过,不能因为「已在会话里」就什么都不做');

    // 列表拿不到 settledAt(老服务端/标记缺失)也不该被扫描捞回:seen 以托盘条目时钟为地板
    fake.sessions.add({'id': 's7', 'name': '当前', 'cwd': '/w', 'settledAt': t0, 'running': false});
    await c.useSession('s8', 'x');
    await c.debugSweepUnread();
    expect(c.notices, isEmpty);
  });

  test('托盘持久化:每条变化即落盘,清空由单条/全部已读承担;重启换载回来', () async {
    final c1 = mk();
    addTearDown(c1.dispose);
    await c1.applySettings();
    expect(await until(() => c1.gConnected), isTrue);
    fake.push({'t': 'task_done', 'id': 's9', 'name': 'A', 'cwd': '/w'});
    fake.push({'t': 'task_done', 'id': 's10', 'name': 'B', 'cwd': '/w2'});
    expect(await until(() => c1.notices.length == 2), isTrue);

    final p = Store.instance as MemStore;
    expect(
      decodeNotices(p[K.notices(fake.baseUrl)]).length,
      2,
      reason: '每条变化即持久化',
    );

    // 面板只读不清托盘;单条已读语义见 markNoticeRead 用例
    expect(c1.notices.length, 2, reason: '打开面板不再取走托盘');

    // 清空场景改由「全部已读」承担:单条清空后继续收事件照常入列并落盘
    c1.markNoticeRead('s9', c1.notices.where((n) => n.sid == 's9').first.ts);
    expect(c1.notices.length, 1);
    expect(
      await until(() => decodeNotices(p[K.notices(fake.baseUrl)]).length == 1),
      isTrue,
    );
  });

  test('换控制器重启:从存储换载,保持新→旧序', () async {
    final c1 = mk();
    await c1.applySettings();
    expect(await until(() => c1.gConnected), isTrue);
    fake.push({'t': 'task_done', 'id': 's9', 'name': 'A', 'cwd': '/w'});
    fake.push({'t': 'task_done', 'id': 's10', 'name': 'B', 'cwd': '/w2'});
    expect(await until(() => c1.notices.length == 2), isTrue);
    c1.dispose();

    final c2 = mk();
    addTearDown(c2.dispose);
    await c2.applySettings();
    expect(await until(() => c2.notices.length == 2), isTrue, reason: '重启后换载');
    expect(c2.notices.map((n) => n.sid), ['s10', 's9'], reason: '保持新→旧序');
  });

  test('上限 $noticeMax 条:超量丢最旧', () async {
    final c = mk();
    addTearDown(c.dispose);
    await c.applySettings();
    expect(await until(() => c.gConnected), isTrue);
    for (var i = 1; i <= 55; i++) {
      fake.push({'t': 'task_done', 'id': 't$i', 'name': 'T$i', 'cwd': '/w'});
    }
    expect(await until(() => c.notices.any((n) => n.sid == 't55')), isTrue);
    expect(c.notices.length, noticeMax);
    expect(c.notices.any((n) => n.sid == 't1'), isFalse, reason: '最旧的被挤掉');
    expect(c.notices.first.sid, 't55');
    expect(c.notices.last.sid, 't6', reason: 't55..t6 共 $noticeMax 条');
  });

  test('decodeNotices:坏 JSON/坏条目跳过,过期丢弃,超量截断,空名兜底', () {
    final now = DateTime.now().millisecondsSinceEpoch;
    final old = now - const Duration(days: 8).inMilliseconds;
    final list = decodeNotices(
      jsonEncode([
        {'sid': 'old', 'cwd': '/w', 'name': 'N', 'ts': old},
        {'bad': 1},
        {'sid': 'ok', 'cwd': '/w', 'ts': now},
      ]),
    );
    expect(list.length, 1);
    expect(list.single.sid, 'ok');
    expect(list.single.name, '后台会话');

    final capped = decodeNotices(
      jsonEncode([
        for (var i = 0; i < noticeMax + 5; i++)
          {'sid': 'm$i', 'cwd': '/w', 'ts': now - i},
      ]),
    );
    expect(capped.length, noticeMax);
    expect(capped.first.sid, 'm0', reason: '按时间新→旧排序后截断');
    expect(capped.last.sid, 'm${noticeMax - 1}');

    expect(decodeNotices(null), isEmpty);
    expect(decodeNotices(''), isEmpty);
    expect(decodeNotices('not-json'), isEmpty);
    expect(decodeNotices('{"a":1}'), isEmpty);
  });

  test('冷启动账本:首轮扫描建基线不报未读;新收尾报未读且不重复计数', () async {
    final t0 = DateTime.now().millisecondsSinceEpoch;
    fake.sessions.add({
      'id': 's1',
      'name': 'A',
      'cwd': '/w',
      'path': '/w/s1.jsonl',
      'settledAt': t0,
      'running': false,
    });
    final c = mk();
    addTearDown(c.dispose);
    await c.applySettings(); // 启动即基线扫描
    final p = Store.instance as MemStore;
    expect(
      await until(() => p[K.seen(fake.baseUrl)] != null),
      isTrue,
      reason: '基线落盘',
    );
    expect(c.notices, isEmpty, reason: '基线轮只建账不报未读');

    // App 关着期间任务收尾:settledAt 前进 → 扫描报未读
    fake.sessions[0]['settledAt'] = t0 + 1000;
    await c.debugSweepUnread();
    expect(c.notices.single.sid, 's1');
    expect(c.notices.single.ts, t0 + 1000);

    // 再扫一次:托盘已有同会话同收尾 → 不重复计数
    await c.debugSweepUnread();
    expect(c.noticeTotal, 1);
  });

  test('task_done 事件带 at 推进 seen:随后的扫描不重复报同一条', () async {
    final c = mk();
    addTearDown(c.dispose);
    await c.applySettings();
    expect(await until(() => c.gConnected), isTrue);
    final t0 = DateTime.now().millisecondsSinceEpoch;
    fake.push({
      't': 'task_done',
      'id': 's2',
      'name': 'B',
      'cwd': '/w',
      'at': t0,
    });
    expect(await until(() => c.noticeTotal == 1), isTrue);

    fake.sessions.add({
      'id': 's2',
      'name': 'B',
      'cwd': '/w',
      'settledAt': t0,
      'running': false,
    });
    await c.debugSweepUnread();
    expect(c.noticeTotal, 1, reason: '事件已推 seen,扫描不再报');
  });

  test('running 行跳过;进会话推 seen 后不再报', () async {
    final t0 = DateTime.now().millisecondsSinceEpoch;
    fake.sessions.add({
      'id': 's3',
      'name': 'R',
      'cwd': '/w',
      'settledAt': t0 + 9000,
      'running': true,
    });
    fake.sessions.add({
      'id': 's4',
      'name': 'D',
      'cwd': '/w',
      'settledAt': t0,
      'running': false,
    });
    final c = mk();
    addTearDown(c.dispose);
    await c.applySettings(); // 基线:两个都写 seen,不报
    final p = Store.instance as MemStore;
    expect(await until(() => p[K.seen(fake.baseUrl)] != null), isTrue);
    expect(c.notices, isEmpty);

    fake.sessions[0]
      ..['running'] = false
      ..['settledAt'] = t0 + 10000;
    await c.debugSweepUnread();
    expect(c.notices.single.sid, 's3', reason: '收尾后不再是 running,报未读');

    // 人进 s3:settledAt 透传推 seen + 未读就地清,后续扫描不再报
    await c.useSession('s3', 'R', cwd: '/w', settledAt: t0 + 10000);
    expect(c.notices, isEmpty);
    await c.debugSweepUnread();
    expect(c.notices, isEmpty, reason: 'seen 已推进');
  });

  test('decodeSeen/encodeSeen:坏输入兜底,超量丢最旧', () {
    expect(decodeSeen(null), isEmpty);
    expect(decodeSeen(''), isEmpty);
    expect(decodeSeen('bad'), isEmpty);
    expect(decodeSeen('[1]'), isEmpty);
    final m = decodeSeen(jsonEncode({'a': 1, 'x': 0, '': 2, 'b': 2}));
    expect(m, {'a': 1, 'b': 2}, reason: '空键/非正数跳过');

    final big = {for (var i = 0; i < seenMax + 5; i++) 's$i': 1000 + i};
    final back = decodeSeen(encodeSeen(big));
    expect(back.length, seenMax);
    expect(back.containsKey('s0'), isFalse, reason: 'value 最小者被丢');
    expect(back['s${seenMax + 4}'], 1000 + seenMax + 4);
  });

  test('单条/全部已读:推 seen,扫描不重报', () async {
    final t0 = DateTime.now().millisecondsSinceEpoch;
    fake.sessions.add({
      'id': 's1',
      'name': 'A',
      'cwd': '/w',
      'settledAt': t0,
      'running': false,
    });
    final c = mk();
    addTearDown(c.dispose);
    await c.applySettings();
    final p0 = Store.instance as MemStore;
    expect(
      await until(() => p0[K.seen(fake.baseUrl)] != null),
      isTrue,
      reason: '等基线扫描完成(否则 _sweeping 会拆掉强制扫描)',
    );
    fake.sessions[0]['settledAt'] = t0 + 1000;
    await c.debugSweepUnread();
    expect(c.notices.single.sid, 's1');

    // 左滑单条已读 → 再扫不重报(seen 已推进)
    c.markNoticeRead('s1', t0 + 1000);
    expect(c.notices, isEmpty);
    await c.debugSweepUnread();
    expect(c.notices, isEmpty, reason: '已读过的收尾不再报');

    // 两条未读 → 全部已读 → 再扫不重报
    fake.sessions.add({
      'id': 's2',
      'name': 'B',
      'cwd': '/w',
      'settledAt': t0 + 2000,
      'running': false,
    });
    await c.debugSweepUnread();
    expect(c.notices.length, 1); // 只有 s2:s1 的收尾已看过
    fake.sessions[0]['settledAt'] = t0 + 3000;
    await c.debugSweepUnread();
    expect(c.notices.length, 2);

    c.markAllNoticesRead();
    expect(c.notices, isEmpty);
    await c.debugSweepUnread();
    expect(c.notices, isEmpty, reason: '全部已读后扫描不重报');
  });
}
