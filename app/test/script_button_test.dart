import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/scripts.dart';
import 'package:pibuddy_app/widgets/chat_screen.dart';
import 'package:pibuddy_app/widgets/script_button.dart';
import 'package:shared_preferences/shared_preferences.dart';

// project-scripts:.agents/scripts 规范 → 路径条左侧 ▷ 钮,点开向上弹纵向菜单。
// 空项目菜单里只有「让 AI 生成」;生成走普通消息(可见、记入会话);
// 运行类按钮:有 @confirm 必须先弹确认,取消不发请求;send 类点=填入并发送;「管理」里改/删交给 AI。

/// 记录 POST 的 Api(不发网络请求)
class _SpyApi extends Api {
  _SpyApi(super.s);
  final posts = <String>[];
  Map<String, dynamic> reply = const {'runId': 'r-x'};
  Map<String, dynamic> getMap = const {}; // get 桶:refresh 解析 trusted/disabled 用
  @override
  Future<Map<String, dynamic>> post(String path, [Map<String, dynamic>? body]) async {
    posts.add(path);
    return reply;
  }

  @override
  Future<Map<String, dynamic>> get(String path, [Map<String, String>? q]) async => getMap;

  @override
  ({Stream<Map<String, dynamic>> events, Future<void> Function() cancel}) runEvents(String runId) {
    // 直接给终态 hello 快照:真连 SSE 在测试里必然失败 → 退避重连 timer 会让测试炸 pending timer
    final ctrl = StreamController<Map<String, dynamic>>();
    ctrl.add({
      't': 'hello',
      'run': {'id': runId, 'scriptId': 'hi', 'title': '打招呼', 'state': 'done', 'code': 0, 'startedAt': 1, 'ms': 5},
    });
    ctrl.close();
    return (events: ctrl.stream, cancel: () async => ctrl.close());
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

Map<String, dynamic> _script(
  String id,
  String title, {
  String type = 'run',
  String confirm = '',
  String prompt = '',
  String group = '',
  List<Object> params = const [],
}) => {
      'id': id,
      'file': '/p/.agents/scripts/$id.sh',
      'root': '/p',
      'title': title,
      'group': group,
      'type': type,
      'confirm': confirm,
      'prompt': prompt,
      'params': params,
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
    expect(find.byKey(const ValueKey('menu-刷新')), findsOneWidget); // 刷新进图标条,按键找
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
    expect(c.sent, hasLength(1)); // AI 忙时生成项禁用,点了无响应,不重复发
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
    expect(find.byKey(const ValueKey('menu-管理按钮')), findsOneWidget); // 图标条:无文字,按键找
    expect(find.byKey(const ValueKey('menu-让 AI 补齐')), findsOneWidget); // 图标条:无文字,按键找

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
    expect(find.text('执行「发版」'), findsOneWidget);
    expect(find.text('会打 tag 并上传 APK'), findsOneWidget);
    expect(api.posts, isEmpty);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('执行「发版」'), findsNothing);
    expect(api.posts, isEmpty);
  });

  testWidgets('菜单信息架构:脚本胶囊留主视觉,管理类固定项收进栈底图标条', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = _Fake();
    addTearDown(c.dispose);
    c.api = Api(c.settings);
    c.scripts.scripts = [PbScript.fromMap(_script('check', '检查'))];
    await tester.pumpWidget(_host(c));
    await _openMenu(tester);
    // 脚本仍是带文字的胶囊(主视觉)
    expect(find.text('检查'), findsOneWidget);
    // 管理类固定项变成图标条:没有文字,按键找
    expect(find.text('管理按钮'), findsNothing);
    expect(find.text('产物下载'), findsNothing);
    expect(find.text('刷新'), findsNothing);
    for (final k in ['menu-管理按钮', 'menu-让 AI 补齐', 'menu-自定义', 'menu-产物下载', 'menu-刷新']) {
      expect(find.byKey(ValueKey(k)), findsOneWidget, reason: k);
    }
  });

  testWidgets('管理:列出全部按钮,进去改/删都只是预填交给 AI,不自己动文件', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = _Fake();
    addTearDown(c.dispose);
    c.api = Api(c.settings);
    c.scripts.scripts = [PbScript.fromMap(_script('check', '检查'))];
    await tester.pumpWidget(_host(c));
    await _openMenu(tester);
    await tester.tap(find.byKey(const ValueKey('menu-管理按钮')));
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

  testWidgets('管理:按 @group 分组显示,组头计数与未分组归其它', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = _Fake();
    addTearDown(c.dispose);
    c.api = Api(c.settings);
    c.scripts.scripts = [
      PbScript.fromMap(_script('chk', '检查脚本', group: '构建')),
      PbScript.fromMap(_script('release', '发版', group: '发布')),
      PbScript.fromMap(_script('misc', '杂项')), // 未分组 → 其它
    ];
    await tester.pumpWidget(_host(c));
    await _openMenu(tester);
    await tester.tap(find.byKey(const ValueKey('menu-管理按钮')));
    await tester.pumpAndSettle();
    expect(find.text('构建'), findsOneWidget);
    expect(find.text('发布'), findsOneWidget);
    expect(find.text('其它'), findsOneWidget);
    expect(find.text('3 个 · 改 / 删交给 AI'), findsOneWidget);
  });

  testWidgets('管理:「带参数运行」开参数表单(二级菜单挂页面 context,弹层卸载不崩)', (tester) async {
    SharedPreferences.setMockInitialValues({});
    // 手机尺寸测试面:默认 800×600 下弹层内容会溢出,那是另一个问题
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final c = _Fake();
    addTearDown(c.dispose);
    c.api = Api(c.settings);
    c.scripts.scripts = [
      PbScript.fromMap(_script('release', '发版', params: [
        {'name': 'version', 'default': '', 'hasDefault': true},
      ])),
    ];
    await tester.pumpWidget(_host(c));
    await _openMenu(tester);
    await tester.tap(find.byKey(const ValueKey('menu-管理按钮')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('发版'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('带参数运行'));
    await tester.pumpAndSettle();
    expect(find.text('运行'), findsOneWidget); // 表单开出,无 MediaQuery 崩溃
  });

  testWidgets('管理:「最近一次运行」开运行卡(同修:页面 context)', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final c = _Fake();
    addTearDown(c.dispose);
    c.api = Api(c.settings);
    final now = DateTime.now().millisecondsSinceEpoch;
    c.scripts.scripts = [PbScript.fromMap(_script('check', '检查'))];
    c.scripts.runs['r0'] = ScriptRun(
      id: 'r0', scriptId: 'check', title: '检查', startedAt: now - 65000, endedAt: now - 2000, ms: 63000,
    )..state = 'done'
    ..logFile = '/tmp/pbs/r0.log'; // 「日志路径」钮只在 logFile 非空时出现
    c.scripts.lastRun['check'] = 'r0'; // lastRunOf 走 lastRun 索引,只塞 runs 不够
    await tester.pumpWidget(_host(c));
    await _openMenu(tester);
    await tester.tap(find.byKey(const ValueKey('menu-管理按钮')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('检查'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('最近一次运行'));
    await tester.pumpAndSettle();
    expect(find.text('日志路径'), findsOneWidget); // 运行卡开出,无崩溃
  });

  testWidgets('管理:≥8 个出搜索框可过滤,只有一组且未命名时省组头', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = _Fake();
    addTearDown(c.dispose);
    c.api = Api(c.settings);
    c.scripts.scripts = [for (var i = 0; i < 8; i++) PbScript.fromMap(_script('s$i', '按钮$i'))];
    await tester.pumpWidget(_host(c));
    await _openMenu(tester);
    await tester.tap(find.byKey(const ValueKey('menu-管理按钮')));
    await tester.pumpAndSettle();
    expect(find.text('搜索按钮…'), findsOneWidget);
    expect(find.text('其它'), findsNothing); // 单一未命名组不显组头
    await tester.enterText(find.byType(TextField), '按钮7');
    await tester.pumpAndSettle();
    expect(find.widgetWithText(InkWell, '按钮7'), findsOneWidget); // 卡片标题;搜索框输入内容也算 Text,用卡片 InkWell 限定
    expect(find.widgetWithText(InkWell, '按钮0'), findsNothing);
  });

  testWidgets('管理卡:运行中只标小点(拍板,不显耗时),跑过的显示结果图标+相对时间', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = _Fake();
    addTearDown(c.dispose);
    c.api = Api(c.settings);
    final now = DateTime.now().millisecondsSinceEpoch;
    c.scripts.scripts = [
      PbScript.fromMap(_script('release', '发版')..['running'] = 'r1'),
      PbScript.fromMap(_script('check', '检查')),
    ];
    c.scripts.runs['r1'] = ScriptRun(id: 'r1', scriptId: 'release', title: '发版', startedAt: now);
    c.scripts.runs['r0'] = ScriptRun(
      id: 'r0', scriptId: 'check', title: '检查', startedAt: now - 65000, endedAt: now - 2000, ms: 63000,
    )..state = 'done';
    c.scripts.lastRun['check'] = 'r0'; // 卡底状态走 lastRunOf,只塞 runs 不够
    await tester.pumpWidget(_host(c));
    // 运行中按钮让 ticker 每秒出帧,pumpAndSettle 永不收敛,改定步 pump
    await tester.tap(_btn);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const ValueKey('menu-管理按钮')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('运行中'), findsOneWidget); // 运行中:小圆点+文字(拍板:不加耗时)
    expect(find.text('<1s'), findsNothing);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget); // 上次成功:结果图标
    expect(find.text('刚刚'), findsOneWidget); // + 相对时间
  });

  testWidgets('管理:空项目引导「让 AI 按规范生成」直接发送', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = _Fake();
    addTearDown(c.dispose);
    c.api = Api(c.settings);
    c.scripts.generatePrompt = '请按规范生成按钮';
    await tester.pumpWidget(_host(c));
    showManageSheet(tester.element(find.byType(Scaffold)), c); // 空项目菜单无「管理按钮」入口,直接开
    await tester.pumpAndSettle();
    expect(find.text('本项目还没有快捷按钮'), findsOneWidget);
    await tester.tap(find.text('让 AI 按规范生成'));
    await tester.pumpAndSettle();
    expect(c.sent.single, '请按规范生成按钮');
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

  testWidgets('表单:choices 参数无默认时,不点选直接提交发第一项而不是空串(review #2)', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = _Fake();
    addTearDown(c.dispose);
    c.api = Api(c.settings);
    final s = PbScript.fromMap({
      ..._script('deploy', '部署'),
      'params': [
        {'name': 'env', 'choices': ['dev', 'prod']}, // 无默认
        {'name': 'dir', 'desc': '目录'},
      ],
    });
    await tester.pumpWidget(_host(c));
    // 不能先 await:future 要等 pop 才完成,先点「运行」再收结果
    final done = showParamSheet(tester.element(find.byType(Scaffold)), s);
    await tester.pumpAndSettle();
    await tester.tap(find.text('运行'));
    final args = await done;
    expect(args, ['dev', '']); // 与界面显示的选中态一致
    await tester.pumpAndSettle();
  });

  testWidgets('运行卡:收起最后一段后不弹回(review #6)', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = _Fake();
    addTearDown(c.dispose);
    c.api = Api(c.settings);
    final now = DateTime.now().millisecondsSinceEpoch;
    c.scripts.runs['r9'] = ScriptRun(
      id: 'r9', scriptId: 'check', title: '检查', startedAt: now - 60000, endedAt: now - 1000, ms: 59000,
      steps: ['步骤一', '步骤二'],
      lines: [RunLine('out', 'a1', 0), RunLine('out', 'b1', 1), RunLine('out', 'b2', 1)],
    )..state = 'done';
    await tester.pumpWidget(_host(c));
    showScriptRunSheet(tester.element(find.byType(Scaffold)), c, 'r9');
    await tester.pumpAndSettle();
    expect(find.text('b1'), findsOneWidget); // 最后一段默认展开
    // 「步骤二」在头部步骤 chip 里也有一份,用段头所在的 InkWell 限定
    await tester.tap(find.ancestor(of: find.text('步骤二'), matching: find.byType(InkWell)).last);
    await tester.pumpAndSettle();
    expect(find.text('b1'), findsNothing); // 收起且不被 build 里的默认展开弹回
    expect(find.text('a1'), findsNothing); // 第一段保持收起
  });

  group('结束浮条(跑完回看闭环)', () {
    test('pushRecent:同脚本让位、上限 2、已停止不入列', () {
      final c = _Fake();
      addTearDown(c.dispose);
      final sc = c.scripts;
      sc.pushRecent(_run('1'));
      sc.pushRecent(_run('2'));
      expect(sc.recentFinished.map((r) => r.id), ['2']);
      sc.pushRecent(_run('3', scriptId: 'b'));
      sc.pushRecent(_run('4', scriptId: 'c'));
      expect(sc.recentFinished.map((r) => r.id), ['4', '3']); // 超上限撒旧
      sc.pushRecent(_run('5', scriptId: 'b', state: 'aborted')); // 已停止不入列
      expect(sc.recentFinished.map((r) => r.id), ['4', '3']);
      sc.dismissRecent('3');
      expect(sc.recentFinished.map((r) => r.id), ['4']);
    });

    testWidgets('完成后浮条保留、不发 SnackBar,点回运行卡', (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final c = _Fake();
      addTearDown(c.dispose);
      c.api = Api(c.settings);
      c.scripts.scripts = [PbScript.fromMap(_script('check', '检查'))];
      final r = _run('r0');
      c.scripts.runs['r0'] = r;
      c.scripts.pushRecent(r);
      await tester.pumpWidget(_pillHost(c));
      c.scripts.onRunFinished?.call(r); // 结束回调路径:只发 Notifier,无 SnackBar
      await tester.pump();
      expect(find.byType(SnackBar), findsNothing);
      expect(find.text('「检查」 · 1m3s'), findsOneWidget);
      await tester.tap(find.text('「检查」 · 1m3s'));
      await tester.pumpAndSettle();
      expect(find.text('日志路径'), findsOneWidget);
    });

    testWidgets('失败条「交给 AI」直达,✕ 收走', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final c = _Fake();
      addTearDown(c.dispose);
      c.scripts.scripts = [PbScript.fromMap(_script('check', '检查'))];
      final r = _run('r1', state: 'failed')..error = 'boom';
      c.scripts.runs['r1'] = r;
      c.scripts.pushRecent(r);
      await tester.pumpWidget(_pillHost(c));
      await tester.tap(find.byTooltip('交给 AI'));
      await tester.pumpAndSettle();
      expect(c.sent.single, contains('按钮「检查」运行失败'));
      expect(find.text('「检查」 · 1m3s'), findsOneWidget); // 点 AI 不收浮条
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(find.text('「检查」 · 1m3s'), findsNothing);
      expect(c.scripts.recentFinished, isEmpty);
    });
  });

  group('小抛光批(评审 2026-12-08 第二轮)', () {
    test('fmtMs:亚秒显示 <1s,秒/分/时不走样', () {
      expect(fmtMs(0), '<1s');
      expect(fmtMs(999), '<1s');
      expect(fmtMs(1000), '1s');
      expect(fmtMs(63000), '1m3s');
      expect(fmtMs(3700000), '1h1m');
    });

    test('anyRunning:跨工作区运行(runs 里在跑)也让 ▷ 转圈,不依赖当前 scripts 列表', () {
      final c = _Fake();
      addTearDown(c.dispose);
      final sc = c.scripts;
      expect(sc.anyRunning, isFalse);
      sc.runs['rx'] = ScriptRun.fromMap({
        'id': 'rx', 'scriptId': 'other-ws-btn', 'title': '远端构建',
        'state': 'running', 'startedAt': 1000, 'cwd': '/other',
      });
      expect(sc.anyRunning, isTrue, reason: '切走工作区后运行还在续,▷ 不能停转(review #9)');
    });

    testWidgets('跨工作区运行:菜单补「停止」入口,点击发 abort(review #9)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final c = _Fake();
      addTearDown(c.dispose);
      final api = _SpyApi(c.settings);
      c.api = api;
      // abort 带回终态快照,stop() 才不会安排轮询 timer(测试结束还有 pending timer 会炸)
      api.reply = {
        'ok': true,
        'run': {'id': 'rx', 'scriptId': 'other-ws-btn', 'state': 'aborted', 'startedAt': 1000},
      };
      c.scripts.runs['rx'] = ScriptRun.fromMap({
        'id': 'rx', 'scriptId': 'other-ws-btn', 'title': '远端构建',
        'state': 'running', 'startedAt': 1000, 'cwd': '/other',
      });
      await tester.pumpWidget(_host(c));
      // 运行中每秒出帧,pumpAndSettle 不收敛,定步 pump
      await tester.tap(_btn);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('停止「远端构建」'), findsOneWidget);
      await tester.tap(find.textContaining('停止「远端构建」'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(api.posts.where((p) => p.contains('/abort')), isNotEmpty);
    });

    testWidgets('确认框:把将用的参数亮出来,取消不发请求', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final c = _Fake();
      addTearDown(c.dispose);
      final api = _SpyApi(c.settings);
      c.api = api;
      final s = PbScript.fromMap({
        ..._script('deploy', '部署'),
        'confirm': '确认执行部署?',
        'params': [
          {'name': 'env', 'default': 'prod', 'hasDefault': true}, // hasDefault 是服务端快照的显式标志位,不从 default 值推导
          {'name': 'dir', 'default': '/tmp', 'hasDefault': true},
        ],
      });
      await tester.pumpWidget(_host(c));
      final done = tapScript(tester.element(_btn), c, s);
      await tester.pumpAndSettle();
      expect(find.text('执行「部署」'), findsOneWidget);
      expect(find.text('确认执行部署?'), findsOneWidget);
      expect(find.text('env:'), findsOneWidget);
      expect(find.text('prod'), findsOneWidget);
      expect(find.text('dir:'), findsOneWidget);
      expect(find.text('/tmp'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await done; // 取消 → 不 start
      expect(api.posts.where((p) => p.contains('/start')), isEmpty);
    });

    testWidgets('窄视口 800×600:管理页与二级菜单不溢出(菜单限高可滚动)', (tester) async {
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final c = _Fake();
      addTearDown(c.dispose);
      c.api = Api(c.settings);
      c.scripts.scripts = [
        PbScript.fromMap(_script('check', '检查')),
        PbScript.fromMap(_script('build', '构建', group: '流水线')),
        PbScript.fromMap(_script('deploy', '部署', group: '流水线')),
      ];
      await tester.pumpWidget(_host(c));
      await _openMenu(tester);
      await tester.tap(find.byKey(const ValueKey('menu-管理按钮')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('检查')); // 点卡片进二级菜单(曾在 600 高溢出 39px)
      await tester.pumpAndSettle();
      expect(find.text('复制脚本路径'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('未信任目录:无 @confirm 也先弹信任确认;信任此项目写 trust 且照常运行', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final c = _Fake();
      addTearDown(c.dispose);
      final api = _SpyApi(c.settings);
      c.api = api;
      c.scripts.trusted = false;
      final s = PbScript.fromMap(_script('hi', '打招呼'));
      await tester.pumpWidget(_host(c));
      final done = tapScript(tester.element(_btn), c, s);
      await tester.pump(const Duration(milliseconds: 400)); // 定量 pump:start 会附着运行卡,ticker 每秒一跳,pumpAndSettle 永不收敛
      expect(find.text('执行「打招呼」'), findsOneWidget);
      expect(find.text('此目录还没加入信任。运行前建议先看一眼脚本内容;信任后这个项目不再弹确认。'), findsOneWidget);
      expect(find.text('仅运行一次'), findsOneWidget);
      expect(find.text('信任此项目'), findsOneWidget);
      await tester.tap(find.text('信任此项目'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await done;
      expect(api.posts.any((p) => p.contains('/api/scripts/trust')), isTrue);
      expect(api.posts.any((p) => p.contains('/run')), isTrue);
      expect(c.scripts.trusted, isTrue);
    });

    testWidgets('未信任目录:「仅运行一次」不写 trust,下次还会问', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final c = _Fake();
      addTearDown(c.dispose);
      final api = _SpyApi(c.settings);
      c.api = api;
      c.scripts.trusted = false;
      final s = PbScript.fromMap(_script('hi', '打招呼'));
      await tester.pumpWidget(_host(c));
      final done = tapScript(tester.element(_btn), c, s);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('仅运行一次'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await done;
      expect(api.posts.any((p) => p.contains('/api/scripts/trust')), isFalse);
      expect(api.posts.any((p) => p.contains('/run')), isTrue);
      expect(c.scripts.trusted, isFalse);
    });

    testWidgets('服务端 PIBUDDY_DISABLE_SCRIPTS:▷ 整个藏起来', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final c = _Fake();
      addTearDown(c.dispose);
      final api = _SpyApi(c.settings);
      c.api = api;
      c.scripts.disabled = true;
      c.scripts.scripts = [PbScript.fromMap(_script('hi', '打招呼'))];
      await tester.pumpWidget(_host(c));
      expect(_btn, findsNothing);
    });

    test('refresh 解析 trusted/disabled(旧服务端缺字段 → 默认信任、不隐藏)', () async {
      SharedPreferences.setMockInitialValues({});
      final c = _Fake();
      addTearDown(c.dispose);
      final api = _SpyApi(c.settings);
      api.getMap = {
        'scripts': [],
        'dir': '',
        'root': '',
        'generatePrompt': '',
        'regeneratePrompt': '',
        'trusted': false,
        'disabled': true,
      };
      await c.scripts.refresh(api, '/p', force: true);
      expect(c.scripts.trusted, isFalse);
      expect(c.scripts.disabled, isTrue);
      api.getMap = {'scripts': []}; // 旧服务端不带这两个字段
      await c.scripts.refresh(api, '/q', force: true);
      expect(c.scripts.trusted, isTrue);
      expect(c.scripts.disabled, isFalse);
    });
  });

  group('管理页双列卡片(原型拍板 b)', () {
    Future<ChatController> openManage(WidgetTester tester, ChatController c) async {
      SharedPreferences.setMockInitialValues({});
      addTearDown(c.dispose);
      c.api = Api(c.settings);
      await tester.pumpWidget(_host(c));
      await _openMenu(tester);
      await tester.tap(find.byKey(const ValueKey('menu-管理按钮')));
      await tester.pumpAndSettle();
      return c;
    }

    testWidgets('双列卡片:标题/标签/状态;点卡体还是进操作菜单', (tester) async {
      final c = _Fake();
      c.scripts.scripts = [
        PbScript.fromMap(_script('check', '检查', confirm: '会跑 analyze+test', params: [
          {'name': 'target', 'hasDefault': true, 'default': 'web'},
        ])),
        PbScript.fromMap(_script('deploy', '部署到测试', type: 'send', prompt: '部署')),
      ];
      await openManage(tester, c);
      expect(find.text('检查'), findsOneWidget);
      expect(find.text('部署到测试'), findsOneWidget);
      expect(find.text('需确认'), findsOneWidget); // 信息性标签,fsMicro
      expect(find.text('1 参数'), findsOneWidget);
      expect(find.text('—'), findsWidgets); // 没跑过的卡
      // 点卡体 → 操作菜单(不是直接跑)
      await tester.tap(find.text('检查'));
      await tester.pumpAndSettle();
      expect(find.text('改这个按钮'), findsOneWidget);
    });

    testWidgets('行内快捷钮:跑走 tapScript(带确认先弹框),改/删只预填给 AI', (tester) async {
      final c = _Fake();
      c.scripts.scripts = [
        PbScript.fromMap(_script('check', '检查', confirm: '会跑 analyze+test,大约 2 分钟')),
      ];
      await openManage(tester, c);
      await tester.tap(find.bySemanticsLabel('修改按钮 检查'));
      await tester.pumpAndSettle();
      expect(c.input.text, contains('请修改项目快捷按钮「检查」'));
      // 行内钮会先关掉管理页,每个动作都要重开
      await tester.tap(_btn);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('menu-管理按钮')));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('删除按钮 检查'));
      await tester.pumpAndSettle();
      expect(c.input.text, contains('请删除项目快捷按钮「检查」及脚本文件'));
      await tester.tap(_btn);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('menu-管理按钮')));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('运行 检查'));
      await tester.pumpAndSettle();
      expect(find.text('执行「检查」'), findsOneWidget); // @confirm 先弹框,没直接跑
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    });

    testWidgets('运行状态:运行中只标小点不显耗时;跑完显示相对时间', (tester) async {
      final c = _Fake();
      c.scripts.scripts = [
        PbScript.fromMap({..._script('check', '检查'), 'running': 'r1'}),
      ];
      final now = DateTime.now().millisecondsSinceEpoch;
      c.scripts.runs['r1'] = ScriptRun.fromMap({
        'id': 'r1',
        'scriptId': 'check',
        'title': '检查',
        'state': 'running',
        'startedAt': now,
      });
      c.scripts.lastRun['check'] = 'r1'; // 真实流程里 start() 记下
      // 运行中让 ▷ 转圈 ticker 每秒出帧,pumpAndSettle 不收敛,全程定步 pump
      SharedPreferences.setMockInitialValues({});
      addTearDown(c.dispose);
      c.api = Api(c.settings);
      await tester.pumpWidget(_host(c));
      await tester.tap(_btn);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('menu-管理按钮')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('运行中'), findsOneWidget); // 只标小点+文字,不显耗时
      c.scripts.runs['r1'] = ScriptRun.fromMap({
        'id': 'r1',
        'scriptId': 'check',
        'title': '检查',
        'state': 'done',
        'startedAt': now - 30000,
        'endedAt': now - 2000,
      });
      c.scripts.scripts[0] = c.scripts.scripts.single.copyWithRunning(null); // 真实流程:收尾时清掉按钮上的运行态
      c.notifyListeners();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('运行中'), findsNothing);
      expect(find.text('刚刚'), findsOneWidget); // 上次结果相对时间
    });
  });

  group('产物面板(评审:产物列全部历史)', () {
    test('OutputRec/RunOutput 解析:exists 缺省 true,显式 false 保留;cwd 带出', () {
      final rec = OutputRec.fromMap({
        'runId': 'r1', 'scriptId': 'mk', 'title': '造产物', 'state': 'done',
        'startedAt': 1000, 'endedAt': 2000, 'cwd': '/w',
        'outputs': [
          {'path': '/w/out/a.apk', 'name': 'a.apk', 'rel': 'out/a.apk', 'size': 21000000, 'fresh': true},
          {'path': '/w/out/old.apk', 'name': 'old.apk', 'rel': 'out/old.apk', 'size': 5, 'fresh': false, 'exists': false},
        ],
      });
      expect(rec.cwd, '/w');
      expect(rec.outputs[0].exists, isTrue, reason: '运行快照不带 exists,默认当还在');
      expect(rec.outputs[1].exists, isFalse, reason: '历史索引现查,清掉的标 false');
      // 运行快照里也没有 exists 字段:ScriptRun 解析同源默认
      final r = ScriptRun.fromMap({
        'id': 'r2', 'scriptId': 'mk', 'title': '造产物', 'state': 'done', 'startedAt': 1000,
        'outputs': [{'path': '/w/out/a.apk', 'name': 'a.apk', 'rel': 'out/a.apk', 'size': 1, 'fresh': true}],
      });
      expect(r.outputs.single.exists, isTrue);
    });

    testWidgets('▷ 菜单「产物下载」→ 面板按运行分组列出;已不在的行不可点', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final c = _Fake();
      addTearDown(c.dispose);
      final api = _SpyApi(c.settings);
      c.api = api;
      api.getMap = {
        'scripts': [
          {'id': 'mk', 'title': '造产物', 'file': '.agents/scripts/mk.sh', 'type': 'run'},
        ],
      };
      await c.scripts.refresh(api, '/w');
      api.getMap = {
        'outputs': [
          {
            'runId': 'r1', 'scriptId': 'mk', 'title': '造产物', 'state': 'done',
            'startedAt': DateTime.now().millisecondsSinceEpoch - 65000,
            'endedAt': DateTime.now().millisecondsSinceEpoch - 2000,
            'cwd': '/w',
            'outputs': [
              {'path': '/w/out/a.apk', 'name': 'a.apk', 'rel': 'out/a.apk', 'size': 21000000, 'fresh': true, 'exists': true},
              {'path': '/w/out/old.apk', 'name': 'old.apk', 'rel': 'out/old.apk', 'size': 5, 'fresh': false, 'exists': false},
            ],
          },
        ],
      };
      await tester.pumpWidget(_host(c));
      await tester.pump(const Duration(milliseconds: 400)); // refresh 落定
      await tester.tap(_btn);
      await tester.pump(const Duration(milliseconds: 400)); // 径向菜单展开
      await tester.tap(find.byKey(const ValueKey('menu-产物下载')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400)); // fetch 落定
      expect(find.text('产物下载'), findsOneWidget); // 面板标题(菜单入口已是图标条)
      expect(find.text('a.apk · 20.0M'), findsOneWidget);
      expect(find.text('old.apk · 5B'), findsOneWidget);
      expect(find.text('已不在'), findsOneWidget);
      expect(find.textContaining('完成'), findsWidgets, reason: '运行头带相对时间 + 状态');
      // 已不在的行 onTap 为 null:tap 不触发下载(launchUrl 在测试里本就会抛 MissingPluginException)
      await tester.tap(find.text('old.apk · 5B'), warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 200));
      // 存在的行 tap 会 launchUrl(测试环境抛插件异常),不点它,只验证行存在
    });

    testWidgets('产物面板空态:没有索引时显示引导文案', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final c = _Fake();
      addTearDown(c.dispose);
      final api = _SpyApi(c.settings);
      c.api = api;
      api.getMap = {'scripts': []};
      await c.scripts.refresh(api, '/w');
      api.getMap = {'outputs': []};
      await tester.pumpWidget(_host(c));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(_btn);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('menu-产物下载')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('还没有产物记录'), findsOneWidget);
    });
  });
}

ScriptRun _run(String id, {String state = 'done', String title = '检查', String scriptId = 'check'}) {
  final now = DateTime.now().millisecondsSinceEpoch;
  return ScriptRun(
    id: id, scriptId: scriptId, title: title,
    startedAt: now - 65000, endedAt: now - 2000, ms: 63000,
  )..state = state..logFile = '/tmp/pbs/$id.log';
}

Widget _pillHost(ChatController c) =>
    MaterialApp(home: Scaffold(body: Stack(children: [ScriptRunsPill(c)])));
