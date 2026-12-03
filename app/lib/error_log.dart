import 'package:shared_preferences/shared_preferences.dart';

/// 持久化错误日志(最近200条),所有 error/SSE 断连都写入;设置页可查看。
class ErrorLog {
  static final List<String> entries = [];
  static Future<void>? _ready;

  static Future<void> _doInit() async {
    final p = await SharedPreferences.getInstance();
    entries
      ..clear()
      ..addAll(p.getStringList('errorLog') ?? []);
  }

  /// 幂等初始化:重复调用只加载一次;未调用时 add 会自动触发,
  /// 避免"add 早于 init"的竞态把新日志被 init 的 clear 清掉
  static Future<void> init() => _ready ??= _doInit();

  static Future<void> add(String text) async {
    await (_ready ??= _doInit()); // 保证历史已加载,再追加
    final n = DateTime.now();
    final two = (int v) => v.toString().padLeft(2, '0');
    entries.add(
      '${two(n.month)}-${two(n.day)} ${two(n.hour)}:${two(n.minute)}:${two(n.second)} $text',
    );
    if (entries.length > 200) entries.removeRange(0, entries.length - 200);
    final p = await SharedPreferences.getInstance();
    await p.setStringList('errorLog', entries);
  }

  static Future<void> clear() async {
    await (_ready ??= _doInit());
    entries.clear();
    final p = await SharedPreferences.getInstance();
    await p.setStringList('errorLog', []);
  }
}
