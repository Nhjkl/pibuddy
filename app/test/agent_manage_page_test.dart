import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/settings.dart';
import 'package:pibuddy_app/widgets/agent_manage_page.dart';

import 'support/fake_server.dart';

// 设置页「子代理」:分组/徽章/置灰排序、启停与删除的请求、未信任横幅、新建/编辑表单的校验与 payload。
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
  'path': scope == 'project' ? '/w/proj/.pi/agents/$name.md' : '/h/agents/$name.md',
  'body': body,
  'tools': tools,
  'model': model,
  'thinking': '',
  'enabled': enabled,
  'readonly': readonly,
  'shadowed': shadowed,
};

Map<String, dynamic> pack(List<Map<String, dynamic>> agents, {bool trusted = true}) =>
    {'agents': agents, 'trusted': trusted, 'cwd': '/w/proj'};

void main() {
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
    api.onGet = (p) => p == '/api/agents' ? pack(agents, trusted: trusted) : <String, dynamic>{};
    api.onPost = (p, body) {
      final b = body ?? <String, dynamic>{};
      bodies.add(b);
      if (p.startsWith('/api/skills/trust')) trusted = true; // 与真服务端一致:信任后重拉返回 true
      // toggle:把对应项翻面,验证响应刷新
      if (p.startsWith('/api/agent/toggle') && b['path'] is String) {
        agents = [
          for (final a in agents)
            if (a['path'] == b['path']) {...a, 'enabled': a['enabled'] != true} else a,
        ];
      }
      return pack(agents, trusted: trusted);
    };
    api.onDelete = (p) {
      final path = Uri.parse(p).queryParameters['path'];
      agents = [for (final a in agents) if (a['path'] != path) a];
      return pack(agents, trusted: trusted);
    };
  });

  Future<void> pump(WidgetTester t) async {
    await t.pumpWidget(
      MaterialApp(home: AgentManagePage(settings: Settings()..cwd = '/w/proj', api: api)),
    );
    await t.pumpAndSettle();
  }

  Finder rowOf(String name) => find.ancestor(of: find.text(name), matching: find.byType(ListTile));

  testWidgets('分组与置灰:启用在前禁用沉底;只读/遮蔽/模型徽章', (t) async {
    await pump(t);
    expect(find.text('全局 · 3'), findsOneWidget); // alpha + ro + zeta(关)
    expect(find.text('项目 · 只读 · 1'), findsOneWidget);
    // 组内启用在前、禁用沉底
    final ys = [for (final n in ['alpha', 'ro', 'zeta']) t.getCenter(find.text(n)).dy];
    expect(ys[0], lessThan(ys[1]));
    expect(ys[1], lessThan(ys[2]));
    // 禁用置灰 0.55
    final dim = t.widget<Opacity>(
      find.ancestor(of: find.text('zeta'), matching: find.byType(Opacity)).first,
    );
    expect(dim.opacity, 0.55);
    // 徽章:只读 + 模型短名(去命名空间)
    expect(find.descendant(of: rowOf('ro'), matching: find.text('只读')), findsOneWidget);
    expect(find.descendant(of: rowOf('ro'), matching: find.text('glm-5.4')), findsOneWidget);
    // 遮蔽徽章在项目 tab
    await t.tap(find.text('本项目'));
    await t.pumpAndSettle();
    expect(find.descendant(of: rowOf('proj'), matching: find.text('被全局遮蔽')), findsOneWidget);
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
    expect(api.gets.where((p) => p == '/api/agents').length, greaterThan(before));
    expect(find.textContaining('还没被 Pi 信任'), findsNothing); // trusted 翻回 true
  });

  testWidgets('启停:行内开关发 /api/agent/toggle 带 path,响应刷新开关状态', (t) async {
    await pump(t);
    final sw = find.descendant(of: rowOf('alpha'), matching: find.byType(Switch));
    expect(t.widget<Switch>(sw).value, isTrue);
    await t.tap(sw);
    await t.pumpAndSettle();
    expect(api.posts.any((p) => p.startsWith('/api/agent/toggle')), isTrue);
    expect(bodies.last, {'path': '/h/agents/alpha.md'});
    expect(t.widget<Switch>(sw).value, isFalse);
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
    expect(api.deletes.where((p) => p.startsWith('/api/agent?path=')), hasLength(1));
    expect(find.text('alpha'), findsNothing);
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

  testWidgets('新建:表单校验 + 默认 payload(小写化、四件套工具、默认作用域)', (t) async {
    await pump(t);
    await t.tap(find.byIcon(Icons.add_rounded));
    await t.pumpAndSettle();
    // 非法名(中文被输入过滤器剥掉)→ 校验拦截,不发请求
    await t.enterText(find.byType(TextFormField).at(0), '新代理');
    await t.enterText(find.byType(TextFormField).at(1), '写文档的');
    await t.tap(find.text('保存'));
    await t.pumpAndSettle();
    expect(find.text('起个名字'), findsOneWidget);
    expect(bodies, isEmpty);

    // 合法名:输入自动转小写
    await t.enterText(find.byType(TextFormField).at(0), 'Doc-Review');
    await t.pumpAndSettle();
    await t.tap(find.text('保存'));
    await t.pumpAndSettle();
    expect(api.posts.any((p) => p.startsWith('/api/agent?')), isTrue);
    expect(bodies.last, {
      'name': 'doc-review',
      'description': '写文档的',
      'scope': 'user',
      'tools': ['read', 'grep', 'find', 'ls'],
      'model': '',
      'thinking': '',
      'readonly': false,
      'enabled': true,
      'body': '',
    });
    expect(find.text('新建子代理'), findsNothing); // 成功后关表单
  });

  testWidgets('新建:只读开关清掉非只读工具并禁选;项目作用域进 payload', (t) async {
    await pump(t);
    await t.tap(find.text('本项目'));
    await t.pumpAndSettle();
    await t.tap(find.byIcon(Icons.add_rounded));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextFormField).at(0), 'probe');
    await t.enterText(find.byType(TextFormField).at(1), '调研的');
    // 勾一个写工具,再开只读 → 被清回四件套且写工具禁选
    await t.tap(find.text('bash'));
    await t.pumpAndSettle();
    await t.tap(find.text('只读模式'));
    await t.pumpAndSettle();
    final bashChip = t.widget<FilterChip>(find.widgetWithText(FilterChip, 'bash'));
    expect(bashChip.onSelected, isNull);
    await t.tap(find.text('保存'));
    await t.pumpAndSettle();
    expect(bodies.last, isA<Map>().having(
      (m) => m['tools'],
      'tools',
      ['read', 'grep', 'find', 'ls'],
    ).having((m) => m['scope'], 'scope', 'project').having((m) => m['readonly'], 'readonly', true));
  });

  testWidgets('编辑:名称锁定、初始值填充、payload 带 overwrite', (t) async {
    await pump(t);
    await t.tap(find.byType(PopupMenuButton<String>).first);
    await t.pumpAndSettle();
    await t.tap(find.text('编辑'));
    await t.pumpAndSettle();
    final nameField = t.widget<TextField>(find.widgetWithText(TextField, 'alpha'));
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
