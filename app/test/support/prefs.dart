import 'package:pibuddy_app/prefs.dart';
import 'package:pibuddy_app/skill_prefs.dart';
import 'package:pibuddy_app/store.dart';

/// 内存 Store:测试用它替换 SharedPreferences(无插件通道,不必 ensureInitialized)。
class MemStore implements Store {
  final Map<String, Object> _m;
  MemStore([Map<String, Object> initial = const {}]) : _m = Map.of(initial);

  /// 同步读字符串:测试断言用(`mem[K.draft('new')]`),免得每个断言都 await。
  String? operator [](String key) => _m[key] as String?;

  /// 同步读字符串列表:测试断言用(`mem.list(K.skillPins)`),与 `[]` 同理。
  List<String>? list(String key) => (_m[key] as List?)?.cast<String>();

  /// 装为全局 Store 并返回;[initial] 是预置值(等价于 setMockInitialValues)。
  static MemStore install([Map<String, Object> initial = const {}]) {
    final s = MemStore(initial);
    Store.instance = s;
    Prefs.reset();
    SkillPrefs.reset();
    return s;
  }

  @override
  Future<String?> getString(String key) async => _m[key] as String?;
  @override
  Future<bool?> getBool(String key) async => _m[key] as bool?;
  @override
  Future<List<String>?> getStringList(String key) async =>
      (_m[key] as List?)?.cast<String>().toList();
  @override
  Future<bool> containsKey(String key) async => _m.containsKey(key);
  @override
  Future<void> setString(String key, String value) async => _m[key] = value;
  @override
  Future<void> setBool(String key, bool value) async => _m[key] = value;
  @override
  Future<void> setStringList(String key, List<String> value) async =>
      _m[key] = value.toList();
  @override
  Future<void> remove(String key) async => _m.remove(key);
}
