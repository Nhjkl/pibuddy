import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/widgets/manage_common.dart';

import 'support/fake_server.dart';

// manage_common.dart 共享件的单元测试:错误文案提取、信任横幅 busy 态、
// 作用域切换回调、空态三要素。

void main() {
  tearDown(resetTestEnv);
  group('describeApiError', () {
    test('ApiException 的 JSON body 带 error 字段:提取 error', () {
      final e = ApiException(400, '{"error":"没有权限修改这项"}');
      expect(describeApiError(e), '没有权限修改这项');
    });

    test('ApiException 的 body 不是 JSON:回退 toString', () {
      final e = ApiException(502, '<html>Bad Gateway</html>');
      expect(describeApiError(e), e.toString());
    });

    test('普通 Object:字符串插值', () {
      expect(
        describeApiError(const SocketException('net down')),
        'SocketException: net down',
      );
    });
  });

  testWidgets('TrustHint:busy 时按钮「处理中」且禁用;不 busy 恢复「信任本项目」可点', (t) async {
    var taps = 0;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TrustHint(message: '还没信任', busy: true, onTrust: () => taps++),
        ),
      ),
    );
    expect(find.text('处理中'), findsOneWidget);
    final busyBtn = t.widget<TextButton>(find.byType(TextButton));
    expect(busyBtn.onPressed, isNull); // 禁用
    await t.tap(find.byType(TextButton));
    expect(taps, 0);

    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TrustHint(message: '还没信任', busy: false, onTrust: () => taps++),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('处理中'), findsNothing);
    expect(find.text('信任本项目'), findsOneWidget);
    await t.tap(find.byType(TextButton));
    expect(taps, 1);
  });

  testWidgets('ScopeBar:点「本项目」回调 project;选中态跟随 scope', (t) async {
    String? picked;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ScopeBar(scope: 'user', onChanged: (s) => picked = s),
        ),
      ),
    );
    expect(find.text('全局'), findsOneWidget);
    await t.tap(find.text('本项目'));
    expect(picked, 'project');
  });

  testWidgets('ManageEmpty:渲染图标/标题/提示三要素;hint 为空时只渲染标题', (t) async {
    await t.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ManageEmpty(
            icon: Icons.groups_outlined,
            title: '还没有子代理',
            hint: '定义文件会被自动发现',
          ),
        ),
      ),
    );
    expect(find.byIcon(Icons.groups_outlined), findsOneWidget);
    expect(find.text('还没有子代理'), findsOneWidget);
    expect(find.text('定义文件会被自动发现'), findsOneWidget);

    await t.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ManageEmpty(icon: Icons.groups_outlined, title: '空的', hint: ''),
        ),
      ),
    );
    expect(find.text('空的'), findsOneWidget);
    expect(find.byType(Text), findsOneWidget); // 无提示分支
  });
}

class SocketException implements Exception {
  final String message;
  const SocketException(this.message);
  @override
  String toString() => 'SocketException: $message';
}
