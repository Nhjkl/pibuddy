import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';

import 'support/fake_server.dart';

/// 回归:stop() 原实现不看服务端状态直接 _finishTurn——
/// 服务端把队列消息重排续跑时,客户端却显示已完成,后续消息丢气泡。
/// 现在 abort 响应带 requeued:>0 保持运行态并对齐队列数
void main() {
  initTestEnv();

  /// abort 回 requeued;带 [failStatus] 则回该状态码 + 'boom'(错误 body 不是 JSON)。
  /// 其余路径走 fixture 默认(SSE 401 立断、别的回 {})
  Future<FakeServer> stub(int requeued, {int? failStatus}) async {
    final server = await FakeServer.start();
    server.routes['POST /api/sessions/s1/abort'] = (req, _) async {
      if (failStatus != null) {
        req.response.statusCode = failStatus;
        req.response.write('boom');
        await req.response.close();
      } else {
        await FakeServer.json(req, {'requeued': requeued});
      }
    };
    return server;
  }

  ChatController ctrl(FakeServer server) => ctrlFor(server)
    ..sessionId = 's1'
    ..busy = true;

  test('stop:服务端 requeued=1 → 保持运行态并对齐队列数', () async {
    final server = await stub(1);
    addTearDown(server.close);
    final c = ctrl(server);
    addTearDown(c.dispose);

    await c.stop();

    expect(server.hitsOf('POST', '/api/sessions/s1/abort'), 1);
    expect(c.busy, isTrue); // 队列还有活:保持运行态
    expect(c.queueN, 1); // 与服务端队列对齐
    expect(c.items.whereType<ErrorMsg>(), isEmpty);
  });

  test('stop:requeued=0 → 收敛运行态', () async {
    final server = await stub(0);
    addTearDown(server.close);
    final c = ctrl(server);
    addTearDown(c.dispose);

    await c.stop();

    expect(server.hitsOf('POST', '/api/sessions/s1/abort'), 1);
    expect(c.busy, isFalse);
  });

  test('stop:请求失败只报错,busy 不动', () async {
    final server = await stub(0, failStatus: 500);
    addTearDown(server.close);
    final c = ctrl(server);
    addTearDown(c.dispose);

    await c.stop();

    expect(server.hitsOf('POST', '/api/sessions/s1/abort'), 1);
    expect(c.busy, isTrue); // 终止失败不误标完成
    expect(c.items.whereType<ErrorMsg>(), isNotEmpty);
  });
}
