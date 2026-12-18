import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/prefs.dart';
import 'package:pibuddy_app/store.dart';
import 'package:pibuddy_app/tokens.dart';

import 'support/fake_server.dart';

import 'support/prefs.dart';

void main() {
  tearDown(resetTestEnv);
  setUp(() {
    MemStore.install();
  });

  test('未 load 时用默认外观:深色 + 静谧深空', () {
    expect(Prefs.instance.mode, ThemeMode.dark);
    expect(Prefs.instance.color, AppColorTheme.deepSpace);
  });

  test('load() 从 Store 读回偏好且不通知', () async {
    final mem = Store.instance as MemStore;
    await mem.setString(K.themeMode, 'light');
    await mem.setString(K.colorTheme, 'tundra');
    var notified = 0;
    Prefs.instance.addListener(() => notified++);
    await Prefs.instance.load();
    expect(notified, 0);
    expect(Prefs.instance.mode, ThemeMode.light);
    expect(Prefs.instance.color, AppColorTheme.tundra);
  });

  test('setter:同值不通知不落盘,异值通知一次', () async {
    final mem = Store.instance as MemStore;
    var notified = 0;
    Prefs.instance.addListener(() => notified++);

    Prefs.instance.mode = ThemeMode.dark; // 同值
    Prefs.instance.color = AppColorTheme.deepSpace; // 同值
    expect(notified, 0);
    expect(mem[K.themeMode], isNull);
    expect(mem[K.colorTheme], isNull);

    Prefs.instance.mode = ThemeMode.light;
    Prefs.instance.color = AppColorTheme.tundra;
    expect(notified, 2);
    expect(mem[K.themeMode], isNull); // setter 不落盘,落盘走 setMode/setColorTheme
    expect(mem[K.colorTheme], isNull);
  });

  test('setMode/setColorTheme:同值不写盘,异值落盘', () async {
    final mem = Store.instance as MemStore;
    var notified = 0;
    Prefs.instance.addListener(() => notified++);

    await Prefs.instance.setMode(ThemeMode.dark); // 同值
    expect(notified, 0);
    expect(mem[K.themeMode], isNull);

    await Prefs.instance.setMode(ThemeMode.light);
    expect(notified, 1);
    expect(mem[K.themeMode], 'light');

    await Prefs.instance.setColorTheme(AppColorTheme.tundra);
    expect(notified, 2);
    expect(mem[K.colorTheme], 'tundra');
  });
}
