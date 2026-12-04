import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/ui_request_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 进程内假 Api:widget 测试不走真 socket(testWidgets FakeAsync 区真 socket
/// 不可靠,见 workspace_sheet_test 同款注释)。只录 post/get。
class _FakeApi extends Api {
  _FakeApi(super.s);

  final posts = <String, Map<String, dynamic>>{};

  @override
  Future<Map<String, dynamic>> post(String path,
      [Map<String, dynamic>? body]) async {
    posts[path] = body ?? {};
    return {'ok': true};
  }

  @override
  Future<Map<String, dynamic>> get(String path,
      [Map<String, String>? q]) async {
    return {'messages': <Map<String, dynamic>>[]};
  }
}

_FakeApi _apiOf(ChatController c) => c.api as _FakeApi;

Future<ChatController> _pumpCard(
  WidgetTester tester,
  UiRequest? req,
) async {
  SharedPreferences.setMockInitialValues({});
  final api = _FakeApi(Settings(serverUrl: 'http://x', token: 't'));
  final c = ChatController();
  addTearDown(c.dispose);
  c.api = api;
  c.sessionId = 's1';
  c.pendingUi = req; // null 时卡片收缩为空
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: ListenableBuilder(
          listenable: c,
          builder: (_, __) => SingleChildScrollView(
            child: UiRequestCard(c),
          ),
        ),
      ),
    ),
  );
  return c;
}

void main() {
  testWidgets('confirm 卡片:标题+摘要+允许→confirmed:true+摘卡', (tester) async {
    final c = await _pumpCard(
      tester,
      const UiRequest(
        id: 'r1',
        kind: 'confirm',
        title: 'bash',
        message: 'echo hi\n工作目录 /tmp',
      ),
    );
    expect(find.text('bash'), findsOneWidget);
    expect(find.text('echo hi\n工作目录 /tmp'), findsOneWidget);

    await tester.tap(find.text('允许'));
    await tester.pump();
    final post = _apiOf(c).posts['/api/sessions/s1/ui_response'];
    expect(post, {'id': 'r1', 'confirmed': true});
    expect(c.pendingUi, isNull);
    expect(find.text('允许'), findsNothing);
  });

  testWidgets('confirm 拒绝→confirmed:false', (tester) async {
    final c = await _pumpCard(
      tester,
      const UiRequest(id: 'r2', kind: 'confirm', title: 'edit'),
    );
    await tester.tap(find.text('拒绝'));
    await tester.pump();
    expect(_apiOf(c).posts['/api/sessions/s1/ui_response'],
        {'id': 'r2', 'confirmed': false});
    expect(c.pendingUi, isNull);
  });

  testWidgets('select 卡片:候选项胶囊,点选即应答 value', (tester) async {
    final c = await _pumpCard(
      tester,
      const UiRequest(
        id: 'r3',
        kind: 'select',
        title: '选择',
        options: ['方案 A', '方案 B'],
      ),
    );
    await tester.tap(find.text('方案 A'));
    await tester.pump();
    expect(_apiOf(c).posts['/api/sessions/s1/ui_response'],
        {'id': 'r3', 'value': '方案 A'});
    expect(c.pendingUi, isNull);
  });

  testWidgets('input 卡片:输入后发送→value;取消→cancelled', (tester) async {
    final c = await _pumpCard(
      tester,
      const UiRequest(id: 'r4', kind: 'input', title: '输入'),
    );
    await tester.enterText(find.byType(TextField), '我的答案');
    await tester.tap(find.text('取消'));
    await tester.pump();
    expect(_apiOf(c).posts['/api/sessions/s1/ui_response'],
        {'id': 'r4', 'cancelled': true});

    c.pendingUi = const UiRequest(id: 'r5', kind: 'input', title: '输入');
    c.refresh(); // 直接改字段后手动通知(测试里没有其它触发重建的路径)
    await tester.pump();
    await tester.enterText(find.byType(TextField), '第二个答案');
    await tester.tap(find.text('发送'));
    await tester.pump();
    expect(_apiOf(c).posts['/api/sessions/s1/ui_response'],
        {'id': 'r5', 'value': '第二个答案'});
    expect(c.pendingUi, isNull);
  });

  testWidgets('无待确认请求:卡片收缩为空,不出现按钮', (tester) async {
    await _pumpCard(tester, null);
    expect(find.text('允许'), findsNothing);
    expect(find.text('拒绝'), findsNothing);
  });
}
