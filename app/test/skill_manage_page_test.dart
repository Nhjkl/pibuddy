import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/settings.dart';
import 'package:pibuddy_app/widgets/skill_manage_page.dart';

import 'support/fake_server.dart';

// 设置页「Skill 管理」:全量列表分组/置灰排序、全局开关与项目三态的请求体、搜索、详情、失败提示。
// 走 FakeApi(widget 测试不开真 socket)。

Map<String, dynamic> sk(
  String name, {
  String desc = '',
  String scope = 'user',
  String origin = 'top-level',
  String pkg = '',
  bool enabled = true,
  bool inherited = true,
  String state = 'inherit',
  bool valid = true,
  bool lock = false,
}) => {
  'name': name,
  'description': desc,
  'path': '/h/$name/SKILL.md',
  'source': scope == 'project' ? 'project' : 'global',
  'scope': scope,
  'origin': origin,
  'package': pkg,
  'enabled': enabled,
  'inheritedEnabled': inherited,
  'projectState': state,
  'valid': valid,
  'disableModelInvocation': lock,
};

Map<String, dynamic> pack(List<Map<String, dynamic>> skills) => {
  'skills': skills,
  'diagnostics': <Map<String, dynamic>>[],
  'trusted': true,
  'cwd': '/w/proj',
};

final alpha = sk('alpha', desc: '全局启用的');
final zeta = sk('zeta', desc: '全局已关', enabled: false, inherited: false);
final pkgtool = sk('pkgtool', desc: '包里的', origin: 'package', pkg: 'npm:pi-tools');
final proj = sk('proj', desc: '项目的', scope: 'project');

void main() {
  initTestEnv();

  late FakeApi api;
  late List<Map<String, dynamic>?> posts;
  late List<Map<String, dynamic>> skills;
  late void Function()? afterPost;

  setUp(() {
    posts = [];
    skills = [alpha, zeta, pkgtool, proj];
    afterPost = null;
    api = FakeApi();
    api.onGet = (p) => p == '/api/skills'
        ? pack(skills)
        : p == '/api/skill'
        ? {
            'body': '# alpha\n正文内容',
            'files': [
              {'rel': 'SKILL.md', 'size': 120},
            ],
            'mtime': '2026-12-11T10:00:00.000Z',
            'truncated': false,
          }
        : <String, dynamic>{};
    api.onPost = (p, body) {
      posts.add(body);
      afterPost?.call();
      return pack(skills);
    };
  });

  Future<void> pump(WidgetTester t) async {
    await t.pumpWidget(
      MaterialApp(
        home: SkillManagePage(settings: Settings()..cwd = '/w/proj', api: api),
      ),
    );
    await t.pumpAndSettle();
  }

  Finder rowOf(String name) =>
      find.ancestor(of: find.text(name), matching: find.byType(ListTile));

  testWidgets('全局视图:分组 + 开着的在前、关掉的置灰;项目项只读带锁;包项有徽标', (t) async {
    await pump(t);
    expect(find.text('全局 · 2'), findsOneWidget);
    expect(find.text('来自包 · 1'), findsOneWidget);
    expect(find.text('项目 · 只读 · 1'), findsOneWidget);
    // 列表顺序:alpha(开)在 zeta(关)前
    final ys = t.getCenter(find.text('alpha')).dy;
    expect(ys, lessThan(t.getCenter(find.text('zeta')).dy));
    final dim = t.widget<Opacity>(
      find.ancestor(of: find.text('zeta'), matching: find.byType(Opacity)).first,
    );
    expect(dim.opacity, 0.55);
    expect(find.byType(Switch), findsNWidgets(3)); // alpha/zeta/pkgtool;proj 是锁
    expect(
      find.descendant(of: rowOf('proj'), matching: find.byType(Switch)),
      findsNothing,
    );
    expect(
      find.descendant(of: rowOf('proj'), matching: find.byIcon(Icons.lock_outline)),
      findsOneWidget,
    );
    expect(find.text('pi-tools'), findsOneWidget); // 包徽标去 npm: 前缀
    expect(find.text('Skill 管理'), findsOneWidget);
  });

  testWidgets('全局视图 Switch:POST enabled=false,采用响应里的新列表置灰', (t) async {
    await pump(t);
    afterPost = () {
      skills = [sk('alpha', enabled: false, inherited: false), zeta, pkgtool, proj];
    };
    await t.tap(find.descendant(of: rowOf('alpha'), matching: find.byType(Switch)));
    await t.pumpAndSettle();
    expect(posts.last, {
      'path': '/h/alpha/SKILL.md',
      'scope': 'user',
      'enabled': false,
    });
    final dim = t.widget<Opacity>(
      find.ancestor(of: find.text('alpha'), matching: find.byType(Opacity)).first,
    );
    expect(dim.opacity, 0.55);
  });

  testWidgets('项目视图:全局项三态 chip → 菜单「本项目禁用」→ POST state=unload;项目项是 Switch', (t) async {
    await pump(t);
    await t.tap(find.text('本项目'));
    await t.pumpAndSettle();
    expect(find.text('项目 · /w/proj · 1'), findsOneWidget);
    expect(find.text('继承 · 关'), findsOneWidget); // zeta 继承态 = 全局已关
    expect(find.descendant(of: rowOf('proj'), matching: find.byType(Switch)), findsOneWidget);
    await t.tap(find.descendant(of: rowOf('alpha'), matching: find.text('继承 · 开')));
    await t.pumpAndSettle();
    await t.tap(find.text('本项目禁用'));
    await t.pumpAndSettle();
    expect(posts.last, {
      'path': '/h/alpha/SKILL.md',
      'scope': 'project',
      'state': 'unload',
    });
  });

  testWidgets('切换失败:服务端错误信息进 SnackBar,行不卡死', (t) async {
    await pump(t);
    api.onPost = (p, body) => throw ApiException(400, '{"error":"project skill 只能在项目视图切换"}');
    await t.tap(find.descendant(of: rowOf('alpha'), matching: find.byType(Switch)));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('project skill 只能在项目视图切换'), findsOneWidget);
  });

  testWidgets('搜索过滤;点行开详情:GET /api/skill 带 path,显示文件与正文', (t) async {
    await pump(t);
    await t.enterText(find.byType(TextField), '包');
    await t.pumpAndSettle();
    expect(find.text('pkgtool'), findsOneWidget);
    expect(find.text('alpha'), findsNothing);
    await t.enterText(find.byType(TextField), '');
    await t.pumpAndSettle();

    await t.tap(find.text('alpha'));
    await t.pumpAndSettle();
    expect(api.gets, contains('/api/skill'));
    expect(find.text('SKILL.md'), findsOneWidget); // 文件行
    expect(find.text('SKILL.md 正文'), findsOneWidget);
    expect(find.textContaining('正文内容'), findsOneWidget);
    expect(find.text('全局 · 模型可自动匹配'), findsOneWidget);
  });
}
