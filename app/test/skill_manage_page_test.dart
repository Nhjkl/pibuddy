import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/settings.dart';
import 'package:pibuddy_app/skill_info.dart';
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
final pkgtool = sk('pkgtool', desc: '包里的', origin: 'package', pkg: 'npm:pi-tools');
final proj = sk('proj', desc: '项目的', scope: 'project');

void main() {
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

  Future<void> pump(WidgetTester t, {void Function(String prompt)? onPrefill}) async {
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

  testWidgets('新建:名字/用途校验;合法时交给 AI → onPrefill 收到含位置与规范的提示词,表单关闭', (t) async {
    final got = <String>[];
    await pump(t, onPrefill: got.add);
    await t.tap(find.byIcon(Icons.add_rounded));
    await t.pumpAndSettle();
    expect(find.text('新建 skill'), findsOneWidget);
    expect(find.text('全局'), findsWidgets); // 范围段(页面的范围条也有同名文字)
    expect(find.textContaining('由当前会话的 AI'), findsOneWidget);
    final name = find.byWidgetPredicate((w) => w is TextField && w.decoration?.labelText == '名称');
    final purpose = find.byWidgetPredicate((w) => w is TextField && w.decoration?.labelText == '一句话用途');
    final submit = find.ancestor(
      of: find.text('交给 AI 创建'),
      matching: find.byWidgetPredicate((w) => w is FilledButton),
    );
    // 非法名:错误提示 + 提交不可用
    await t.enterText(name, 'Bad Name');
    await t.pumpAndSettle();
    expect(find.textContaining('只能用小写字母'), findsOneWidget);
    expect(t.widget<FilledButton>(submit).onPressed, isNull);
    // 重名
    await t.enterText(name, 'alpha');
    await t.enterText(purpose, 'x');
    await t.pumpAndSettle();
    expect(find.text('已经有同名的 skill'), findsOneWidget);
    // 合法 → 提示词
    await t.enterText(name, 'pdf-tools');
    await t.enterText(purpose, '处理 PDF 文件');
    await t.pumpAndSettle();
    await t.tap(find.text('交给 AI 创建'));
    await t.pumpAndSettle();
    expect(got, hasLength(1));
    expect(got.single, contains('~/.pi/agent/skills/pdf-tools/SKILL.md'));
    expect(got.single, contains('处理 PDF 文件'));
    expect(got.single, contains('description'));
    expect(find.text('新建 skill'), findsNothing);
  });

  testWidgets('诊断每条带「交给 AI 修」:点它 → onPrefill 收到含诊断文本的修复提示词', (t) async {
    diags = [
      {'path': '/h/.pi/skills/broken/SKILL.md', 'message': 'missing description'},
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

  testWidgets('详情动作:仅命令触发 → POST invocation 并更新头部;让 AI 修改 → onPrefill;删除确认 → DELETE 并重拉列表', (t) async {
    final got = <String>[];
    await pump(t, onPrefill: got.add);
    await t.tap(find.text('alpha'));
    await t.pumpAndSettle();
    // 包内 skill 才是提示行;alpha 是自有 skill → 有三个动作
    expect(find.text('让 AI 修改'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('skill-invocation-switch')));
    await t.pumpAndSettle();
    expect(api.posts.last, startsWith('/api/skill/invocation?cwd='));
    expect(posts.last, {'path': '/h/alpha/SKILL.md', 'disable': true});
    expect(find.text('全局 · 仅命令触发'), findsOneWidget);
    // 让 AI 修改:空请求不可提交;填了 → 提示词,底单关闭
    await t.tap(find.byKey(const ValueKey('skill-edit-tile')));
    await t.pumpAndSettle();
    final submit = find.byKey(const ValueKey('skill-edit-submit'));
    expect(t.widget<FilledButton>(submit).onPressed, isNull);
    await t.enterText(find.byKey(const ValueKey('skill-edit-request')), '加一条先备份的约束');
    await t.pumpAndSettle();
    await t.tap(submit);
    await t.pumpAndSettle();
    expect(got, hasLength(1));
    expect(got.single, contains('请修改 Pi skill「alpha」'));
    expect(got.single, contains('加一条先备份的约束'));
    expect(find.text('SKILL.md 正文'), findsNothing);
    // 删除:确认框 → DELETE → 底单关闭 + 列表重拉
    await t.tap(find.text('alpha'));
    await t.pumpAndSettle();
    final loadsBefore = api.gets.where((g) => g == '/api/skills').length;
    await t.tap(find.byKey(const ValueKey('skill-delete-tile')));
    await t.pumpAndSettle();
    expect(find.text('删除 skill「alpha」?'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('skill-delete-confirm')));
    await t.pumpAndSettle();
    expect(api.deletes, hasLength(1));
    expect(api.deletes.single, contains('/api/skill?cwd=%2Fw%2Fproj'));
    expect(api.deletes.single, contains('path=%2Fh%2Falpha%2FSKILL.md'));
    expect(find.text('SKILL.md 正文'), findsNothing);
    expect(api.gets.where((g) => g == '/api/skills').length, loadsBefore + 1);
  });

  testWidgets('包内 skill 详情:可置顶,没有改/删动作,保留 pi remove 提示', (t) async {
    MemStore.install();
    await pump(t);
    await t.tap(find.text('pkgtool'));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('skill-pin-button')), findsOneWidget);
    expect(find.byKey(const ValueKey('skill-invocation-switch')), findsNothing);
    expect(find.byKey(const ValueKey('skill-delete-tile')), findsNothing);
    expect(find.textContaining('pi remove'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('skill-pin-button')));
    await t.pumpAndSettle();
    expect(SkillPrefs.instance.isPinned('pkgtool'), isTrue);
    expect(find.textContaining('已置顶'), findsOneWidget);
    expect((Store.instance as MemStore).list(K.skillPins), ['pkgtool']);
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

  testWidgets('项目视图未信任:横幅带「信任本项目」→ POST /api/skills/trust → 采用响应里的 trusted=true,横幅消失', (t) async {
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
  });

  testWidgets('详情「用过」行:服务端用量(命令/模型各几次)按路径对上;没有记录就不出这一行', (t) async {
    MemStore.install();
    await pump(t);
    await t.tap(find.text('zeta'));
    await t.pumpAndSettle();
    expect(find.text('用过'), findsNothing);

    SkillPrefs.instance.setUsage(const [
      SkillUsage(key: '/h/alpha/SKILL.md', name: 'alpha', path: '/h/alpha/SKILL.md', command: 2, model: 1, last: '2026-12-10T10:00:00.000Z'),
    ]);
    await t.tap(find.byTooltip('关闭'));
    await t.pumpAndSettle();
    await t.tap(find.text('alpha'));
    await t.pumpAndSettle();
    expect(find.text('用过'), findsOneWidget);
    expect(find.text('3 次(命令 2 · 模型自动匹配 1),统计自本机 Pi 会话记录'), findsOneWidget);
    expect(find.text('上次用'), findsOneWidget, reason: '服务端最近一次也进「上次用」');
  });
}
