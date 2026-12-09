import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';

import 'support/fake_server.dart';

// 新会话发首条消息(懒创建路径):
// 1) 用户气泡不能被 useSession 清掉再重加(屏幕闪烁根因)
// 2) 新会话前选的模型必须真正 POST 给服务端(v1.1.7 回归:useSession 清 pending 后 send 才读)
// 3) keepLocal 不回拉空历史(GET /messages 不应出现)
void main() {
  initTestEnv();

  test('首发懒创建:气泡同一实例不闪、pendingModel 落到服务端、不拉历史', () async {
    final modelPosts = <Map<String, dynamic>>[];
    UserMsg? bubbleAtCreate; // POST /api/sessions 到达 stub 时本地已有的气泡
    final server = await FakeServer.start();
    addTearDown(server.close);
    server.unknownStatus = 404; // 懒创建只允许这几条路径,别的都是 bug
    late final ChatController c;
    server.routes['POST /api/sessions'] = (req, _) async {
      bubbleAtCreate = c.items.isEmpty ? null : c.items.first as UserMsg;
      await FakeServer.json(req, {'id': 's1'});
    };
    server.routes['POST /api/sessions/s1/model'] = (req, body) async {
      modelPosts.add(body);
      await FakeServer.json(req, {'id': body['id']});
    };
    c = ctrlFor(server);
    addTearDown(c.dispose);
    c.pendingModel = 'm2';
    c.input.text = 'hello';
    final ok = await c.send();
    expect(ok, isTrue);

    // 气泡闪没:旧流程 useSession 清空后重新 add,实例是新的;新流程必须同一实例
    expect(bubbleAtCreate, isNotNull);
    expect(c.items, hasLength(1));
    final after = c.items.first as UserMsg;
    expect(after.text, 'hello');
    expect(identical(after, bubbleAtCreate), isTrue);
    // v1.1.7 回归:pendingModel 必须发到服务端
    expect(modelPosts.map((m) => m['id']), contains('m2'));
    expect(c.curModel, 'm2');
    // keepLocal:不回拉历史
    expect(server.hits.where((h) => h.contains('/messages')), isEmpty);
    expect(c.sessionId, 's1');
  });

  // 反向验证:普通进入已有会话(keepLocal=false)仍清 transcript 并拉历史
  test('useSession 默认路径仍清空并拉历史', () async {
    final server = await FakeServer.start();
    addTearDown(server.close);
    server.snapshot = {
      'messages': [
        {'role': 'user', 'text': 'old', 'ts': 1},
      ],
    };
    final c = ctrlFor(server);
    addTearDown(c.dispose);
    c.items.add(UserMsg('local', ts: 1));
    c.pendingModel = 'mKeep';
    await c.useSession('s9', '旧会话');
    expect(server.hits.where((h) => h.contains('/messages')), isNotEmpty);
    expect(c.items, hasLength(1));
    expect((c.items.first as UserMsg).text, 'old'); // 本地气泡被服务端历史替换
    expect(c.pendingModel, isNull); // 旧会话以自身配置为准
  });
}
