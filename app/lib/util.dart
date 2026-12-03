// ---------------- 纯格式化工具 ----------------

String relTime(String iso) {
  final d = DateTime.tryParse(iso);
  if (d == null) return iso;
  final diff = DateTime.now().difference(d);
  if (diff.inMinutes < 1) return '刚刚';
  if (diff.inHours < 1) return '${diff.inMinutes} 分钟前';
  if (diff.inDays < 1) return '${diff.inHours} 小时前';
  if (diff.inDays < 30) return '${diff.inDays} 天前';
  return '${d.month}/${d.day}';
}

String fmtTs(int? ts) {
  if (ts == null) return '';
  final d = DateTime.fromMillisecondsSinceEpoch(ts);
  final two = (int v) => v.toString().padLeft(2, '0');
  final now = DateTime.now();
  final sameDay =
      d.year == now.year && d.month == now.month && d.day == now.day;
  return sameDay
      ? '${two(d.hour)}:${two(d.minute)}'
      : '${d.month}/${d.day} ${two(d.hour)}:${two(d.minute)}';
}

String fmtTok(int n) => n < 1000
    ? '$n'
    : n < 1000000
    ? '${(n / 1000).toStringAsFixed(n < 10000 ? 1 : 0)}k'
    : '${(n / 1000000).toStringAsFixed(1)}M';

String fmtNum(int n) => n >= 1000 ? '${(n / 1000).toStringAsFixed(1)}k' : '$n';

// semver 比较:a 严格大于 b 才 true("1.2.10" > "1.2.9")
bool isNewer(String a, String b) {
  final x = a.split('.').map((s) => int.tryParse(s) ?? 0).toList();
  final y = b.split('.').map((s) => int.tryParse(s) ?? 0).toList();
  for (var i = 0; i < 3; i++) {
    if ((x.length > i ? x[i] : 0) != (y.length > i ? y[i] : 0))
      return (x.length > i ? x[i] : 0) > (y.length > i ? y[i] : 0);
  }
  return false;
}

// MCP 工具名 mcp__server__tool → 「server · tool」,内置工具原名返回(时间轴/折叠条显示用)
String prettyTool(String n) =>
    n.startsWith('mcp__') ? n.substring(5).replaceAll('__', ' · ') : n;

String fmtDur(int ms) {
  final s = (ms / 1000).round();
  if (s < 60) return '${s}s';
  if (s < 3600) return '${s ~/ 60}m${s % 60 == 0 ? '' : '${s % 60}s'}';
  return '${s ~/ 3600}h${((s % 3600) ~/ 60).toString().padLeft(2, '0')}m';
}

const thinkZh = {
  'off': '关',
  'minimal': '极低',
  'low': '低',
  'medium': '中',
  'high': '高',
  'xhigh': '超高',
  'max': '最高',
};

// ---------------- 悬浮层防重入 ----------------

/// 底部弹层/全屏页入口防重入:同名层已打开(或正在打开)时返回 false,调用方直接忽略本次点击。
/// 用法:
///   if (!LayerGuard.begin('x')) return;
///   try { ...showModal... } finally { LayerGuard.end('x'); }
/// 覆盖“打开前有异步加载”与“点击后弹层动画未完成”两个叠层窗口。
class LayerGuard {
  static final Set<String> _open = {};
  static bool begin(String key) {
    if (_open.contains(key)) return false;
    _open.add(key);
    return true;
  }

  static void end(String key) => _open.remove(key);
}
