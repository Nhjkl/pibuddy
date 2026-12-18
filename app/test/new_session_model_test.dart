import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('新开会话:curModel/curThink 暂存到 pending 并清空会话态', () async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.api = Api(c.settings.serverUrl, c.settings.token);
    c.curModel = 'kimi/k3';
    c.curThink = 'high';
    c.thinkLevels = ['off', 'high'];

    await c.newSession();

    expect(c.sessionId, isNull);
    expect(c.curModel, isNull); // 残留值清掉,否则遮住新选择
    expect(c.pendingModel, 'kimi/k3'); // chip 仍显示最近使用
    expect(c.curThink, isNull);
    expect(c.pendingThink, 'high');
    expect(c.thinkLevels, isEmpty);
  });

  test('空态选模型:写入 pendingModel(首条消息发送时才落到服务端会话)', () async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.api = Api(c.settings.serverUrl, c.settings.token);
    await c.newSession();

    await c.pickModel('bigmodel/glm-5.3');

    expect(c.sessionId, isNull);
    expect(c.pendingModel, 'bigmodel/glm-5.3');
    expect(c.curModel, isNull);
  });

  test('新会话保留已有 pendingModel(??= 语义,不覆盖更早的选择)', () async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.api = Api(c.settings.serverUrl, c.settings.token);
    c.pendingModel = 'kimi/k3-256k';
    c.curModel = 'kimi/k3';

    await c.newSession();

    expect(c.pendingModel, 'kimi/k3-256k'); // 用户显式选择优先于残留会话态
  });
}
