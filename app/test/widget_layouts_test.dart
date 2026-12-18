import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/fake_server.dart';

// RemoteViews 只能膨胀带 @RemoteView 注解的类(下面这个白名单,以及 android.view./android.widget.
// 前缀写法);普通 View/Space/自定义 View 会让桌面端 RemoteViews.apply 抛 ActionException,
// 整个 update 失败,小组件只显示 initialLayout 空壳(白屏)。
const _allowedTags = {
  'FrameLayout',
  'LinearLayout',
  'RelativeLayout',
  'GridLayout',
  'AdapterViewFlipper',
  'ViewFlipper',
  'StackView',
  'GridView',
  'ListView',
  'AnalogClock',
  'Button',
  'Chronometer',
  'ImageButton',
  'ImageView',
  'ProgressBar',
  'TextClock',
  'TextView',
  'CheckBox',
  'RadioButton',
  'RadioGroup',
  'Switch',
  'include',
};

String _bareTag(String tag) =>
    tag.replaceFirst(RegExp(r'^(android\.view|android\.widget)\.'), '');

List<File> _widgetLayouts() =>
    Directory('android/app/src/main/res/layout')
        .listSync()
        .whereType<File>()
        .where((f) {
          final name = f.uri.pathSegments.last;
          return name.startsWith('widget_') && name.endsWith('.xml');
        })
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

void main() {
  tearDown(resetTestEnv);
  test('layout 目录扫到至少 3 个 widget_*.xml(路径错会空集合假绿)', () {
    expect(
      _widgetLayouts().length,
      greaterThanOrEqualTo(3),
      reason: 'android/app/src/main/res/layout 下没扫到足够的 widget_*.xml',
    );
  });

  test('widget_*.xml 只使用 RemoteViews 允许的标签', () {
    final violations = <String, Set<String>>{};
    for (final file in _widgetLayouts()) {
      final name = file.uri.pathSegments.last;
      final src = file.readAsStringSync();
      final body = src.replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '');
      final illegal = <String>{};
      for (final m in RegExp(r'<([A-Za-z][A-Za-z0-9_.]*)').allMatches(body)) {
        final tag = _bareTag(m.group(1)!);
        if (!_allowedTags.contains(tag)) illegal.add(tag);
      }
      if (illegal.isNotEmpty) violations[name] = illegal;
    }
    expect(
      violations,
      isEmpty,
      reason: violations.entries
          .map((e) => '${e.key}: ${e.value.join(', ')}')
          .join('; '),
    );
  });

  test('widget_lane.xml 不再出现 <View(本次白屏的直接回归点)', () {
    final src = File('android/app/src/main/res/layout/widget_lane.xml')
        .readAsStringSync();
    expect(
      src.contains('<View'),
      isFalse,
      reason: 'widget_lane.xml 里仍有 <View 标签',
    );
  });
}
