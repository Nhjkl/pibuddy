/// skill 元信息(GET /api/skills 的项;输入栏 / 联想与设置页的 Skill 管理共用)
///
/// 字段全部容错:旧服务端只给 name/description/source/path/disableModelInvocation,
/// 此时 enabled/valid 缺省为 true,联想行为与升级前一致。
class SkillInfo {
  final String name;
  final String description;
  final String source; // global | project(兼容字段:scope 的旧写法)
  final String path; // SKILL.md 绝对路径(toggle/detail 用它定位)
  final String scope; // user | project
  final String origin; // top-level | package
  final String package; // 包源串(仅 origin == package)
  final String projectState; // inherit | load | unload:项目视图对继承项的三态
  final bool disableModelInvocation; // 仅 /skill: 强制触发,面板行加锁标
  final bool enabled; // 合并视图:真实会话能不能用到
  final bool inheritedEnabled; // 全局视图:忽略项目设置时的启停
  final bool inheritedGlobal; // 全局开关轮得到它:合并视图是 user 级,或全局视图里本就有它
  final bool valid; // SKILL.md 可解析且有 description(无效项 SDK 不加载)

  const SkillInfo({
    required this.name,
    this.description = '',
    this.source = 'global',
    this.path = '',
    this.scope = '',
    this.origin = 'top-level',
    this.package = '',
    this.projectState = 'inherit',
    this.disableModelInvocation = false,
    this.enabled = true,
    this.inheritedEnabled = true,
    this.inheritedGlobal = false,
    this.valid = true,
  });

  /// 项目口径:scope 与 source 任一为 project 即项目级。
  /// 旧服务端只给 source,新服务端只给 scope,缺省分流相反,不能只看一个字段。
  bool get isProject => scope == 'project' || source == 'project';

  factory SkillInfo.fromJson(Map<String, dynamic> j) => SkillInfo(
    name: j['name'] as String? ?? '',
    description: j['description'] as String? ?? '',
    source: j['source'] as String? ?? 'global',
    path: j['path'] as String? ?? '',
    scope: j['scope'] as String? ?? '',
    origin: j['origin'] as String? ?? 'top-level',
    package: j['package'] as String? ?? '',
    projectState: j['projectState'] as String? ?? 'inherit',
    disableModelInvocation: j['disableModelInvocation'] == true,
    enabled: j['enabled'] != false,
    inheritedEnabled: j['inheritedEnabled'] != false,
    inheritedGlobal: j['inheritedGlobal'] == true,
    valid: j['valid'] != false,
  );
}
