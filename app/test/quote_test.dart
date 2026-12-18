import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';
import 'package:pibuddy_app/widgets/input_bar.dart';
import 'package:pibuddy_app/widgets/quotes.dart';

import 'package:pibuddy_app/store.dart';

import 'support/fake_server.dart';
import 'support/prefs.dart';

// 选区引用:线格式往返、发送拼接、三条还原路径、草稿持久化、气泡渲染、
// 代码块与外层选区互不干扰。服务端只当普通文本,这里全程不碰真实服务端。
void main() {
  initTestEnv();

  group('线格式', () {
    test('splitQuotes / serializeQuotes 往返', () {
      const raw =
          '> [Quoted text · assistant]\n> 第一行\n> 第二行\n\n'
          '> [Quoted text · user]\n> 问\n\n正文\n第二行';
      final s = splitQuotes(raw);
      expect(s.quotes.map((q) => q.text), ['第一行\n第二行', '问']);
      expect(s.quotes.map((q) => q.source), ['assistant', 'user']);
      expect(s.text, '正文\n第二行');
      expect(serializeQuotes(s.quotes) + s.text, raw);
    });

    test('引用内空行、正文里的 > 与附件行都原样', () {
      const raw =
          '> [Quoted text · assistant]\n> a\n>\n> b\n\n'
          '[附件] /tmp/x.pdf\n> 不是引用\n正文';
      final s = splitQuotes(raw);
      expect(s.quotes.single.text, 'a\n\nb');
      expect(s.text, '[附件] /tmp/x.pdf\n> 不是引用\n正文');
      expect(parseAttachments(s.text).attachments, ['/tmp/x.pdf']);
    });

    test('没有标记头的 > 文本不算引用;纯正文原样', () {
      const raw = '> 只是引用别人的话\n正文';
      expect(splitQuotes(raw).quotes, isEmpty);
      expect(splitQuotes(raw).text, raw);
      expect(splitQuotes('plain').text, 'plain');
      expect(serializeQuotes([]), '');
    });

    test('queueLabel 去掉引用块与 skill 前缀', () {
      expect(
        queueLabel(
          '/skill:review ${serializeQuotes([Quote('abc', 'assistant')])}看看这个',
        ),
        '看看这个',
      );
      expect(queueLabel(serializeQuotes([Quote('abc', 'assistant')])), '(仅引用)');
    });

    test('addQuote:上限、截断、空白', () {
      final c = ChatController();
      addTearDown(c.dispose);
      expect(c.addQuote(Quote('   ', 'assistant')), isFalse);
      expect(c.addQuote(Quote('x' * 3000, 'assistant')), isTrue);
      expect(c.pendingQuotes.single.text.length, quoteMaxLen + 1); // 2000 + …
      expect(c.addQuote(Quote('2', 'assistant')), isTrue);
      expect(c.addQuote(Quote('3', 'assistant')), isTrue);
      expect(c.addQuote(Quote('4', 'assistant')), isFalse);
      expect(c.notice?.text, '最多引用 $quoteMax 段');
    });
  });

  group('发送与还原', () {
    // 进程内 stub:只认懒创建 + 发消息 + SSE 立断(FakeServer 默认行为)
    test('发送:引用块序列化在正文前,气泡存原文,发完清 chip', () async {
      final server = await FakeServer.start();
      addTearDown(server.close);
      final c = ctrlFor(server);
      addTearDown(c.dispose);
      c.addQuote(Quote('a\nb', 'assistant'));
      c.input.text = '问一下';
      expect(await c.send(), isTrue);
      const wire = '> [Quoted text · assistant]\n> a\n> b\n\n问一下';
      expect(server.bodiesFor('/api/sessions/s1/message').single['text'], wire);
      expect(c.pendingQuotes, isEmpty);
      expect(c.items.whereType<UserMsg>().single.text, wire);
    });

    test('发送:只有引用没有正文也放行,尾部不留空行', () async {
      final server = await FakeServer.start();
      addTearDown(server.close);
      final c = ctrlFor(server);
      addTearDown(c.dispose);
      c.addQuote(Quote('就这一段', 'assistant'));
      expect(await c.send(), isTrue);
      expect(
        server.bodiesFor('/api/sessions/s1/message').single['text'],
        '> [Quoted text · assistant]\n> 就这一段',
      );
    });

    test('restoreToInput:引用拆回 chip,附件行与正文回输入框;append 追加', () {
      final c = ChatController();
      addTearDown(c.dispose);
      c.restoreToInput(
        '${serializeQuotes([Quote('片段', 'assistant')])}[附件] /tmp/a.png\n问一下',
      );
      expect(c.pendingQuotes.single.text, '片段');
      expect(c.input.text, '[附件] /tmp/a.png\n问一下');
      c.input.text = '已有';
      c.restoreToInput('> [Quoted text · user]\n> x\n\n追加', append: true);
      expect(c.input.text, '已有\n追加');
      expect(c.pendingQuotes.map((q) => q.source), ['assistant', 'user']);
    });

    test('撤回排队:skill 前缀回 tag,引用块回 chip', () async {
      final server = await FakeServer.start();
      addTearDown(server.close);
      final c = ctrlFor(server);
      addTearDown(c.dispose);
      c.sessionId = 's1';
      final raw =
          '/skill:review ${serializeQuotes([Quote('abc', 'assistant')])}看看';
      c.pendingQ.add(raw);
      c.input.text = '还没发的';
      await c.unqueue(0);
      expect(c.pendingQ, isEmpty);
      expect(c.selectedSkill?.name, 'review');
      expect(c.pendingQuotes.single.text, 'abc');
      expect(c.input.text, '还没发的\n看看');
    });

    test('引用 chip 随草稿持久化与恢复', () async {
      final c = ChatController();
      addTearDown(c.dispose);
      c.sessionId = 's1';
      c.addQuote(Quote('草稿里的引用', 'assistant'));
      c.input.text = '草稿';
      await Future<void>.delayed(const Duration(milliseconds: 800));
      final p = Store.instance as MemStore;
      expect(p[K.draft('s1')], '草稿');
      expect(jsonDecode(p[K.quotes('s1')]!), [
        {'text': '草稿里的引用', 'source': 'assistant'},
      ]);
      c.pendingQuotes.clear();
      await c.restoreDraft();
      expect(c.pendingQuotes.single.text, '草稿里的引用');
    });
  });

  group('气泡渲染', () {
    Future<void> pump(
      WidgetTester tester,
      ChatController c, {
      bool withInput = true,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                Expanded(child: TranscriptView(c)),
                // 真实页面由 ChatScreen 监听 c 重建 InputBar;这里自己监听
                if (withInput)
                  ListenableBuilder(
                    listenable: c,
                    builder: (_, _) => InputBar(c),
                  ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('用户气泡:引用块渲染成卡片,不露原始标记;展开看全文', (tester) async {
      final c = ChatController();
      addTearDown(c.dispose);
      c.items.add(
        UserMsg('${serializeQuotes([Quote('被引用的片段', 'assistant')])}问一下'),
      );
      await pump(tester, c, withInput: false);
      expect(find.text('引用 · 助手回复'), findsOneWidget);
      expect(find.text('被引用的片段'), findsOneWidget); // 折叠态的一行预览
      expect(find.widgetWithText(SelectableText, '被引用的片段'), findsNothing);
      expect(find.textContaining('Quoted text'), findsNothing);
      expect(find.textContaining('问一下'), findsOneWidget);
      await tester.tap(find.text('引用 · 助手回复'));
      await tester.pumpAndSettle();
      // 预览收起,全文(可选)出现
      expect(find.widgetWithText(SelectableText, '被引用的片段'), findsOneWidget);
      expect(find.text('引用 · 助手回复'), findsOneWidget);
    });

    testWidgets('chip:手机宽度 + 长引用不溢出(预览省略,✕ 留在 chip 内)', (tester) async {
      // 回归:Row 的非 flex 子项宽度无上限,内层 Flexible 省略号曾失效,
      // 长引用把 ✕ 顶出 chip(溢出 381px)
      tester.view.physicalSize = const Size(360, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final c = ChatController();
      addTearDown(c.dispose);
      c.addQuote(Quote(List.filled(40, '很长的引用文字').join(), 'assistant'));
      await pump(tester, c);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final strip = find.byType(PendingQuoteStrip);
      final chip = find
          .ancestor(
            of: find.byIcon(Icons.format_quote_rounded),
            matching: find.byType(Container),
          )
          .first;
      expect(tester.getSize(chip).width, lessThanOrEqualTo(240));
      // ✕ 在 chip 右缘之内
      expect(
        tester.getTopRight(find.byIcon(Icons.close_rounded)).dx,
        lessThanOrEqualTo(tester.getTopRight(strip).dx),
      );
    });

    testWidgets('恰好 2000 字的引用没被截,预览不标「过长已截断」', (tester) async {
      // 预览 sheet 限高 9/16 屏高,默认 600px 测试面装不下 260px 全文区,先掽高
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final c = ChatController();
      addTearDown(c.dispose);
      c.addQuote(
        Quote('x' * quoteMaxLen, 'assistant'),
      ); // controller 不截,存 2000 字
      await pump(tester, c);
      await tester.tap(find.byIcon(Icons.format_quote_rounded));
      await tester.pumpAndSettle();
      expect(find.textContaining('过长已截断'), findsNothing);
    });

    testWidgets('超限引用经 controller 截成 2000+…,预览标「过长已截断」', (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final c = ChatController();
      addTearDown(c.dispose);
      c.addQuote(Quote('x' * (quoteMaxLen + 1), 'assistant'));
      await pump(tester, c);
      await tester.tap(find.byIcon(Icons.format_quote_rounded));
      await tester.pumpAndSettle();
      expect(find.textContaining('过长已截断'), findsOneWidget);
    });

    testWidgets('编辑重发:引用拆回 chip,正文回输入框', (tester) async {
      final c = ChatController();
      addTearDown(c.dispose);
      c.items.add(UserMsg('${serializeQuotes([Quote('片段', 'assistant')])}问一下'));
      await pump(tester, c);
      await tester.longPress(find.textContaining('问一下'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('编辑重发'));
      await tester.pumpAndSettle();
      expect(c.pendingQuotes.single.text, '片段');
      expect(c.input.text, '问一下');
      expect(find.byType(PendingQuoteStrip), findsOneWidget);
    });

    testWidgets('代码块:横向拖动仍滚动;长按工具条有「引用」,不撞外层选区', (tester) async {
      final c = ChatController();
      addTearDown(c.dispose);
      final long = 'x' * 300;
      c.items.add(
        AssistantMsg()
          ..streaming = false
          ..text = '说明\n```dart\nabc def\n$long\n```\n尾注',
      );
      await pump(tester, c);
      final h = find.byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.right,
      );
      expect(h, findsOneWidget);
      // 长按代码文字 → 代码块自己的工具条(全选/复制选中/引用/复制全部)
      // 代码文本比屏宽长(EditableText 中心在屏外),按左上角偏移定位到首行
      final code = find.textContaining('abc def');
      await tester.longPressAt(tester.getTopLeft(code) + const Offset(20, 10));
      await tester.pumpAndSettle();
      expect(find.text('引用'), findsOneWidget);
      expect(find.text('复制全部'), findsOneWidget);
      await tester.tap(find.text('引用'));
      await tester.pumpAndSettle();
      expect(c.pendingQuotes.single.source, 'assistant');
      expect(c.pendingQuotes.single.text, isNotEmpty);
      expect(tester.takeException(), isNull);
      // 从代码块的顶部留白拖:横向滚动照常(文字上的横向拖动本来就归
      // SelectableText,与本次改动无关)
      // (此时输入框上方也多了一条引用 chip 的横向列表,取第一个 = 代码块)
      await tester.dragFrom(
        tester.getTopLeft(h.first) + const Offset(300, 4),
        const Offset(-150, 0),
      );
      await tester.pumpAndSettle();
      expect(
        tester.state<ScrollableState>(h.first).position.pixels,
        greaterThan(0),
      );
    });
  });
}
