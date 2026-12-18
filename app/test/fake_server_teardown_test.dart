import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/fake_server.dart';

/// 回归:握手中途被客户端掐断的 SSE 连接不得卡死 [FakeServer.close]。
///
/// 场景:客户端发 GET /api/events,在响应字节被客户端读取之前就
/// `HttpClient.close(force: true)` 毁连(等价于产品侧 SSE cancel 与响应
/// 解析在并行全量跑时交错的竞态)。此时 dart:io 对服务端该 HttpResponse
/// 的 close() 会挂在 socket flush 上永不完成——旧版 close() 先逐条
/// response.close() 再 server.close(force:true),tearDown 曾因此卡死到
/// 测试 90s 超时(且仅并行全量跑可复现,单跑必过)。
/// 现版 close() 先 force 关服再扫尾,本测试若回归会以 30s 框架超时变红。
void main() {
  tearDown(resetTestEnv);
  initTestEnv();

  test('握手中途消失的 SSE 客户端不卡死 fake.close', () async {
    final fake = await FakeServer.start()
      ..holdEvents = true;
    final c = HttpClient();
    final req = await c.getUrl(
      Uri.parse('http://127.0.0.1:${fake.server.port}/api/events'),
    );
    final done = req.close();
    // 忙等 2ms:期间服务端完成请求登记与 hello flush,而客户端解析回调被
    // 挡在事件循环外(空闲等待会让客户端抢先解析完,构造不出僵尸形态)
    final sw = Stopwatch()..start();
    while (sw.elapsedMilliseconds < 2) {}
    // 服务端已登记(hits 里能看到请求)再毁连,保证僵尸形态成立
    await until(() => fake.hits.contains('GET /api/events'));
    c.close(force: true);
    try {
      await done.timeout(const Duration(seconds: 1));
    } catch (_) {}

    final t = Stopwatch()..start();
    await fake.close();
    expect(
      t.elapsedMilliseconds,
      lessThan(5000),
      reason: 'close() 挂在了握手中途毁连的僵尸响应上',
    );
  });
}
