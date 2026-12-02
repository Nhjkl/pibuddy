import 'package:shared_preferences/shared_preferences.dart';

/// 持久化错误日志(最近200条),所有 error/SSE 断连都写入;设置页可查看。
class ErrorLog {
  static final List<String> entries = [];
  static Future<void> init() async {
    final p = await SharedPreferences.getInstance();
    entries
      ..clear()
      ..addAll(p.getStringList('errorLog') ?? []);
  }

  static Future<void> add(String text) async {
    final n = DateTime.now();
    final two = (int v) => v.toString().padLeft(2, '0');
    entries.add('${two(n.month)}-${two(n.day)} ${two(n.hour)}:${two(n.minute)}:${two(n.second)} $text');
    if (entries.length > 200) entries.removeRange(0, entries.length - 200);
    final p = await SharedPreferences.getInstance();
    await p.setStringList('errorLog', entries);
  }

  static Future<void> clear() async {
    entries.clear();
    final p = await SharedPreferences.getInstance();
    await p.setStringList('errorLog', []);
  }
}
