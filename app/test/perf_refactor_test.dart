import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  // 工具索引:toolResult 结果落到对应工具(findTool O(1),长历史装载不再 O(n²))
  test('loadHistory:toolResult 挂回对应工具,乱序也能对上', () {
    final c = ChatController();
    addTearDown(c.dispose);
    c.loadHistory([
      {'role': 'user', 'text': 'hi', 'ts': 1},
      {
        'role': 'assistant',
        'text': '',
        'thinking': '',
        'ts': 2,
        'toolCalls': [
          {'id': 't1', 'name': 'bash', 'preview': 'ls'},
          {'id': 't2', 'name': 'read', 'preview': 'a.dart'},
        ],
      },
      // 故意乱序:t2 先回
      {
        'role': 'toolResult',
        'toolCallId': 't2',
        'text': 'file content',
        'isError': false,
      },
      {
        'role': 'toolResult',
        'toolCallId': 't1',
        'text': 'ok',
        'isError': false,
      },
    ]);
    expect(c.findTool('t2')?.result, 'file content');
    expect(c.findTool('t1')?.result, 'ok');
    expect(c.findTool('t2')?.running, false);
    expect(c.findTool('t1')?.name, 'bash');
  });

  // 工具结果图片:服务端只报 imgs 数量,客户端挂到 ToolItem(字节按需 /api/toolimg 拉)
  test('loadHistory/SSE:toolResult 带 imgs 落到 ToolItem.imgs,缺省为 0', () {
    final c = ChatController();
    addTearDown(c.dispose);
    c.loadHistory([
      {'role': 'user', 'text': 'hi', 'ts': 1},
      {
        'role': 'assistant',
        'text': '',
        'ts': 2,
        'toolCalls': [
          {'id': 'p1', 'name': 'shot', 'preview': 'screenshot'},
        ],
      },
      {
        'role': 'toolResult',
        'toolCallId': 'p1',
        'text': 'done',
        'isError': false,
        'imgs': 2,
      },
    ]);
    expect(c.findTool('p1')?.imgs, 2);
  });

  test('newSession 清空工具索引,旧 id 查不到', () async {
    final c = ChatController();
    c.api = Api(c.settings.serverUrl, c.settings.token);
    addTearDown(c.dispose);
    c.loadHistory([
      {'role': 'user', 'text': 'hi', 'ts': 1},
      {
        'role': 'assistant',
        'text': 'done',
        'thinking': '',
        'ts': 2,
        'toolCalls': [
          {'id': 't1', 'name': 'bash', 'preview': 'ls'},
        ],
      },
    ]);
    expect(c.findTool('t1'), isNotNull);
    await c.newSession();
    expect(c.findTool('t1'), isNull);
    expect(c.items, isEmpty);
  });

  // SSE 路径同样走索引:tool_begin 入索引,tool_end 找得到并停转
  test('onEvent:tool_begin 入索引,tool_end 停转', () {
    final c = ChatController();
    addTearDown(c.dispose);
    c.onEvent({'t': 'busy'});
    c.onEvent({
      't': 'tool_begin',
      'id': 'x1',
      'name': 'bash',
      'title': 'bash ls',
      'preview': 'ls -la',
    });
    expect(c.findTool('x1')?.running, true);
    expect(c.findTool('x1')?.preview, 'ls -la');
    c.onEvent({'t': 'tool_end', 'id': 'x1'});
    expect(c.findTool('x1')?.running, false);
  });

  // 历史里的插话:steer:true → steered(时间轴内展示),普通消息不受影响
  test('loadHistory:user 消息带 steer 标记 steered', () {
    final c = ChatController();
    addTearDown(c.dispose);
    c.loadHistory([
      {'role': 'user', 'text': '进度?', 'ts': 1, 'steer': true},
      {'role': 'user', 'text': '普通消息', 'ts': 2},
    ]);
    expect((c.items[0] as UserMsg).steered, true);
    expect((c.items[1] as UserMsg).steered, false);
  });
}
