import 'package:flutter/material.dart';

import 'store.dart';
import 'tokens.dart';

/// 外观偏好唯一真源:改值即通知,持久化到 K.themeMode/K.colorTheme;
/// tokens.dart 只放 token 不放状态(MaterialApp 与设置页都监听这个单例)。
class Prefs extends ChangeNotifier {
  static Prefs instance = Prefs();

  /// 测试重建单例,避免前序测试残留的外观设置污染后续用例
  @visibleForTesting
  static void reset() => instance = Prefs();

  ThemeMode _mode = ThemeMode.dark;
  AppColorTheme _color = AppColorTheme.deepSpace;

  ThemeMode get mode => _mode;
  AppColorTheme get color => _color;

  /// 同值短路(不通知);异值赋值 + 通知。不落盘:落盘走 [setMode]/[setColorTheme]
  set mode(ThemeMode m) {
    if (m == _mode) return;
    _mode = m;
    notifyListeners();
  }

  set color(AppColorTheme t) {
    if (t == _color) return;
    _color = t;
    notifyListeners();
  }

  /// 启动时先于首帧读回外观偏好(避免深浅/色系闪一下);不通知,失败由调用方兜底
  Future<void> load() async {
    final p = Store.instance;
    _mode = parseThemeMode(await p.getString(K.themeMode));
    _color = parseColorTheme(await p.getString(K.colorTheme));
  }

  /// 异值才赋值/通知/落盘(同值不写盘)
  Future<void> setMode(ThemeMode m) async {
    if (m == _mode) return;
    mode = m;
    await Store.instance.setString(K.themeMode, themeModeKey(m));
  }

  Future<void> setColorTheme(AppColorTheme t) async {
    if (t == _color) return;
    color = t;
    await Store.instance.setString(K.colorTheme, colorThemeKey(t));
  }
}
