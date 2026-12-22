import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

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
  String two(int v) => v.toString().padLeft(2, '0');
  final now = DateTime.now();
  final sameDay =
      d.year == now.year && d.month == now.month && d.day == now.day;
  return sameDay
      ? '${two(d.hour)}:${two(d.minute)}'
      : '${d.month}/${d.day} ${two(d.hour)}:${two(d.minute)}';
}

/// 相对时间(服务端毫秒时间戳 + 客户端钟差修正)。脚本产物历史/运行卡用
String agoMs(int serverMs, int skewMs) {
  final d = DateTime.now().millisecondsSinceEpoch + skewMs - serverMs;
  if (d < 60e3) return '刚刚';
  if (d < 3600e3) return '${(d / 60e3).floor()} 分钟前';
  if (d < 86400e3) return '${(d / 3600e3).floor()} 小时前';
  return '${(d / 86400e3).floor()} 天前';
}

String fmtTok(int n) => n < 1000
    ? '$n'
    : n < 1000000
    ? '${(n / 1000).toStringAsFixed(n < 10000 ? 1 : 0)}k'
    : '${(n / 1000000).toStringAsFixed(1)}M';

/// 文件大小:1024 进制,KB/MB 保留 1 位小数到两位数为止(1.5 MB / 12 MB)
String fmtBytes(int n) {
  if (n < 1024) return '$n B';
  if (n < 1024 * 1024) {
    return '${(n / 1024).toStringAsFixed(n < 10240 ? 1 : 0)} KB';
  }
  if (n < 1024 * 1024 * 1024) {
    return '${(n / 1024 / 1024).toStringAsFixed(n < 10 * 1024 * 1024 ? 1 : 0)} MB';
  }
  return '${(n / 1024 / 1024 / 1024).toStringAsFixed(1)} GB';
}

// semver 比较:a 严格大于 b 才 true("1.2.10" > "1.2.9")
bool isNewer(String a, String b) {
  final x = a.split('.').map((s) => int.tryParse(s) ?? 0).toList();
  final y = b.split('.').map((s) => int.tryParse(s) ?? 0).toList();
  for (var i = 0; i < 3; i++) {
    if ((x.length > i ? x[i] : 0) != (y.length > i ? y[i] : 0)) {
      return (x.length > i ? x[i] : 0) > (y.length > i ? y[i] : 0);
    }
  }
  return false;
}

/// 内置工具名中文兑底(子代理占位行/残留态等读原名的地方也出中文)
const _toolZh = {'subagent': '子代理', 'ask_user': '决策'};

// 工具名显示:中文兑底优先;MCP 工具名 mcp__server__tool → 「server · tool」,
// 其余内置工具原名返回(时间轴/折叠条显示用)
String prettyTool(String n) =>
    _toolZh[n] ??
    (n.startsWith('mcp__') ? n.substring(5).replaceAll('__', ' · ') : n);

String fmtDur(int ms) {
  final s = (ms / 1000).round();
  if (s < 60) return '${s}s';
  if (s < 3600) return '${s ~/ 60}m${s % 60 == 0 ? '' : '${s % 60}s'}';
  return '${s ~/ 3600}h${((s % 3600) ~/ 60).toString().padLeft(2, '0')}m';
}

/// 显示用截断:按字素簇取前 [n] 个,超出才补「…」,恰好 [n] 个不补;[n] <= 0 返回 ''。
/// 必须按字素簇而不是 UTF-16 码元切:emoji(代理对)/组合字符/ZWJ 序列按码元
/// 切开会渲染成方块或乱码。
String clip(String s, int n) {
  if (n <= 0) return '';
  final c = s.characters;
  return c.length > n ? '${c.take(n)}…' : s;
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

// ---------------- 感知与反馈 ----------------

/// 系统开了「减弱动态效果」→ 持续动画退化为静态(打字机直出、呼吸点静止)
bool reduceMotion(BuildContext ctx) => MediaQuery.disableAnimationsOf(ctx);

/// 震动反馈,常开
/// Android 走原生通道 pibuddy/haptics(MainActivity.kt 直接调 Vibrator):Flutter 内置
/// HapticFeedback 在 Android 上映射成最弱档系统常量(发送=CLOCK_TICK),且被系统「触摸反馈」
/// 开关整体静默,所以绕过它;其他平台退回 Flutter 内置。
class Haptics {
  static const _ch = MethodChannel('pibuddy/haptics');
  static bool get _native =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static void _go(String effect, Future<void> Function() fallback) {
    if (SchedulerBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    if (_native) {
      // 原生端缺席(测试环境)时静默即可,不必再退回弱档
      _ch.invokeMethod<void>('vibrate', {'effect': effect}).catchError((_) {});
    } else {
      fallback();
    }
  }

  /// 发送、选中
  static void send() => _go('light', HapticFeedback.selectionClick);

  /// 轻交互:长按菜单、弹层到达
  static void light() => _go('light', HapticFeedback.lightImpact);

  /// 告警:决策卡倒计时结束
  static void alert() => _go('heavy', HapticFeedback.heavyImpact);
}

/// 输入卡实测高度(逻辑像素);InputBar 每帧回报,toast 据此定位。
final ValueNotifier<double> inputCardHeight = ValueNotifier(120);

/// 统一 SnackBar 入口:浮在输入卡上方,高度随条件行(图片/排队/skill)自动让位;
/// small:无输入卡的页面(设置、弹层、全屏页)用固定小偏移
void toast(
  BuildContext context,
  String text, {
  bool error = false,
  bool small = false,
}) {
  ScaffoldMessenger.of(context).hideCurrentSnackBar();
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(text),
      behavior: SnackBarBehavior.floating,
      margin: EdgeInsets.fromLTRB(
        16,
        0,
        16,
        small ? 24 : inputCardHeight.value + 10,
      ),
      duration: Duration(milliseconds: error ? 3500 : 1800),
    ),
  );
}

// ---------------- 路径显示 ----------------

/// 把 home 前缀折成 `~`:优先用服务端返回的 home(/api/workspaces 的 home 字段),
/// 未知时按 /home/<u>、/Users/<u>、/root 推断。
String shortHome(String p, String home) {
  if (p.isEmpty) return p;
  if (home.isNotEmpty) {
    if (p == home) return '~';
    if (p.startsWith('$home/')) return '~${p.substring(home.length)}';
    return p;
  }
  final m = RegExp(r'^/(home|Users)/[^/]+').firstMatch(p);
  if (m != null) return '~${p.substring(m.end)}';
  if (p == '/root') return '~';
  if (p.startsWith('/root/')) return '~${p.substring(5)}';
  return p;
}

/// 目录树进入子目录:cwd 为根(/ 或空)直接 /name,否则去掉尾部 / 再拼 /name
String joinDir(String cwd, String name) {
  if (cwd.isEmpty || cwd == '/') return '/$name';
  final p = cwd.endsWith('/') ? cwd.substring(0, cwd.length - 1) : cwd;
  return '$p/$name';
}

/// 路径条用:超过 [max] 字符时丢掉前面的层级只留末两段(末段最有信息量),
/// 比 Text 的尾部省略号更能保住项目名。
String compactPath(String p, {int max = 36}) {
  if (p.length <= max) return p;
  final last = p.lastIndexOf('/');
  final prev = last <= 0 ? -1 : p.lastIndexOf('/', last - 1);
  return prev <= 0 ? '…$p' : '…${p.substring(prev)}';
}

/// 服务端上传落地名 `<id14>-<原名>`(id 为 14 位 [0-9a-z],防重名)→ 原名;
/// 入参是文件名(调用方先取 basename),不匹配或原名为空时原样返回。
String stripUploadPrefix(String name) {
  final m = RegExp(r'^[0-9a-z]{14}-(.+)$').firstMatch(name);
  return m?.group(1) ?? name;
}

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
