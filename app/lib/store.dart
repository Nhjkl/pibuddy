import 'package:shared_preferences/shared_preferences.dart';

/// 键值持久化的唯一入口:lib 内别处不许直接碰 SharedPreferences。
/// 生产用 [PrefsStore];测试把 [instance] 换成内存实现(test/support/prefs.dart)。
abstract class Store {
  static Store instance = PrefsStore();

  Future<String?> getString(String key);
  Future<bool?> getBool(String key);
  Future<List<String>?> getStringList(String key);
  Future<bool> containsKey(String key);
  Future<void> setString(String key, String value);
  Future<void> setBool(String key, bool value);
  Future<void> setStringList(String key, List<String> value);
  Future<void> remove(String key);
}

class PrefsStore implements Store {
  Future<SharedPreferences> get _p => SharedPreferences.getInstance();

  @override
  Future<String?> getString(String key) async => (await _p).getString(key);
  @override
  Future<bool?> getBool(String key) async => (await _p).getBool(key);
  @override
  Future<List<String>?> getStringList(String key) async =>
      (await _p).getStringList(key);
  @override
  Future<bool> containsKey(String key) async => (await _p).containsKey(key);
  @override
  Future<void> setString(String key, String value) async =>
      (await _p).setString(key, value);
  @override
  Future<void> setBool(String key, bool value) async =>
      (await _p).setBool(key, value);
  @override
  Future<void> setStringList(String key, List<String> value) async =>
      (await _p).setStringList(key, value);
  @override
  Future<void> remove(String key) async => (await _p).remove(key);
}

/// 全部持久化键(= 本机的持久化清单)。带会话/服务器维度的用方法生成,别处不许手拼键名。
abstract final class K {
  static const compact = 'compact';
  static const themeMode = 'themeMode';
  static const haptics = 'haptics';
  static const errorLog = 'errorLog';
  static const pinnedSessions = 'pinnedSessions';
  static const skillPins = 'skillPins'; // / 面板置顶的 skill 名称列表(按置顶顺序)
  static const skillRecent = 'skillRecent'; // 最近用过的 skill JSON map: {name: epochMs}
  static const recentCwds =
      'recentCwds'; // 目录选择器的最近记录;与服务器档案里的 recentCwds 不是一回事
  static const servers = 'servers'; // JSON 数组
  static const activeServerId = 'activeServerId';
  static const serverUrl = 'serverUrl'; // 旧版单值键:只在迁移时读
  static const token = 'token';
  static const cwd = 'cwd';

  static String draft(String sessionKey) => 'draft.$sessionKey';
  static String skill(String sessionKey) => 'skill.$sessionKey';
  static String quotes(String sessionKey) => 'quotes.$sessionKey';
  static String notices(String serverUrl) => 'notices.$serverUrl';
  static String seen(String serverUrl) => 'seen.$serverUrl';
}
