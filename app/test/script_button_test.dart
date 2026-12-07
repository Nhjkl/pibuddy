import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/scripts.dart';
import 'package:pibuddy_app/widgets/script_button.dart';
import 'package:shared_preferences/shared_preferences.dart';

// project-scripts:.agents/scripts 规范 → 路径条左侧 ▷ 钮,点开向上弹纵向菜单。
// 空项目菜单里只有「让 AI 生成」;生成走普通消息(可见、记入会话);
// 运行类按钮:有 @confirm 必须先弹确认,取消不发请求;send 类点=填入并发送;「管理」里改/删交给 AI。

/// 记录 POST 的 Api(不发网络请求)
class _SpyApi extends Api {
  _SpyApi(super.s);
  final posts = <String>[];
  @override
  Future<Map<String, dynamic>> post(String path, [Map<String, dynamic>? body]) async {
    posts.add(path);
    return {'runId': 'r-x'};
  }
}

/// post 可指定返回体的 Api(不发网络请求)
class _ReplyApi extends Api {
  _ReplyApi(super.s);
  Map<String, dynamic> reply = {'ok': true};
  @override
  Future<Map<String, dynamic>> post(String path, [Map<String, dynamic>? body]) async => reply;
}

/// 只记录发送内容的控制器(不发网络请求)
class _Fake extends ChatController {
  final sent = <String>[];
  @override
  Future<bool> send({bool steer = false}) async {
    sent.add(input.text);
    return true;
  }
}

Map<String, dynamic> _script(String id, String title, {String type = 'run', String confirm = '', String prompt = ''}) => {
      'id': id,
      'file': '/p/.agents/scripts/$id.sh',
      'root': '/p',
      'title': title,
      'type': type,
      'confirm': confirm,
      'prompt': prompt,
      'params': <Object>[],
      'outputs': <Object>[],
    };

Widget _host(ChatController c) =>
    MaterialApp(home: Scaffold(body: Column(children: [Align(alignment: Alignment.centerLeft, child: ScriptButton(c))])));

final _btn = find.byKey(const ValueKey('script-button'));

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tap(_btn);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('模型', () {
    test('PbScript 三类判定与默认 title', () {
      final s = PbScript.fromMap({'id': 'build', 'file': '/p/.agents/scripts/build.sh'});
      expect(s.title, 'build');
      expect(s.isRun, isTrue);
      final md = PbScript.fromMap({'id': '部署.md', 'file': '/p/.agents/scripts/部署.md', 'type': 'send', 'prompt': '部署到测试环境'});
      expect(md.isSend, isTrue);
      expect(PbScript.fromMap({'id': 'doc', 'type': 'open', 'open': 'https://a.b'}).isOpen, isTrue);
    });

    test('ScriptRun 状态:running/ok 与 done 事件合并', () {
      final r = ScriptRun.fromMap({
        'id': 'r1',
        'scriptId': 'build',
        'title': '构建',
        'state': 'running',
        'startedAt': 1000,
        'cwd': '/p',
      });
      expect(r.running, isTrue);
      expect(stateLabel(r), '运行中');
      r.apply({
        'state': 'done',
        'ms': 1234,
        'code': 0,
        'outputs': [
          {'path': '/p/app-release.apk', 'name': 'app-release.apk', 'size': 2048, 'fresh': true}
        ],
      });
      expect(r.running, isFalse);
      expect(r.ok, isTrue);
      expect(r.outputs.single.name, 'app-release.apk');
      final f = ScriptRun.fromMap({'id': 'r2', 'state': 'failed', 'code': 1});
      expect(f.ok, isFalse);
      expect(stateLabel(f), '失败(1)');
    });
  });

  testWidgets('空态:api 未就绪不显示;空项目点开菜单只有「让 AI 生成」,点击把服务端提示词发进会话', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = _Fake();
    addTearDown(c.dispose);
    await tester.pumpWidget(_host(c));
    expect(_btn, findsNothing, reason: 'api 未就绪时没有入口');

    c.api = Api(c.settings);
    c.scripts.generatePrompt = '请按 project-scripts 规范为本项目生成按钮';
    c.scripts.loading = false;
    await tester.pumpWidget(_host(c));
    expect(find.byTooltip('项目快捷按钮(还没生成,点开让 AI 生成)'), findsOneWidget); // 空项目:钮变淡但仍在

    await _openMenu(tester);
    expect(find.text('让 AI 生成项目按钮'), findsOneWidget);
    expect(find.text('刷新'), findsOneWidget);
    await tester.tap(find.text('让 AI 生成项目按钮'));
    await tester.pumpAndSettle();
    expect(c.sent, ['请按 project-scripts 规范为本项目生成按钮']);

    // AI 正在运行:只提示,不重复发
    c.busy = true;
    c.notifyListeners(); // busy 变化经 ChatController 通知,ScriptButton 监听的是 c
    await tester.pump();
    await _openMenu(tester);
    await tester.tap(find.text('让 AI 生成项目按钮'));
    await tester.pump();
    expect(find.text('AI 正在运行,稍后再试'), findsOneWidget);
    expect(c.sent, hasLength(1));
    c.busy = false;
  });

  testWidgets('有脚本:点开菜单列出全部按钮 + 管理/补齐;send 类点=填入并发送', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = _Fake();
    addTearDown(c.dispose);
    c.api = Api(c.settings);
    c.scripts.scripts = [
      PbScript.fromMap(_script('check', '检查', confirm: '会跑 analyze+test,大约 2 分钟')),
      PbScript.fromMap(_script('deploy', '部署到测试', type: 'send', prompt: '把当前版本部署到测试环境')),
    ];
    await tester.pumpWidget(_host(c));
    expect(find.text('检查'), findsNothing, reason: '没点开菜单时输入区不该铺一排按钮');
    await _openMenu(tester);
    expect(find.text('检查'), findsOneWidget);
    expect(find.text('部署到测试'), findsOneWidget);
    expect(find.text('管理按钮'), findsOneWidget);
    expect(find.text('让 AI 补齐缺失的按钮'), findsOneWidget);

    await tester.tap(find.text('部署到测试'));
    await tester.pumpAndSettle();
    expect(c.sent, ['把当前版本部署到测试环境']);
    expect(find.text('检查'), findsNothing, reason: '点完菜单收起');
  });

  testWidgets('运行类带 @confirm:先弹确认,取消不打运行接口', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = _Fake();
    addTearDown(c.dispose);
    final api = _SpyApi(c.settings);
    c.api = api;
    c.scripts.scripts = [PbScript.fromMap(_script('release', '发版', confirm: '会打 tag 并上传 APK'))];
    await tester.pumpWidget(_host(c));

    await _openMenu(tester);
    await tester.tap(find.text('发版'));
    await tester.pumpAndSettle();
    expect(find.text('确认执行'), findsOneWidget);
    expect(find.text('会打 tag 并上传 APK'), findsOneWidget);
    expect(api.posts, isEmpty);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('确认执行'), findsNothing);
    expect(api.posts, isEmpty);
  });

  testWidgets('管理:列出全部按钮,进去改/删都只是预填交给 AI,不自己动文件', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = _Fake();
    addTearDown(c.dispose);
    c.api = Api(c.settings);
    c.scripts.scripts = [PbScript.fromMap(_script('check', '检查'))];
    await tester.pumpWidget(_host(c));
    await _openMenu(tester);
    await tester.tap(find.text('管理按钮'));
    await tester.pumpAndSettle();
    expect(find.text('检查'), findsOneWidget);
    await tester.tap(find.text('检查'));
    await tester.pumpAndSettle();
    expect(find.text('改这个按钮'), findsOneWidget);
    expect(find.text('删掉这个按钮'), findsOneWidget);
    await tester.tap(find.text('删掉这个按钮'));
    await tester.pumpAndSettle();
    expect(c.input.text, contains('请删除项目快捷按钮「检查」'));
    expect(c.sent, isEmpty); // 只预填,用户确认后再发
  });
  test('停止:运行其实早已结束(流断过没收到 done)时,用服务端带回的快照直接收尾', () async {
    SharedPreferences.setMockInitialValues({});
    final c = _Fake();
    final api = _ReplyApi(c.settings);
    final s = PbScript.fromMap(_script('check', '检查'));
    c.scripts.scripts = [s.copyWithRunning('r1')];
    c.scripts.lastRun['check'] = 'r1'; // 真实流程里由 start() 记下
    final now = DateTime.now().millisecondsSinceEpoch;
    final run = ScriptRun(id: 'r1', scriptId: 'check', title: '检查', startedAt: now, long: false, port: 0, cwd: '/p')..detached = true;
    c.scripts.runs['r1'] = run;
    api.reply = {
      'ok': true,
      'run': {'id': 'r1', 'scriptId': 'check', 'state': 'done', 'code': 0, 'ms': 32466, 'startedAt': now, 'endedAt': now + 32466, 'outputs': <Object>[], 'steps': <String>[], 'lines': <Object>[], 'logFile': '/tmp/x.log'},
    };
    await c.scripts.stop(api, 'r1');
    expect(run.running, isFalse);
    expect(run.state, 'done');
    expect(run.ms, 32466);
    expect(c.scripts.scripts.single.running, isNull, reason: '按钮上的转圈要消失');
    expect(c.scripts.lastRunOf(c.scripts.scripts.single)?.id, 'r1');
    c.dispose();
  });
}
