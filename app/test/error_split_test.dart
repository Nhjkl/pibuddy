import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/models.dart';

import 'support/fake_server.dart';

void main() {
  initTestEnv();

  /// [method] [path] 回 500 + 'boom'(错误响应的 body 往往不是 JSON);
  /// 其余路径走 fixture 默认(SSE 401 立断、别的回 {})
  Future<FakeServer> _stub500(String method, String path) async {
    final server = await FakeServer.start();
    server.routes['$method $path'] = (req, _) async {
      req.response.statusCode = 500;
      req.response.write('boom');
      await req.response.close();
    };
    return server;
  }

  // 回归:命令失败(切模型 500)原实现走 error() → busy=false,
  // 正在跑的任务被误标完成。commandError 只报错,运行态保持
  test('pickModel 失败只报错:busy 保持 true', () async {
    final server = await _stub500('POST', '/api/sessions/s1/model');
    addTearDown(server.close);
    final c = ctrlFor(server);
    addTearDown(c.dispose);
    c.sessionId = 's1';
    c.busy = true;

    await c.pickModel('m2');

    expect(c.busy, isTrue); // 不被误置
    expect(c.items.whereType<ErrorMsg>(), isNotEmpty);
    expect(c.curModel, isNull); // 失败不采纳
  });

  test('pickThink 失败只报错:busy 保持 true', () async {
    final server = await _stub500('POST', '/api/sessions/s1/thinking');
    addTearDown(server.close);
    final c = ctrlFor(server);
    addTearDown(c.dispose);
    c.sessionId = 's1';
    c.busy = true;

    await c.pickThink('high');

    expect(c.busy, isTrue);
    expect(c.items.whereType<ErrorMsg>(), isNotEmpty);
  });

  test('撤回排队消息失败:回填原位+报错,busy 不动', () async {
    final server = await _stub500('DELETE', '/api/sessions/s1/queue');
    addTearDown(server.close);
    final c = ctrlFor(server);
    addTearDown(c.dispose);
    c.sessionId = 's1';
    c.busy = true;
    c.pendingQ.add('queued-msg');

    await c.unqueue(0);

    expect(c.pendingQ, ['queued-msg']); // 失败回填
    expect(c.busy, isTrue);
    expect(c.items.whereType<ErrorMsg>(), isNotEmpty);
  });
}
