import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/skill_prefs.dart';
import 'package:pibuddy_app/widgets/input_bar.dart';

import 'package:pibuddy_app/store.dart';

import 'support/fake_server.dart';
import 'support/prefs.dart';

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

/// 面板默认假 Api:只认 /api/skills 回 fakeSkills,其余路径回 {}。
/// widget 测试不走真 socket(见 workspace_tree_sheet_test.dart 注释)
FakeApi skillApi() => FakeApi()
  ..onGet = (path) =>
      path == '/api/skills' ? {'skills': fakeSkills()} : <String, dynamic>{};

void main() {
  initTestEnv();

  group('send 拼接与状态流转(真 socket stub)', () {
    late ChatController c;
    late FakeServer server;
    // 惰性视图:随到达的请求增长,不是快照
    late Iterable<Map<String, dynamic>> messageBodies;
    final queueDeletes = <String>[];

    setUp(() async {
      MemStore.install();
      queueDeletes.clear();
      server = await FakeServer.start();
      addTearDown(server.close);
      // SSE 立断、/messages 空快照、其余路径回 {}:FakeServer 默认行为
      server.skills = fakeSkills();
      server.routes['DELETE /api/sessions/s1/queue'] = (req, _) async {
        queueDeletes.add(req.uri.queryParameters['index'] ?? '');
        await FakeServer.json(req, {});
      };
      messageBodies = server.bodiesFor('/api/sessions/s1/message');
      c = ctrlFor(server);
      addTearDown(c.dispose);
    });

    test('首发懒创建带 skill:消息以 /skill:name 参数 落到服务端,发出即卸 tag', () async {
      await c.ensureSkills();
      expect(
        c.skills.map((s) => s.name),
        containsAll(['toktok-api', 'proj-lint']),
      );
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
      // 发送即记录最近使用并持久化
      expect(SkillPrefs.instance.lastUsed('toktok-api'), isNotNull);
      expect((Store.instance as MemStore)[K.skillRecent], contains('toktok-api'));
    });

    test('手打 /skill:name 发送也会记录最近使用', () async {
      c.input.text = '/skill:proj-lint 检查一下';
      await c.send();
      expect(SkillPrefs.instance.lastUsed('proj-lint'), isNotNull);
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
      final p = Store.instance as MemStore;
      expect(p[K.draft('new')], '参数草稿');
      expect(p[K.skill('new')], 'toktok-api');

      c.input.clear();
      c.selectedSkill = null;
      await c.restoreDraft();
      expect(c.input.text, '参数草稿');
      expect(c.selectedSkill?.name, 'toktok-api');
    });
  });

  group('联想面板(注入 FakeApi)', () {
    Future<(ChatController, FakeApi)> pumpBar(
      WidgetTester tester, {
      FakeApi? api,
    }) async {
      final a = api ?? skillApi();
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
              builder: (_, _) => InputBar(c),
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
      expect(api.gets.where((p) => p == '/api/skills'), hasLength(1));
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
        kIsWeb ? '输入消息，/ 调用技能，Shift+Enter 换行' : '输入消息，/ 调用技能',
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
      expect(api.gets.where((p) => p == '/api/skills'), hasLength(1));
      expect(find.text('toktok-api'), findsOneWidget);
      expect(c.skills, isNotEmpty);
      await tester.pump(const Duration(milliseconds: 700));
    });

    testWidgets('首拉中出骨架屏,数据到达换列表', (tester) async {
      // 提前挂上:pumpBar 首帧 postFrame 就会发请求
      final gate = Completer<Map<String, dynamic>>();
      final api = FakeApi()..onGet = (_) => gate.future;
      final (c, _) = await pumpBar(tester, api: api);
      await tester.enterText(find.byType(TextField), '/');
      await tester.pump(); // postFrame → ensureSkills(被 gate 挂住)
      await tester.pump();
      expect(c.skillsLoading, isTrue);
      expect(find.text('toktok-publish'), findsNothing);

      gate.complete({'skills': fakeSkills()});
      await tester.pumpAndSettle();
      expect(c.skillsLoading, isFalse);
      expect(find.text('toktok-publish'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 700));
    });

    testWidgets('机器无任何 skill:/ 不出面板,静默退回纯文本', (tester) async {
      // 模拟项目/机器一个 skill 都没有
      final api = FakeApi()
        ..onGet = (_) => {'skills': <Map<String, dynamic>>[]};
      await pumpBar(tester, api: api);
      await tester.enterText(find.byType(TextField), '/');
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.byType(ListView), findsNothing);
      // 机器无任何 skill:/ 不出面板,静默退回纯文本
      await tester.pump(const Duration(milliseconds: 700));
    });

    testWidgets('置顶与最近排序:置顶在最前带图钉,最近其次带标签;长按切换置顶立刻重排', (tester) async {
      MemStore.install();
      var now = DateTime(2026, 6, 1, 12, 0);
      SkillPrefs.reset(clock: () => now);
      await SkillPrefs.instance.markUsed('toktok-publish');
      now = now.add(const Duration(minutes: 1));
      await SkillPrefs.instance.togglePin('wsl-net-kit');

      await pumpBar(tester);
      await tester.enterText(find.byType(TextField), '/');
      await tester.pump();
      await tester.pumpAndSettle();

      // 垂直位置顺序:wsl-net-kit(置顶) < toktok-publish(最近) < proj-lint < toktok-api
      double yOf(String name) => tester.getTopLeft(find.text(name)).dy;
      expect(yOf('wsl-net-kit'), lessThan(yOf('toktok-publish')));
      expect(yOf('toktok-publish'), lessThan(yOf('proj-lint')));
      expect(yOf('proj-lint'), lessThan(yOf('toktok-api')));
      expect(find.byIcon(Icons.push_pin_rounded), findsOneWidget);
      expect(find.text('最近'), findsOneWidget);

      // 长按 proj-lint → 置顶(排在 wsl-net-kit 后、toktok-publish 前),面板不关
      await tester.longPress(find.text('proj-lint'));
      await tester.pumpAndSettle();
      expect(SkillPrefs.instance.pins, ['wsl-net-kit', 'proj-lint']);
      expect(yOf('wsl-net-kit'), lessThan(yOf('proj-lint')));
      expect(yOf('proj-lint'), lessThan(yOf('toktok-publish')));
      expect(find.byIcon(Icons.push_pin_rounded), findsNWidgets(2));
      expect(
        (Store.instance as MemStore).list(K.skillPins),
        ['wsl-net-kit', 'proj-lint'],
      );

      // 再长按 wsl-net-kit → 取消置顶,退回普通顺序
      await tester.longPress(find.text('wsl-net-kit'));
      await tester.pumpAndSettle();
      expect(SkillPrefs.instance.pins, ['proj-lint']);
      expect(yOf('proj-lint'), lessThan(yOf('toktok-publish')));
      expect(yOf('toktok-publish'), lessThan(yOf('wsl-net-kit')));

      await tester.pump(const Duration(milliseconds: 700));
    });

    testWidgets('服务端用量:30 天内用过的带「最近」标并排在未用过之前;60s TTL 内只拉一次', (tester) async {
      MemStore.install();
      SkillPrefs.reset();
      final api = skillApi();
      final now = DateTime.now();
      api.onGet = (p) => p == '/api/skills'
          ? {'skills': fakeSkills()}
          : p == '/api/skills/usage'
          ? {
              'usage': [
                {
                  'key': '/b',
                  'name': 'toktok-publish',
                  'path': '/b',
                  'command': 3,
                  'model': 1,
                  'last': now.subtract(const Duration(days: 1)).toIso8601String(),
                },
              ],
            }
          : <String, dynamic>{};
      final (c, a) = await pumpBar(tester, api: api);
      await tester.enterText(find.byType(TextField), '/');
      await tester.pump();
      await tester.pumpAndSettle();

      expect(find.text('最近'), findsOneWidget);
      double yOf(String name) => tester.getTopLeft(find.text(name)).dy;
      expect(yOf('toktok-publish'), lessThan(yOf('proj-lint')), reason: '服务端最近用过 > 本机没碰过');
      expect(yOf('toktok-publish'), lessThan(yOf('toktok-api')), reason: '字典序靠后也排在未用过之前');
      expect(a.gets.where((g) => g == '/api/skills/usage'), hasLength(1));
      expect(c.skillUsage['/b']?.total, 4);

      // 收起再打开面板:TTL 内不重复拉用量
      await tester.enterText(find.byType(TextField), 'x');
      await tester.pump();
      await tester.enterText(find.byType(TextField), '/');
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.text('最近'), findsOneWidget);
      expect(a.gets.where((g) => g == '/api/skills/usage'), hasLength(1));
    });
  });
}
