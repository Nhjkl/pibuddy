import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/widgets/typing.dart';

import 'support/fake_server.dart';

// 历史恢复不重打:Typewriter 的 State 新建时文本就已存在
// (快照重建/重连/冷启动/滑出视口后回来)→ 直接全文落位,
// 只有 mount 之后新到的 delta 才逐字打出。

class _Probe extends StatelessWidget {
  final String text;
  final void Function(String)? onShown;
  const _Probe({required this.text, this.onShown});
  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Scaffold(
      body: Typewriter(
        text: text,
        streaming: true,
        onGrow: () {},
        builder: (shown) {
          onShown?.call(shown);
          return Text(shown);
        },
      ),
    ),
  );
}

void main() {
  tearDown(resetTestEnv);
  testWidgets('mount 时已有文本:首帧全文落位,不逐帧重打', (tester) async {
    const history = '这段是恢复历史会话时早就显示过的内容';
    final seen = <String>[];
    await tester.pumpWidget(_Probe(text: history, onShown: seen.add));
    expect(find.text(history), findsOneWidget);
    // 落位后无积压 → 不启动逐帧回调,不再有打字过程
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(history), findsOneWidget);
    expect(seen, [history]);
  });

  testWidgets('mount 时已有文本 + 新 delta:只对新到的部分打字', (tester) async {
    var text = '已有正文';
    final seen = <String>[];
    late StateSetter setOuter;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          setOuter = setState;
          return _Probe(text: text, onShown: seen.add);
        },
      ),
    );
    expect(find.text('已有正文'), findsOneWidget);
    final before = seen.toSet();
    // 新 delta 到达:从落位点继续打,而不是从 0 重打
    setOuter(() => text = '已有正文新追加的句子');
    await tester.pump(const Duration(milliseconds: 40));
    // 中间态:显示的是"已有正文"的前缀延续(不会回退到空)
    expect(seen.last.startsWith('已有正文'), isTrue);
    expect(seen.last.length, greaterThanOrEqualTo('已有正文'.length));
    expect(before, isNot(contains('')));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('已有正文新追加的句子'), findsOneWidget);
    // 全程未出现过空文本
    expect(seen, isNot(contains('')));
  });

  testWidgets('打字中途:builder 收到的字符串代理对成对,无孤立代理', (tester) async {
    var text = '';
    final seen = <String>[];
    late StateSetter setOuter;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          setOuter = setState;
          return _Probe(text: text, onShown: seen.add);
        },
      ),
    );
    setOuter(() => text = '👍👍👍');
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 30));
    }
    expect(find.text('👍👍👍'), findsOneWidget);
    bool paired(String s) {
      final cus = s.codeUnits;
      for (var i = 0; i < cus.length; i++) {
        final isHi = cus[i] >= 0xD800 && cus[i] <= 0xDBFF;
        final isLo = cus[i] >= 0xDC00 && cus[i] <= 0xDFFF;
        if (isHi &&
            !(i + 1 < cus.length &&
                cus[i + 1] >= 0xDC00 &&
                cus[i + 1] <= 0xDFFF)) {
          return false;
        }
        if (isLo && !(i > 0 && cus[i - 1] >= 0xD800 && cus[i - 1] <= 0xDBFF)) {
          return false;
        }
      }
      return true;
    }

    // 打字过程每一帧(含中间态)都不含孤立代理
    for (final s in seen) {
      expect(paired(s), isTrue, reason: '切出孤立代理: ${s.codeUnits}');
    }
    expect(seen.contains('👍'), isTrue, reason: '应采到打字中间态');
  });
}
