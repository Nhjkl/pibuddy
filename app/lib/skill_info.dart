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
    this.valid = true,
  });

  /// 来源标签:项目 / 全局(包内 skill 在管理页另有徽标)
  String get sourceLabel => scope == 'project' || source == 'project' ? '项目' : '全局';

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
    valid: j['valid'] != false,
  );
}

/// skill 使用记录(GET /api/skills/usage 的项):服务端扫本机 Pi 会话 jsonl 得来,
/// 命令触发 = 用户消息里的 `<skill>` 注入块(/skill:x 展开后的样子),模型触发 = assistant read 过 SKILL.md。
/// key 是 SKILL.md 绝对路径;老会话里已搬走/删掉的 skill 退化成 `name:<名>`,所以查找要路径、名字两把钥匙。
/// 只用来排序和展示,不做权限判断;旧服务端没这个路由时全为空。
class SkillUsage {
  final String key;
  final String name;
  final String path; // SKILL.md 绝对路径;老记录可能为空
  final int command;
  final int model;
  final String? last; // 最近一次(ISO);null = 没解析出时间

  const SkillUsage({
    required this.key,
    required this.name,
    this.path = '',
    this.command = 0,
    this.model = 0,
    this.last,
  });

  int get total => command + model;

  factory SkillUsage.fromJson(Map<String, dynamic> j) => SkillUsage(
    key: j['key'] as String? ?? '',
    name: j['name'] as String? ?? '',
    path: j['path'] as String? ?? '',
    command: (j['command'] as num?)?.toInt() ?? 0,
    model: (j['model'] as num?)?.toInt() ?? 0,
    last: j['last'] as String?,
  );
}
