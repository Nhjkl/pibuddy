import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

// 历史装载的容错:服务端历史里一条形状不对的消息(ts 是字符串、usage 非 Map、
// role 缺失等)只跳过该条并计数,不把整个 loadHistory/applySnapshot 炸成空会话
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  test('loadHistory:坏形状消息跳过不抛,好消息照常入列', () {
    final c = ChatController();
    addTearDown(c.dispose);
    c.loadHistory([
      {'role': 'user', 'text': 'hi', 'ts': 1},
      {'role': 'assistant', 'ts': 'oops', 'text': 'x'}, // ts 是字符串
      {'role': 'assistant', 'text': 'ok', 'ts': 3},
    ]);
    expect(c.items.length, 2);
    expect(c.transcript.skippedHistory, 1);
  });

  test('loadHistory:跨调用累加,好消息不加分', () {
    final c = ChatController();
    addTearDown(c.dispose);
    c.loadHistory([
      'not a map', // 非 Map:连 role 都没有
      {'role': 'assistant', 'ts': 1, 'usage': 'oops'}, // usage 非 Map
    ]);
    expect(c.transcript.skippedHistory, 2);
    c.loadHistory([
      {'role': 'user', 'text': 'hi', 'ts': 1},
    ]);
    expect(c.transcript.skippedHistory, 2); // loadHistory 自身不清零
  });

  test('applySnapshot:开头清零后重新计数', () {
    final c = ChatController();
    addTearDown(c.dispose);
    c.transcript.applySnapshot([
      {'role': 'user', 'ts': 'oops', 'text': 'x'}, // 坏
      {'role': 'user', 'text': 'hi', 'ts': 1}, // 好
    ], running: false);
    expect(c.transcript.skippedHistory, 1);
    expect(c.items.length, 1);
  });

  test('loadHistory:assistant 半途炸掉回滚本条新增的工具索引', () {
    final c = ChatController();
    addTearDown(c.dispose);
    c.loadHistory([
      // durationMs 非数已有 is num 守卫不炸;让第二条 toolCall 缺 id,
      // 在 t1 已登记进 _toolIdx、宿主还没入列的窗口里炸
      {
        'role': 'assistant',
        'ts': 1,
        'text': 'x',
        'toolCalls': [
          {'id': 't1', 'name': 'read', 'preview': 'p'},
          {'name': 'read'}, // 缺 id:c['id'] as String 炸
        ],
      },
      {'role': 'user', 'text': 'hi', 'ts': 2},
    ]);
    expect(c.transcript.skippedHistory, 1);
    expect(c.findTool('t1'), isNull); // 孤儿索引已回滚
    expect(c.items.length, 1); // 坏宿主不入列,好消息照常
  });
}
