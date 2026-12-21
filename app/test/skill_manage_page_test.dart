import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/settings.dart';
import 'package:pibuddy_app/skill_prefs.dart';
import 'package:pibuddy_app/store.dart';
import 'package:pibuddy_app/widgets/skill_manage_page.dart';

import 'support/fake_server.dart';
import 'support/prefs.dart';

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
final pkgtool = sk(
  'pkgtool',
  desc: '包里的',
  origin: 'package',
  pkg: 'npm:pi-tools',
);
final proj = sk('proj', desc: '项目的', scope: 'project');

void main() {
  tearDown(resetTestEnv);
  initTestEnv();

  late FakeApi api;
  late List<Map<String, dynamic>?> posts;
  late List<Map<String, dynamic>> skills;
  late List<Map<String, dynamic>> diags;
  late void Function()? afterPost;

  setUp(() {
    posts = [];
    skills = [alpha, zeta, pkgtool, proj];
    diags = [];
    afterPost = null;
    api = FakeApi();
    api.onGet = (p) => p == '/api/skills'
        ? {...pack(skills), 'diagnostics': diags}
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

  Future<void> pump(
    WidgetTester t, {
    void Function(String prompt)? onPrefill,
  }) async {
    await t.pumpWidget(
      MaterialApp(
        home: SkillManagePage(
          settings: Settings()..cwd = '/w/proj',
          api: api,
          onPrefill: onPrefill,
        ),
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
      find
          .ancestor(of: find.text('zeta'), matching: find.byType(Opacity))
          .first,
    );
    expect(dim.opacity, 0.55);
    expect(find.byType(Switch), findsNWidgets(3)); // alpha/zeta/pkgtool;proj 是锁
    expect(
      find.descendant(of: rowOf('proj'), matching: find.byType(Switch)),
      findsNothing,
    );
    expect(
      find.descendant(
        of: rowOf('proj'),
        matching: find.byIcon(Icons.lock_outline),
      ),
      findsOneWidget,
    );
    expect(find.text('pi-tools'), findsOneWidget); // 包徽标去 npm: 前缀
    expect(find.text('Skill 管理'), findsOneWidget);
  });

  testWidgets('全局视图 Switch:POST enabled=false,采用响应里的新列表置灰', (t) async {
    await pump(t);
    afterPost = () {
      skills = [
        sk('alpha', enabled: false, inherited: false),
        zeta,
        pkgtool,
        proj,
      ];
    };
    await t.tap(
      find.descendant(of: rowOf('alpha'), matching: find.byType(Switch)),
    );
    await t.pumpAndSettle();
    expect(posts.last, {
      'path': '/h/alpha/SKILL.md',
      'scope': 'user',
      'enabled': false,
    });
    final dim = t.widget<Opacity>(
      find
          .ancestor(of: find.text('alpha'), matching: find.byType(Opacity))
          .first,
    );
    expect(dim.opacity, 0.55);
  });

  testWidgets('项目视图:全局项三态 chip → 菜单「本项目禁用」→ POST state=unload;项目项是 Switch', (
    t,
  ) async {
    await pump(t);
    await t.tap(find.text('本项目'));
    await t.pumpAndSettle();
    expect(find.text('项目 · /w/proj · 1'), findsOneWidget);
    expect(find.text('继承 · 关'), findsOneWidget); // zeta 继承态 = 全局已关
    expect(
      find.descendant(of: rowOf('proj'), matching: find.byType(Switch)),
      findsOneWidget,
    );
    await t.tap(
      find.descendant(of: rowOf('alpha'), matching: find.text('继承 · 开')),
    );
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
    api.onPost = (p, body) =>
        throw ApiException(400, '{"error":"project skill 只能在项目视图切换"}');
    await t.tap(
      find.descendant(of: rowOf('alpha'), matching: find.byType(Switch)),
    );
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

  testWidgets('管理页无新建入口,详情页只读(无改/删/仅命令触发动作,保留置顶)', (t) async {
    MemStore.install();
    await pump(t);
    expect(find.byIcon(Icons.add_rounded), findsNothing);
    await t.tap(find.text('alpha'));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('skill-pin-button')), findsOneWidget);
    expect(find.text('让 AI 修改'), findsNothing);
    expect(find.text('删除'), findsNothing);
    expect(find.byKey(const ValueKey('skill-invocation-switch')), findsNothing);
    await t.tap(find.byKey(const ValueKey('skill-pin-button')));
    await t.pumpAndSettle();
    expect(SkillPrefs.instance.isPinned('alpha'), isTrue);
    expect((Store.instance as MemStore).list(K.skillPins), ['alpha']);
  });

  testWidgets('诊断每条带「交给 AI 修」:点它 → onPrefill 收到含诊断文本的修复提示词', (t) async {
    diags = [
      {
        'path': '/h/.pi/skills/broken/SKILL.md',
        'message': 'missing description',
      },
    ];
    final got = <String>[];
    await pump(t, onPrefill: got.add);
    expect(find.text('1 个 skill 加载异常,已被忽略:'), findsOneWidget);
    await t.tap(find.text('交给 AI 修'));
    await t.pumpAndSettle();
    expect(got, hasLength(1));
    expect(got.single, contains('missing description'));
    expect(got.single, contains('broken'));
  });

  testWidgets('详情置顶按钮同步管理页图钉图标,用过的 skill 显示「上次用」', (t) async {
    MemStore.install();
    await SkillPrefs.instance.markUsed('alpha');
    await pump(t);
    expect(find.byIcon(Icons.push_pin_rounded), findsNothing);
    await t.tap(find.text('alpha'));
    await t.pumpAndSettle();
    expect(find.text('上次用'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('skill-pin-button')));
    await t.pumpAndSettle();
    expect(find.text('全局 · 已置顶 · 模型可自动匹配'), findsOneWidget);
    await t.tap(find.byTooltip('关闭'));
    await t.pumpAndSettle();
    expect(find.byIcon(Icons.push_pin_rounded), findsOneWidget);
  });

  testWidgets(
    '项目视图未信任:横幅带「信任本项目」→ POST /api/skills/trust → 采用响应里的 trusted=true,横幅消失',
    (t) async {
      var trusted = false;
      api.onGet = (p) => p == '/api/skills'
          ? {...pack(skills), 'trusted': trusted}
          : <String, dynamic>{};
      api.onPost = (p, body) {
        posts.add(body);
        trusted = true;
        return pack(skills);
      };
      await pump(t);
      await t.tap(find.text('本项目'));
      await t.pumpAndSettle();
      expect(find.text('信任本项目'), findsOneWidget);
      expect(find.textContaining('还没被 Pi 信任'), findsOneWidget);

      await t.tap(find.text('信任本项目'));
      await t.pumpAndSettle();
      expect(api.posts.single, startsWith('/api/skills/trust?cwd=%2Fw%2Fproj'));
      expect(find.text('信任本项目'), findsNothing);
      expect(find.text('项目 · /w/proj · 1'), findsOneWidget);
    },
  );

  testWidgets('交错加载:信任结果先落,在途列表请求晚到不覆盖横幅与列表', (t) async {
    final stale = {...pack(skills), 'trusted': false};
    final fresh = pack([sk('beta', desc: '信任后新增', scope: 'project')]);
    final c1 = Completer<Map<String, dynamic>>();
    final c2 = Completer<Map<String, dynamic>>();
    var gi = 0;
    api.onGet = (p) {
      if (p != '/api/skills') return <String, dynamic>{};
      gi++;
      return gi == 1 ? c1.future : c2.future;
    };
    api.onPost = (p, body) {
      posts.add(body);
      return fresh;
    };

    await t.pumpWidget(
      MaterialApp(
        home: SkillManagePage(settings: Settings()..cwd = '/w/proj', api: api),
      ),
    ); // initState _reload → GET#1(c1) 在途:_cat 为空时全屏转圈,不能 settle
    c1.complete(stale);
    await t.pumpAndSettle();
    await t.tap(find.text('本项目'));
    await t.pumpAndSettle();
    expect(find.textContaining('还没被 Pi 信任'), findsOneWidget);

    await t.tap(find.byTooltip('刷新')); // GET#2(c2)在途
    await t.pumpAndSettle();
    await t.tap(find.text('信任本项目')); // POST 即回 → adopt + invalidate
    await t.pumpAndSettle();
    expect(gi, 2);
    expect(find.text('beta'), findsOneWidget);
    expect(find.textContaining('还没被 Pi 信任'), findsNothing);

    c2.complete(stale); // 旧 GET 晚到
    await t.pumpAndSettle();
    expect(find.text('beta'), findsOneWidget); // 新列表保住
    expect(find.text('proj'), findsNothing); // 旧列表没覆盖回来
    expect(find.textContaining('还没被 Pi 信任'), findsNothing); // 横幅没被带回来
  });

  testWidgets('口径统一:source=project 而 scope 缺省(旧服务端载荷)也按项目处理', (t) async {
    skills = [
      {
        'name': 'legacy',
        'description': '只有 source 的旧载荷',
        'path': '/h/legacy/SKILL.md',
        'source': 'project', // 无 scope 键 → SkillInfo.scope == ''
      },
    ];
    await pump(t);
    // 全局视图:进「项目 · 只读」组带锁,不进全局组
    expect(find.text('项目 · 只读 · 1'), findsOneWidget);
    expect(find.text('全局 · 1'), findsNothing);
    expect(
      find.descendant(
        of: rowOf('legacy'),
        matching: find.byIcon(Icons.lock_outline),
      ),
      findsOneWidget,
    );
    // 项目视图:算项目项,可正常开关(Switch)
    await t.tap(find.text('本项目'));
    await t.pumpAndSettle();
    expect(find.text('项目 · /w/proj · 1'), findsOneWidget);
    expect(
      find.descendant(of: rowOf('legacy'), matching: find.byType(Switch)),
      findsOneWidget,
    );
  });

  testWidgets('口径统一:scope=project 但 inheritedGlobal=true(项目数组引进的全局项)进全局组可切换', (
    t,
  ) async {
    skills = [
      {
        ...sk('shared', desc: '被项目数组引进的全局项', scope: 'project'),
        'inheritedGlobal': true,
      },
    ];
    await pump(t);
    // 全局视图:进「全局」组带 Switch,不进「项目 · 只读」组不带锁
    expect(find.text('全局 · 1'), findsOneWidget);
    expect(find.text('项目 · 只读 · 1'), findsNothing);
    expect(
      find.descendant(
        of: rowOf('shared'),
        matching: find.byIcon(Icons.lock_outline),
      ),
      findsNothing,
    );
    expect(
      find.descendant(of: rowOf('shared'), matching: find.byType(Switch)),
      findsOneWidget,
    );
    await t.tap(
      find.descendant(of: rowOf('shared'), matching: find.byType(Switch)),
    );
    await t.pumpAndSettle();
    expect(posts.last, {
      'path': '/h/shared/SKILL.md',
      'scope': 'user',
      'enabled': false,
    });
  });
}
