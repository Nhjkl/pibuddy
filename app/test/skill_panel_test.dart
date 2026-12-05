import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/input_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _json(HttpRequest req, Object body) async {
  req.response.headers.contentType = ContentType.json;
  req.response.write(jsonEncode(body));
  await req.response.close();
}

List<Map<String, dynamic>> fakeSkills() => [
      {
        'name': 'toktok-api',
        'description': '接口文档查询助手',
        'source': 'global',
        'path': '/a',
        'disableModelInvocation': false,
      },
      {
        'name': 'toktok-publish',
        'description': '发布体验版',
        'source': 'global',
        'path': '/b',
        'disableModelInvocation': false,
      },
      {
        'name': 'wsl-net-kit',
        'description': 'WSL2 网络速查',
        'source': 'global',
        'path': '/c',
        'disableModelInvocation': true,
      },
      {
        'name': 'proj-lint',
        'description': '项目内检查',
        'source': 'project',
        'path': '/d',
        'disableModelInvocation': false,
      },
    ];

/// 进程内假 Api:widget 测试不走真 socket(见 workspace_tree_sheet_test.dart 注释)
class _FakeApi extends Api {
  _FakeApi(super.s);

  int skillCalls = 0;
  bool empty = false; // 模拟项目/机器一个 skill 都没有
  Completer<Map<String, dynamic>>? gate; // 挂住响应,验证骨架屏

  @override
  Future<Map<String, dynamic>> get(String path, [Map<String, String>? q]) async {
    if (path == '/api/skills') {
      skillCalls++;
      final g = gate;
      if (g != null) return g.future;
      return {'skills': empty ? <Map<String, dynamic>>[] : fakeSkills()};
    }
    return {};
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  SharedPreferences.setMockInitialValues({});

  group('send 拼接与状态流转(真 socket stub)', () {
    late ChatController c;
    final messageBodies = <Map<String, dynamic>>[];
    final queueDeletes = <String>[];

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      messageBodies.clear();
      queueDeletes.clear();
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(server.close);
      server.listen((req) async {
        final path = req.uri.path;
        Future<Map<String, dynamic>> body() async {
          final s = await utf8.decoder.bind(req).join();
          return s.isEmpty
              ? <String, dynamic>{}
              : (jsonDecode(s) as Map).cast<String, dynamic>();
        }

        if (req.method == 'POST' && path == '/api/sessions') {
          await body();
          await _json(req, {'id': 's1'});
        } else if (req.method == 'POST' &&
            path == '/api/sessions/s1/message') {
          messageBodies.add(await body());
          await _json(req, {'queued': false});
        } else if (req.method == 'GET' && path == '/api/sessions/s1/messages') {
          await _json(req, {'messages': []});
        } else if (path == '/api/sessions/s1/events') {
          req.response.statusCode = 401;
          await req.response.close(); // SSE 立即断,同 first_send_test
        } else if (req.method == 'DELETE' &&
            path.startsWith('/api/sessions/s1/queue')) {
          queueDeletes.add(req.uri.queryParameters['index'] ?? '');
          await _json(req, {});
        } else if (req.method == 'GET' && path == '/api/skills') {
          await _json(req, {'skills': fakeSkills()});
        } else {
          await _json(req, {}); // model/thinking 等
        }
      });
      c = ChatController();
      addTearDown(c.dispose);
      c.settings.serverUrl = 'http://127.0.0.1:${server.port}';
      c.settings.token = 't';
      c.api = Api(c.settings);
    });

    test('首发懒创建带 skill:消息以 /skill:name 参数 落到服务端,发出即卸 tag', () async {
      await c.ensureSkills();
      expect(c.skills.map((s) => s.name), containsAll(['toktok-api', 'proj-lint']));
      expect(c.skills.where((s) => s.source == 'project'), hasLength(1));

      c.selectSkill(c.skills.firstWhere((s) => s.name == 'toktok-api'));
      c.input.text = '查接口 /chat/list';
      final ok = await c.send();
      expect(ok, isTrue);
      expect(messageBodies, hasLength(1));
      // SDK _expandSkillCommand 按第一个空格切命令与参数(参数内可含换行)
      expect(messageBodies.single['text'], '/skill:toktok-api 查接口 /chat/list');
      expect(c.selectedSkill, isNull);
      expect(c.input.text, isEmpty);
    });

    test('空参数放行:skill 本身就是内容,带轻提示;无 tag 无文本不发', () async {
      await c.ensureSkills();
      c.selectSkill(c.skills.firstWhere((s) => s.name == 'toktok-publish'));
      await c.send();
      expect(messageBodies, hasLength(1));
      expect(messageBodies.single['text'], '/skill:toktok-publish');
      expect(c.notice, isNotNull);

      expect(await c.send(), isTrue); // 空+无 tag:不发
      expect(messageBodies, hasLength(1));
    });

    test('unqueue:排队原文带 /skill: 前缀,撤回还原 tag+参数回输入框', () async {
      await c.ensureSkills();
      c.sessionId = 's1'; // unqueue 要求已在会话里
      c.pendingQ.add('/skill:toktok-api 查第二个接口');
      await c.unqueue(0);
      expect(queueDeletes, ['0']);
      expect(c.selectedSkill?.name, 'toktok-api');
      expect(c.input.text, '查第二个接口');
    });

    test('草稿持久化:tag 随草稿同键族,restoreDraft 还原', () async {
      await c.ensureSkills();
      c.input.text = '参数草稿';
      c.selectSkill(c.skills.firstWhere((s) => s.name == 'toktok-api'));
      // 600ms 防抖后落盘(key 捕获自当下:无会话时为 .new)
      await Future.delayed(const Duration(milliseconds: 700));
      final p = await SharedPreferences.getInstance();
      expect(p.getString('draft.new'), '参数草稿');
      expect(p.getString('skill.new'), 'toktok-api');

      c.input.clear();
      c.selectedSkill = null;
      await c.restoreDraft();
      expect(c.input.text, '参数草稿');
      expect(c.selectedSkill?.name, 'toktok-api');
    });
  });

  group('联想面板(注入 FakeApi)', () {
    Future<(ChatController, _FakeApi)> pumpBar(
      WidgetTester tester, {
      _FakeApi? api,
    }) async {
      final a = api ?? _FakeApi(Settings());
      final c = ChatController();
      addTearDown(c.dispose);
      c.settings.serverUrl = 'http://stub';
      c.settings.token = 't';
      c.settings.cwd = '/home/u/proj-a';
      c.api = a;
      // 真实 app 里 ChatScreen 用 controller 监听包 InputBar;测试同构,否则
      // selectedSkill 变化不会重建输入卡(tag 属于 InputBar build)
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: c,
              builder: (_, __) => InputBar(c),
            ),
          ),
        ),
      );
      return (c, a);
    }

    testWidgets('/ 出面板:列表、锁标、来源徽章;/tok 过滤;点选装载 tag', (tester) async {
      final (c, api) = await pumpBar(tester);
      await tester.enterText(find.byType(TextField), '/');
      await tester.pump(); // postFrame → ensureSkills 发请求
      await tester.pumpAndSettle(); // 响应回来 + 入场动画
      expect(api.skillCalls, 1);
      expect(find.text('toktok-publish'), findsOneWidget);
      expect(find.text('wsl-net-kit'), findsOneWidget);
      expect(find.text('项目'), findsOneWidget);
      expect(find.byIcon(Icons.lock_outline), findsOneWidget); // 禁模型触发 skill

      await tester.enterText(find.byType(TextField), '/tok');
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.text('toktok-api'), findsOneWidget);
      expect(find.text('toktok-publish'), findsOneWidget);
      expect(find.text('wsl-net-kit'), findsNothing);

      // 描述参与匹配,前缀优先不影响「发布」命中
      await tester.enterText(find.byType(TextField), '/发布');
      await tester.pumpAndSettle();
      expect(find.text('toktok-publish'), findsOneWidget);
      expect(find.text('toktok-api'), findsNothing);

      // 点选:剥 '/查询词' token,tag 上卡,面板隐藏,hint 变参数位
      await tester.tap(find.text('toktok-publish'));
      await tester.pump();
      await tester.pumpAndSettle();
      expect(c.selectedSkill?.name, 'toktok-publish');
      expect(c.input.text, isEmpty);
      expect(find.text('项目'), findsNothing); // 面板列表已隐藏
      expect(find.text('toktok-publish'), findsOneWidget); // tag 上
      expect(find.byTooltip('发送时将展开为完整指令'), findsOneWidget);
      final tf = tester.widget<TextField>(find.byType(TextField));
      expect(tf.decoration!.hintText, '给 toktok-publish 的参数(可空)');

      // ✕ 只卸 tag,参数文本保留;hint 回常规文案
      await tester.enterText(find.byType(TextField), '发布 v2 到测试群');
      await tester.pump();
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();
      expect(c.selectedSkill, isNull);
      expect(c.input.text, '发布 v2 到测试群');
      expect(
        tester.widget<TextField>(find.byType(TextField)).decoration!.hintText,
        kIsWeb ? '输入消息,/ 调用技能,Shift+Enter 换行' : '输入消息,/ 调用技能',
      );

      await tester.pump(const Duration(milliseconds: 700)); // 冲掉草稿防抖 Timer
    });

    testWidgets('无匹配整面板隐藏,不做空态行;60s TTL 内不重复请求', (tester) async {
      final (c, api) = await pumpBar(tester);
      await tester.enterText(find.byType(TextField), '/');
      await tester.pump();
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), '/zzz');
      await tester.pumpAndSettle();
      expect(find.byType(ListView), findsNothing); // 面板隐藏(输入卡无列表)
      expect(find.text('toktok-api'), findsNothing);

      // 清掉查询词再输 /:命中缓存,不发第二次
      await tester.enterText(find.byType(TextField), '/');
      await tester.pumpAndSettle();
      expect(api.skillCalls, 1);
      expect(find.text('toktok-api'), findsOneWidget);
      expect(c.skills, isNotEmpty);
      await tester.pump(const Duration(milliseconds: 700));
    });

    testWidgets('首拉中出骨架屏,数据到达换列表', (tester) async {
      final api = _FakeApi(Settings());
      api.gate = Completer(); // 提前挂上:pumpBar 首帧 postFrame 就会发请求
      final (c, _) = await pumpBar(tester, api: api);
      await tester.enterText(find.byType(TextField), '/');
      await tester.pump(); // postFrame → ensureSkills(被 gate 挂住)
      await tester.pump();
      expect(c.skillsLoading, isTrue);
      expect(find.text('toktok-publish'), findsNothing);

      api.gate!.complete({'skills': fakeSkills()});
      await tester.pumpAndSettle();
      expect(c.skillsLoading, isFalse);
      expect(find.text('toktok-publish'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 700));
    });

    testWidgets('机器无任何 skill:/ 不出面板,静默退回纯文本', (tester) async {
      final api = _FakeApi(Settings())..empty = true;
      await pumpBar(tester, api: api);
      await tester.enterText(find.byType(TextField), '/');
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.byType(ListView), findsNothing);
      await tester.pump(const Duration(milliseconds: 700));
    });
  });
}
