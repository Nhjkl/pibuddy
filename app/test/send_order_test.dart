import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/models.dart';

import 'support/fake_server.dart';

void main() {
  initTestEnv();

  // 回归:懒创建期间连发第二条,原实现会再建一个会话(消息发散)。
  // 命令链 + _creating 后:第二条按排队处理,链轮到时并入同一会话,严格保序
  test('懒创建期间连发两条:只建一个会话,消息按序到达,第二条排队', () async {
    final messagePosts = <Map<String, dynamic>>[];
    var createGate = Completer<void>(); // 拖住第一次懒创建,制造竞态窗口

    final server = await FakeServer.start();
    addTearDown(server.close);
    server.routes['POST /api/sessions'] = (req, _) async {
      await createGate.future;
      await FakeServer.json(req, {'id': 's1'});
    };
    server.routes['POST /api/sessions/s1/message'] = (req, body) async {
      messagePosts.add(body);
      await FakeServer.json(req, {'queued': messagePosts.length > 1});
    };
    final c = ctrlFor(server);
    addTearDown(c.dispose);

    // 第一条:进入懒创建(被 gate 拖住)
    c.input.text = 'one';
    final f1 = c.send();
    // 第二条:create 还在途 → 必须按排队处理,不进气泡、不建第二个会话
    c.input.text = 'two';
    final f2 = c.send();
    expect(c.pendingQ, ['two']);
    expect(c.items.whereType<UserMsg>().map((m) => m.text), ['one']);

    createGate.complete();
    await f1;
    await f2;

    expect(server.bodiesFor('/api/sessions'), hasLength(1)); // 只建一个会话
    expect(messagePosts.map((m) => m['text']), ['one', 'two']); // 严格按序
    // 第二条 POST 返回 queued:true → 留在待发队列,轮到它才落气泡
    expect(c.pendingQ, ['two']);
    expect(c.items.whereType<ErrorMsg>(), isEmpty);
    expect(c.sessionId, 's1');
    expect(c.busy, isTrue);
  });

  // 回归:发送失败原实现 error() 会 busy=false,把正跑的任务误标完成;
  // 现在只标记该条消息+还原草稿,不动会话运行态
  test('发送失败只标记该条:busy 不受牵连,草稿还原可重发', () async {
    final server = await FakeServer.start();
    addTearDown(server.close);
    server.messageCode = 500;
    final c = ctrlFor(server);
    addTearDown(c.dispose);
    c.sessionId = 's1';
    c.busy = false;

    c.input.text = 'hello';
    await c.send();

    final bubble = c.items.whereType<UserMsg>().first;
    expect(bubble.failed, isTrue); // 单条失败标记
    expect(c.busy, isFalse); // 不误置运行态
    expect(c.items.whereType<ErrorMsg>(), isNotEmpty); // 有错误提示
    expect(c.input.text, 'hello'); // 草稿还原,可直接重发
  });
}
