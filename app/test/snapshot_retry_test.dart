import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/models.dart';

import 'support/fake_server.dart';

/// 回归:恢复期快照拉取失败(服务端卡顿/弱网,10s 超时×重试一次仍失败)后,
/// 原实现静默放弃 → transcript 永远空白且无提示(实机复现:跑 flutter test
/// 把事件循环饿死 58s,两次快照尝试双双超时)。现在按退避定时重拉直到成功,
/// 代际门保证旧尝试作废、重试窗口内的事件先暂存后按 seq 门统一应用。
void main() {
  initTestEnv();

  test('快照失败退避重试:前两次 500,第三次成功 → 历史最终加载', () async {
    final server = await FakeServer.start();
    addTearDown(server.close);
    server.holdEvents = true;
    server.sessionHello = (id) => {
      't': 'hello',
      'id': id,
      'busy': true,
      'queued': 0,
      'lastSeq': 5,
    };
    var messagesHits = 0;
    server.routes['GET /api/sessions/s9/messages'] = (req, _) async {
      messagesHits++;
      if (messagesHits <= 2) {
        // 前两次失败:500(ApiException 不走传输层重试,直接判定快照失败)
        await FakeServer.json(req, {'error': 'boom'}, status: 500);
        return;
      }
      await FakeServer.json(req, {
        'messages': [
          {'role': 'user', 'text': 'q', 'ts': 1},
          {'role': 'assistant', 'text': 'par', 'ts': 2},
        ],
        'lastSeq': 7,
        'running': true,
        'queued': 0,
      });
    };

    final c = ctrlFor(server);
    addTearDown(c.dispose);
    c.resyncBackoffMs = 50; // 测试提速:退避 50/100/200ms…

    await c.useSession('s9', '旧会话');

    // 首次失败后 items 为空,但重试已排上;轮询等待第三次成功
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (c.items.isEmpty && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    expect(messagesHits, greaterThanOrEqualTo(3)); // 确实重试过
    expect(c.items, hasLength(2));
    expect((c.items[1] as AssistantMsg).streaming, isTrue); // running 快照语义保持
    expect(c.busy, isTrue);
  });
}
