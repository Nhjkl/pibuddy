import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/tokens.dart';

import 'support/fake_server.dart';

/// Palette 的 bg/brand/logo/bubble/action 已是 Color 字段(编译期保证非空);
/// 这里遍历全部主题 × 深浅组合,确认五个字段在四组色板上都取得到且为不透明实色
/// (原渐变实现两端同色、全程不透明,收敛为单色后不得引入透明度)。
void main() {
  tearDown(resetTestEnv);
  test('四组 Palette 的 bg/brand/logo/bubble/action 都是不透明实色', () {
    for (final ct in AppColorTheme.values) {
      for (final b in Brightness.values) {
        final p = Palette.of(b, ct);
        for (final c in [p.bg, p.brand, p.logo, p.bubble, p.action]) {
          expect(c.a, 1.0, reason: '${ct.name}/$b 颜色 $c alpha 不透明');
        }
        expect(p.onLogo, isNotNull);
        expect(p.onAction, isNotNull);
      }
    }
  });
}
