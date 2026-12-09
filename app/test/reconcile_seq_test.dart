import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/models.dart';

import 'support/fake_server.dart';

/// 回归:快照与 SSE 的竞态。原实现先拉历史再订阅,订阅前的事件直接丢;
/// 现在先订阅(暂存)再拉快照,快照带 lastSeq,暂存事件按 seq 门统一应用:
/// seq≤lastSeq 的重放/旧事件丢弃,seq>lastSeq 的续接;快照里正在流式的
/// 半截消息标回 streaming,delta 续接不另起一条
void main() {
  initTestEnv();

  test('快照+seq 门:旧事件丢弃、新事件续接、流式消息接得上', () async {
    final server = await FakeServer.start();
    addTearDown(server.close);
    server
      ..holdEvents = true
      ..snapshot = {
        'messages': [
          {'role': 'user', 'text': 'q', 'ts': 1},
          {'role': 'assistant', 'text': 'par', 'ts': 2},
        ],
        'lastSeq': 7, // 快照覆盖到 seq 7
        'running': true, // 当前轮还在流式
        'queued': 0,
      };
    // 订阅即推 hello:本订阅起点 seq=5(快照 GET 在其后,会覆盖到 7)。
    // 不并进上面的级联:箭头函数的函数体会把后续的 .. 吸成它自己的级联
    server.sessionHello = (id) => {
      't': 'hello',
      'id': id,
      'busy': true,
      'queued': 0,
      'lastSeq': 5,
    };

    final c = ctrlFor(server);
    addTearDown(c.dispose);

    await c.useSession('s9', '旧会话');
    await Future<void>.delayed(const Duration(milliseconds: 100));

    // 快照对齐:半截消息已标回流式,busy 来自 hello
    expect(c.busy, isTrue);
    expect(c.items, hasLength(2));
    final a = c.items[1] as AssistantMsg;
    expect(a.text, 'par');
    expect(a.streaming, isTrue);

    // seq 3/7:已被快照覆盖 → 必须丢弃;seq 8:新事件 → 续接
    server.pushSession('s9', {'t': 'delta', 'text': 'X', 'seq': 3});
    server.pushSession('s9', {'t': 'delta', 'text': 'Y', 'seq': 7});
    server.pushSession('s9', {'t': 'delta', 'text': 'tial', 'seq': 8});
    await Future<void>.delayed(const Duration(milliseconds: 100));

    final after = c.items[1] as AssistantMsg;
    expect(after.text, 'partial'); // 'par' + 'tial',X/Y 被门掉
    expect(c.items, hasLength(2)); // 没有另起新气泡
  });
}
