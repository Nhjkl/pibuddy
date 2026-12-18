import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/run_groups.dart';

import 'support/fake_server.dart';

// 运行分组纯函数:折叠条(_blocks())/抽屉(run_sheet.dart)共用的切分与
// 等接口判定。规则以这里为准,两处接入点不得再各自手写
void main() {
  tearDown(resetTestEnv);
  UserMsg u(String t) => UserMsg(t)..ts = 1;
  UserMsg steer(String t) => u(t)..steered = true;
  AssistantMsg done([String text = '']) => AssistantMsg(ts: 1)
    ..streaming = false
    ..text = text;

  test('runTurnsOf:普通 run 收齐到下一条开新轮的用户消息为止', () {
    final u1 = u('一'), u2 = u('二');
    final a0 = done('答0'), a1 = done('答1'), a2 = done('答2');
    final items = <ChatItem>[u1, a0, a1, u2, a2];
    final (:turns, :steers) = runTurnsOf(items, u1);
    expect(turns, [a0, a1]);
    expect(steers, isEmpty);
    expect(runTurnsOf(items, u2).turns, [a2]);
  });

  test('runTurnsOf:详细模式插话进 steers,插入位置 = 当时轮数', () {
    final u1 = u('一'), s1 = steer('插1'), s2 = steer('插2'), u2 = u('二');
    final a0 = done('答0'), a1 = done('答1');
    final items = <ChatItem>[u1, a0, s1, a1, s2, u2];
    final (:turns, :steers) = runTurnsOf(items, u1);
    expect(turns, [a0, a1]);
    // s1 挂在第 1 轮之前,s2 在全部轮次之后(turns.length)
    expect(steers, [(1, s1), (2, s2)]);
    // 锚点之前的 steered 消息不入别轮:u2 的新轮从它的下一条扫起
    final r2 = runTurnsOf(items, u2);
    expect(r2.turns, isEmpty);
    expect(r2.steers, isEmpty);
  });

  test('runTurnsOf:compact 模式插话自成一组,直接截断', () {
    final u1 = u('一'), s1 = steer('插'), u2 = u('二');
    final a0 = done('答0'), a1 = done('答1');
    final items = <ChatItem>[u1, a0, s1, a1, u2];
    final r = runTurnsOf(items, u1, compact: true);
    expect(r.turns, [a0]);
    expect(r.steers, isEmpty);
    // 对照:详细模式同序列插话归轮
    expect(runTurnsOf(items, u1).turns, [a0, a1]);
  });

  test('runTurnsOf:空 run——用户消息紧跟用户消息(含 run 已空时的插话)', () {
    final u1 = u('一'), u2 = u('二'), s1 = steer('插');
    var r = runTurnsOf(<ChatItem>[u1, u2], u1);
    expect(r.turns, isEmpty);
    expect(r.steers, isEmpty);
    // run 已空的插话不开轮也不挂 steers:空闲降级为普通发送
    r = runTurnsOf(<ChatItem>[u1, s1], u1);
    expect(r.turns, isEmpty);
    expect(r.steers, isEmpty);
  });

  test('lastRunUser:末条开新轮的用户消息;run 已空的插话(空闲降级)才算 last', () {
    final u1 = u('一'), u2 = u('二'), s1 = steer('插');
    final a0 = done();
    expect(lastRunUser(<ChatItem>[u1, a0, u2]), u2);
    // u2 之后还没落轮次,s1 是空闲降级:它开新轮,把「当前任务」抢过来
    expect(lastRunUser(<ChatItem>[u1, a0, u2, s1]), s1);
    // 对照:u2 之后已有轮次,s1 只是轮内插话,last 仍是 u2
    expect(lastRunUser(<ChatItem>[u1, a0, u2, done(), s1]), u2);
    expect(isLastRunUser(<ChatItem>[u1, a0, u2], u2), isTrue);
    expect(isLastRunUser(<ChatItem>[u1, a0, u2], u1), isFalse);
  });

  test('lastRunUser:compact 下 steered 一律开新轮', () {
    final u1 = u('一'), s1 = steer('插');
    final a0 = done();
    expect(lastRunUser(<ChatItem>[u1, a0, s1], compact: true), s1);
    expect(lastRunUser(<ChatItem>[u1, a0, s1]), u1); // 详细模式:插话不算
  });

  test('isRunWaiting 真值表', () {
    // live 是门槛:任务不在跑,其余再怎么收敛都不算等接口
    expect(isRunWaiting(live: false, turns: []), isFalse);
    expect(isRunWaiting(live: false, turns: [done('答')]), isFalse);
    // 还没有轮 = 初始等接口
    expect(isRunWaiting(live: true, turns: []), isTrue);
    // 末轮还在流式 = 在出字,不是等接口
    final streaming = AssistantMsg(ts: 1)..text = '写到一半';
    expect(isRunWaiting(live: true, turns: [streaming]), isFalse);
    // 末轮已结束且无工具在跑 = message_end 后等下一段
    expect(isRunWaiting(live: true, turns: [done('答')]), isTrue);
    // 末轮已结束但某工具还在跑 = 在干活,不是等接口(抽屉原先判错的情形)
    final a = done('答');
    a.tools.add(ToolItem(id: 't1', name: 'bash')..running = true);
    expect(isRunWaiting(live: true, turns: [a]), isFalse);
    // 更早轮次的工具在跑同样不算
    final b = done('答');
    b.tools.add(ToolItem(id: 't0', name: 'bash')..running = true);
    expect(isRunWaiting(live: true, turns: [b, done('答2')]), isFalse);
  });
}
