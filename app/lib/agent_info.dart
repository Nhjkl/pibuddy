/// 子代理元信息(GET /api/agents 的项;管理页与编辑底单共用)。
/// 字段全部容错:旧服务端缺 thinking/readonly/shadowed 时按缺省值处理。
class AgentInfo {
  final String name;
  final String description;
  final String
  scope; // user | project(文件在 ~/.pi/agent/agents 还是 <cwd>/.pi/agents)
  final String path; // 定义文件绝对路径(toggle / 删除 / 编辑都用它定位)
  final String body; // frontmatter 之后的正文(系统提示)
  final List<String> tools;
  final String model; // ''=继承父会话
  final String thinking; // ''=继承
  final bool enabled;
  final bool readonly;
  final bool shadowed; // 项目级同名被已启用的用户级遮住(仍显示,可编辑/删除)

  const AgentInfo({
    required this.name,
    this.description = '',
    this.scope = 'user',
    this.path = '',
    this.body = '',
    this.tools = const [],
    this.model = '',
    this.thinking = '',
    this.enabled = true,
    this.readonly = false,
    this.shadowed = false,
  });

  factory AgentInfo.fromJson(Map<String, dynamic> j) => AgentInfo(
    name: j['name'] as String? ?? '',
    description: j['description'] as String? ?? '',
    scope: j['scope'] as String? ?? 'user',
    path: j['path'] as String? ?? '',
    body: j['body'] as String? ?? '',
    tools: [
      for (final t in (j['tools'] as List? ?? const []))
        if (t is String) t,
    ],
    model: j['model'] as String? ?? '',
    thinking: j['thinking'] as String? ?? '',
    enabled: j['enabled'] != false,
    readonly: j['readonly'] == true,
    shadowed: j['shadowed'] == true,
  );

  /// 只读四件套(服务端 DEFAULT_TOOLS):未写 tools 与 readonly 时的有效工具集
  static const defaultTools = ['read', 'grep', 'find', 'ls'];
}
