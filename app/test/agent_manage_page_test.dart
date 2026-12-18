import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/settings.dart';
import 'package:pibuddy_app/widgets/agent_manage_page.dart';

import 'support/fake_server.dart';

// 设置页「子代理」:分组/徽章/置灰排序、启停与删除的请求、未信任横幅、AI 极简创建、编辑表单校验。
// 走 FakeApi(widget 测试不开真 socket),与 skill_manage_page_test 同构。

Map<String, dynamic> ag(
  String name, {
  String desc = '',
  String scope = 'user',
  bool enabled = true,
  bool readonly = false,
  bool shadowed = false,
  String model = '',
  List<String> tools = const ['read', 'grep', 'find', 'ls'],
  String body = '',
}) => {
  'name': name,
  'description': desc,
  'scope': scope,
  'path': scope == 'project'
      ? '/w/proj/.pi/agents/$name.md'
      : '/h/agents/$name.md',
  'body': body,
  'tools': tools,
  'model': model,
  'thinking': '',
  'enabled': enabled,
  'readonly': readonly,
  'shadowed': shadowed,
};

Map<String, dynamic> pack(
  List<Map<String, dynamic>> agents, {
  bool trusted = true,
}) => {
  'agents': agents,
  'trusted': trusted,
  'cwd': '/w/proj',
  'userDir': '/h/agents',
};

void main() {
  tearDown(resetTestEnv);
  initTestEnv();

  late FakeApi api;
  late List<Map<String, dynamic>> bodies;
  late List<Map<String, dynamic>> agents;
  late bool trusted;

  setUp(() {
    bodies = [];
    agents = [
      ag('alpha', desc: '全局启用的', body: '你是文档助手'),
      ag('zeta', desc: '全局已关', enabled: false),
      ag('proj', desc: '项目被遮蔽', scope: 'project', shadowed: true),
      ag('ro', desc: '只读调研', readonly: true, model: 'bigmodel/glm-5.4'),
    ];
    trusted = true;
    api = FakeApi();
    api.onGet = (p) {
      if (p == '/api/agents') return pack(agents, trusted: trusted);
      if (p == '/api/models') {
        return {
          'models': [
            {'id': 'prov/glm-5.4', 'name': 'GLM 5.4'},
            {'id': 'prov/mini', 'name': ''},
          ],
        };
      }
      return <String, dynamic>{};
    };
    api.onPost = (p, body) {
      final b = body ?? <String, dynamic>{};
      bodies.add(b);
      if (p.startsWith('/api/skills/trust')) {
        trusted = true; // 与真服务端一致:信任后重拉返回 true
      }
      // toggle:把对应项翻面,验证响应刷新
      if (p.startsWith('/api/agent/toggle') && b['path'] is String) {
        agents = [
          for (final a in agents)
            if (a['path'] == b['path'])
              {...a, 'enabled': a['enabled'] != true}
            else
              a,
        ];
      }
      return pack(agents, trusted: trusted);
    };
    api.onDelete = (p) {
      final path = Uri.parse(p).queryParameters['path'];
      agents = [
        for (final a in agents)
          if (a['path'] != path) a,
      ];
      return pack(agents, trusted: trusted);
    };
  });

  String? popped; // AI 创建回传给上层的提示词

  Future<void> pump(WidgetTester t, {bool settle = true}) async {
    popped = null;
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) => TextButton(
            onPressed: () async {
              popped = await Navigator.push<String>(
                ctx,
                MaterialPageRoute(
                  builder: (_) => AgentManagePage(
                    settings: Settings()..cwd = '/w/proj',
                    api: api,
                  ),
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    if (settle) {
      await t.pumpAndSettle();
    } else {
      await t.pump();
      await t.pump(
        const Duration(milliseconds: 400),
      ); // 过渡完成即可,首屏 GET 仍在途不 settle
    }
  }

  Finder rowOf(String name) =>
      find.ancestor(of: find.text(name), matching: find.byType(ListTile));

  testWidgets('分组与置灰:启用在前禁用沉底;只读/遮蔽/模型徽章', (t) async {
    await pump(t);
    expect(find.text('全局 · 3'), findsOneWidget); // alpha + ro + zeta(关)
    expect(find.text('项目 · 只读 · 1'), findsOneWidget);
    // 组内启用在前、禁用沉底
    final ys = [
      for (final n in ['alpha', 'ro', 'zeta']) t.getCenter(find.text(n)).dy,
    ];
    expect(ys[0], lessThan(ys[1]));
    expect(ys[1], lessThan(ys[2]));
    // 禁用置灰 0.55
    final dim = t.widget<Opacity>(
      find
          .ancestor(of: find.text('zeta'), matching: find.byType(Opacity))
          .first,
    );
    expect(dim.opacity, 0.55);
    // 徽章:只读 + 模型短名(去命名空间)
    expect(
      find.descendant(of: rowOf('ro'), matching: find.text('只读')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: rowOf('ro'), matching: find.text('glm-5.4')),
      findsOneWidget,
    );
    // 遮蔽徽章在项目 tab
    await t.tap(find.text('本项目'));
    await t.pumpAndSettle();
    expect(
      find.descendant(of: rowOf('proj'), matching: find.text('被全局遮蔽')),
      findsOneWidget,
    );
  });

  testWidgets('未信任横幅:本项目显示,信任按钮发 /api/skills/trust 并重拉', (t) async {
    trusted = false;
    await pump(t);
    await t.tap(find.text('本项目'));
    await t.pumpAndSettle();
    expect(find.textContaining('还没被 Pi 信任'), findsOneWidget);
    expect(find.textContaining('trust.json'), findsOneWidget);
    final before = api.gets.where((p) => p == '/api/agents').length;
    await t.tap(find.text('信任本项目'));
    await t.pumpAndSettle();
    expect(api.posts.any((p) => p.startsWith('/api/skills/trust')), isTrue);
    // 信任后重拉了列表
    expect(
      api.gets.where((p) => p == '/api/agents').length,
      greaterThan(before),
    );
    expect(find.textContaining('还没被 Pi 信任'), findsNothing); // trusted 翻回 true
  });

  testWidgets('启停:行内开关发 /api/agent/toggle 带 path,响应刷新开关状态', (t) async {
    await pump(t);
    final sw = find.descendant(
      of: rowOf('alpha'),
      matching: find.byType(Switch),
    );
    expect(t.widget<Switch>(sw).value, isTrue);
    await t.tap(sw);
    await t.pumpAndSettle();
    expect(api.posts.any((p) => p.startsWith('/api/agent/toggle')), isTrue);
    expect(bodies.last, {'path': '/h/agents/alpha.md'});
    expect(t.widget<Switch>(sw).value, isFalse);
  });

  testWidgets('交错加载:先发的旧响应晚到,不覆盖信任后的新目录', (t) async {
    final c1 = Completer<Map<String, dynamic>>();
    final c2 = Completer<Map<String, dynamic>>();
    final c3 = Completer<Map<String, dynamic>>();
    final gets = [c1.future, c2.future, c3.future];
    var gi = 0;
    trusted = false;
    api.onGet = (p) => p == '/api/agents' ? gets[gi++] : <String, dynamic>{};
    final fresh = pack([ag('beta', desc: '信任后可见', scope: 'project')]);
    api.onPost = (p, body) {
      if (p.startsWith('/api/skills/trust')) trusted = true;
      return fresh;
    };

    await pump(
      t,
      settle: false,
    ); // initState _reload → GET#1(c1) 在途:_cat 为空时全屏转圈,不能 settle
    c1.complete(pack(agents, trusted: false));
    await t.pumpAndSettle();
    await t.tap(find.text('本项目'));
    await t.pumpAndSettle();
    expect(find.textContaining('还没被 Pi 信任'), findsOneWidget);

    await t.tap(find.byTooltip('刷新')); // GET#2(c2)在途
    await t.pumpAndSettle();
    await t.tap(find.text('信任本项目')); // POST 即回 → 重拉 → GET#3(c3)在途
    await t.pumpAndSettle();
    expect(gi, 3);

    c3.complete(fresh); // 新响应先落:beta 可见、横幅消失
    await t.pumpAndSettle();
    expect(find.text('beta'), findsOneWidget);
    expect(find.textContaining('还没被 Pi 信任'), findsNothing);

    c2.complete(pack(agents, trusted: false)); // 旧响应晚到
    await t.pumpAndSettle();
    expect(find.text('beta'), findsOneWidget); // 没被旧目录覆盖
    expect(find.text('proj'), findsNothing); // 旧目录的项目组没覆盖回来
    expect(find.textContaining('还没被 Pi 信任'), findsNothing); // 横幅也没回来
  });

  testWidgets('交错加载:启停结果先落,在途列表请求晚到不覆盖开关状态', (t) async {
    final c2 = Completer<Map<String, dynamic>>();
    var n = 0;
    api.onGet = (p) {
      if (p != '/api/agents') return <String, dynamic>{};
      n++;
      return n == 1
          ? Future.value(pack(agents, trusted: trusted))
          : c2.future; // 刷新发起的 GET 挂在 c2 上
    };
    await pump(t);
    await t.pumpAndSettle();
    Finder sw() =>
        find.descendant(of: rowOf('alpha'), matching: find.byType(Switch));
    expect(t.widget<Switch>(sw()).value, isTrue);

    await t.tap(find.byTooltip('刷新')); // GET#2 在途(刷新钮此时已禁用,但行仍在)
    await t.pumpAndSettle();
    await t.tap(sw()); // toggle:POST 返回翻面后的包 → adopt + invalidate
    await t.pumpAndSettle();
    expect(t.widget<Switch>(sw()).value, isFalse);

    c2.complete(pack([ag('alpha')], trusted: true)); // 旧 GET 晚到:alpha 还是开着
    await t.pumpAndSettle();
    expect(t.widget<Switch>(sw()).value, isFalse); // 没被旧响应覆盖回 true
  });

  testWidgets('删除:菜单 → 确认弹窗;取消不发请求,确认才 DELETE 并移除行', (t) async {
    await pump(t);
    await t.tap(find.byType(PopupMenuButton<String>).first);
    await t.pumpAndSettle();
    await t.tap(find.text('删除').last);
    await t.pumpAndSettle();
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    expect(api.deletes, isEmpty);

    await t.tap(find.byType(PopupMenuButton<String>).first);
    await t.pumpAndSettle();
    await t.tap(find.text('删除').last);
    await t.pumpAndSettle();
    expect(find.text('删除子代理'), findsOneWidget);
    await t.tap(find.text('删除'));
    await t.pumpAndSettle();
    expect(
      api.deletes.where((p) => p.startsWith('/api/agent?path=')),
      hasLength(1),
    );
    expect(find.text('alpha'), findsNothing);
  });

  testWidgets('全局视图:项目组真只读——无开关无菜单,锁图标,点行仍可看详情', (t) async {
    await pump(t);
    // proj 行:无开关、无更多操作菜单,只有锁图标
    expect(
      find.descendant(of: rowOf('proj'), matching: find.byType(Switch)),
      findsNothing,
    );
    expect(
      find.descendant(
        of: rowOf('proj'),
        matching: find.byType(PopupMenuButton<String>),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: rowOf('proj'),
        matching: find.byIcon(Icons.lock_outline),
      ),
      findsOneWidget,
    );
    // 全局行不受影响:仍有开关与菜单
    expect(
      find.descendant(of: rowOf('alpha'), matching: find.byType(Switch)),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: rowOf('alpha'),
        matching: find.byType(PopupMenuButton<String>),
      ),
      findsOneWidget,
    );
    // 只读仍可看:点行开详情底单
    await t.tap(rowOf('proj'));
    await t.pumpAndSettle();
    expect(find.text('继承父会话'), findsOneWidget); // 详情底单的模型行
    t.state<NavigatorState>(find.byType(Navigator)).pop();
    await t.pumpAndSettle();
    // 切到「本项目」视图:proj 行恢复可操作(有菜单与开关)
    await t.tap(find.text('本项目'));
    await t.pumpAndSettle();
    expect(
      find.descendant(
        of: rowOf('proj'),
        matching: find.byType(PopupMenuButton<String>),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: rowOf('proj'), matching: find.byType(Switch)),
      findsOneWidget,
    );
  });

  testWidgets('详情:点行开只读底单,显示字段与正文', (t) async {
    await pump(t);
    await t.tap(rowOf('alpha'));
    await t.pumpAndSettle();
    expect(find.text('正文(系统提示)'), findsOneWidget);
    expect(find.text('继承父会话'), findsOneWidget);
    expect(find.text('全局'), findsWidgets); // 作用域行 + 页面 tab
    t.state<NavigatorState>(find.byType(Navigator)).pop();
    await t.pumpAndSettle();
    expect(find.text('正文(系统提示)'), findsNothing);
  });

  testWidgets('AI 创建:空描述禁用;提交组装提示词(目标目录/模型/思考)并回传上页', (t) async {
    await pump(t);
    await t.tap(find.byIcon(Icons.add_rounded));
    await t.pumpAndSettle();
    expect(find.text('AI 创建子代理'), findsOneWidget);
    FilledButton go() =>
        t.widget<FilledButton>(find.widgetWithText(FilledButton, 'AI 生成并创建'));
    expect(go().onPressed, isNull, reason: '空描述时按钮禁用');

    await t.enterText(find.byType(TextField).first, '审查我的代码改动');
    await t.pumpAndSettle();
    expect(go().onPressed, isNotNull);
    await t.tap(find.text('继承父会话').first); // 打开模型下拉
    await t.pumpAndSettle();
    await t.tap(find.text('GLM 5.4'));
    await t.pumpAndSettle();
    await t.tap(find.text('低'));
    await t.pumpAndSettle();
    await t.tap(find.text('AI 生成并创建'));
    await t.pumpAndSettle();
    // 底单关、页面也关,提示词回传给上层(由上层新开临时会话发送)
    expect(find.text('AI 创建子代理'), findsNothing);
    expect(popped, isNotNull);
    final p = popped!;
    expect(p, contains('审查我的代码改动'));
    expect(p, contains('/h/agents'), reason: '全局级目标目录来自服务端 userDir');
    expect(p, contains('model: prov/glm-5.4'));
    expect(p, contains('thinking: low'));
    expect(
      p,
      contains('read,grep,find,ls,bash,write,edit'),
      reason: '工具口径写进提示词',
    );
    expect(
      api.posts.where((x) => x.startsWith('/api/agent/generate')),
      isEmpty,
      reason: '不再调生成接口',
    );
  });

  testWidgets('AI 创建:项目 tab 下目标目录为工作区 .pi/agents;模型思考留空写「省略」', (t) async {
    await pump(t);
    await t.tap(find.text('本项目'));
    await t.pumpAndSettle();
    await t.tap(find.byIcon(Icons.add_rounded));
    await t.pumpAndSettle();
    expect(find.text('创建到:本项目'), findsOneWidget);
    await t.enterText(find.byType(TextField).first, '调研依赖');
    await t.pumpAndSettle();
    await t.tap(find.text('AI 生成并创建'));
    await t.pumpAndSettle();
    final p = popped!;
    expect(p, contains('/w/proj/.pi/agents'));
    expect(p, contains('省略 model 行'));
    expect(p, contains('省略 thinking 行'));
  });

  testWidgets('编辑:只读开关清掉非只读工具并禁选', (t) async {
    await pump(t);
    await t.tap(find.byType(PopupMenuButton<String>).first);
    await t.pumpAndSettle();
    await t.tap(find.text('编辑'));
    await t.pumpAndSettle();
    // 勾一个写工具,再开只读 → 被清回四件套且写工具禁选
    await t.tap(find.text('bash'));
    await t.pumpAndSettle();
    await t.tap(find.text('只读模式'));
    await t.pumpAndSettle();
    final bashChip = t.widget<FilterChip>(
      find.widgetWithText(FilterChip, 'bash'),
    );
    expect(bashChip.onSelected, isNull);
    await t.tap(find.text('保存'));
    await t.pumpAndSettle();
    expect(
      bodies.last,
      isA<Map>()
          .having((m) => m['tools'], 'tools', ['read', 'grep', 'find', 'ls'])
          .having((m) => m['readonly'], 'readonly', true)
          .having((m) => m['scope'], 'scope', 'user'),
    );
  });

  testWidgets('编辑:名称锁定、初始值填充、payload 带 overwrite', (t) async {
    await pump(t);
    await t.tap(find.byType(PopupMenuButton<String>).first);
    await t.pumpAndSettle();
    await t.tap(find.text('编辑'));
    await t.pumpAndSettle();
    final nameField = t.widget<TextField>(
      find.widgetWithText(TextField, 'alpha'),
    );
    expect(nameField.enabled, isFalse); // 编辑锁定名称
    expect(find.widgetWithText(TextField, '你是文档助手'), findsOneWidget); // 正文填充
    await t.tap(find.text('保存'));
    await t.pumpAndSettle();
    final body = bodies.last;
    expect(body['overwrite'], isTrue);
    expect(body['name'], 'alpha');
    expect(body['scope'], 'user'); // 用原文件作用域,不用页面当前 tab
    expect(find.text('编辑子代理'), findsNothing); // 成功后关表单
  });
}
