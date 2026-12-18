import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';

import 'support/fake_server.dart';

// B1:markdown 标题有分级样式(加粗/字号随级别递减),不再是正文同款;
// 行内 code 不再与链接同色(青色),避免被误认为可点击。

void main() {
  tearDown(resetTestEnv);
  Future<ChatController> pumpAnswer(WidgetTester tester, String md) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.items.add(
      AssistantMsg()
        ..streaming = false
        ..text = md,
    );
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    // 打字机逐字出字:多次 pump 让 Typewriter 完成全文落位
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    return c;
  }

  TextStyle? textStyleOf(WidgetTester tester, String data) {
    // markdown 输出多为 Text.rich/RichText:遍历 span 树按纯文本匹配,
    // 返回该 span 的 style(比 Text.style 更贴近真实渲染)
    TextStyle? hit;
    for (final rt in tester.widgetList<RichText>(find.byType(RichText))) {
      // 取"最深"的匹配 span:flutter_markdown 的块级 root(正文样式)也 contains 文本,
      // 真正的标题/行内 code 样式在叶子 span 上
      void walk(TextSpan span) {
        for (final c in span.children ?? const <InlineSpan>[]) {
          if (c is TextSpan) walk(c);
        }
        final plain = span.toPlainText();
        if (hit == null &&
            plain.contains(data) &&
            plain.length < 200 &&
            span.style?.fontSize != null) {
          hit = span.style;
        }
      }

      final root = rt.text is TextSpan ? rt.text as TextSpan : null;
      if (root != null) walk(root);
      if (hit != null) return hit;
    }
    return hit;
  }

  testWidgets('h1/h2/h3 标题加粗且字号递减', (tester) async {
    await pumpAnswer(tester, '# 一级标题\n## 二级标题\n### 三级标题\n正文内容');
    final h1 = textStyleOf(tester, '一级标题');
    final h2 = textStyleOf(tester, '二级标题');
    final h3 = textStyleOf(tester, '三级标题');
    expect(h1, isNotNull);
    expect(h2, isNotNull);
    expect(h3, isNotNull);
    expect(h1!.fontWeight, FontWeight.w700);
    expect(h2!.fontWeight, FontWeight.w600);
    expect(h3!.fontWeight, FontWeight.w600);
    expect(h1.fontSize!, greaterThan(h2.fontSize!));
    expect(h2.fontSize!, greaterThan(h3.fontSize!));
  });

  testWidgets('行内 code 不用链接青色', (tester) async {
    await pumpAnswer(tester, '调用 `foo_bar` 函数即可');
    final cs = Theme.of(tester.element(find.byType(TranscriptView)))
        .colorScheme;
    final code = textStyleOf(tester, 'foo_bar');
    expect(code, isNotNull);
    expect(code!.color, isNot(cs.primary));
  });
}
