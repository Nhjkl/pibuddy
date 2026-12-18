import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/util.dart';
import 'package:pibuddy_app/widgets/attach_button.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';
import 'package:pibuddy_app/widgets/input_bar.dart';
import 'package:pibuddy_app/widgets/radial_send_button.dart';

import 'support/fake_server.dart';

// 附件(文件上传):消息里每个附件一行 `[附件] <绝对路径>`;气泡据此渲染图片 / 文件卡片;
// 附件键(现 + 键)复用忙时发送键的纵向栈浮动菜单(会话组 + 附件组)。

const _pdf = '/tmp/pibuddy/abcdefghij1234-需求文档.pdf';

void main() {
  initTestEnv();

  group('parseAttachments', () {
    test('`[附件] 路径` 行:路径进附件、文字保留换行;裸图片路径(旧消息)也算附件', () {
      final r = parseAttachments(
        '帮我看下\n[附件] $_pdf\n[附件] /tmp/pibuddy/abc.jpg\n\n谢谢',
      );
      expect(r.attachments, [_pdf, '/tmp/pibuddy/abc.jpg']);
      expect(r.text, '帮我看下\n\n\n\n谢谢'); // 附件行留空行,气泡侧再压成空一行
      expect(isImagePath('/tmp/pibuddy/abc.jpg'), isTrue);
      expect(isImagePath(_pdf), isFalse);
    });

    test('`[附件]` 后面不是绝对路径时按普通文字显示,不吞字', () {
      final r = parseAttachments('[附件] 不是路径 /tmp/x.pdf 在句中');
      expect(r.attachments, isEmpty);
      expect(r.text, '[附件] 不是路径 /tmp/x.pdf 在句中');
      expect(parseAttachments('  ').text, '');
    });

    test('fileExt: 取小写扩展名,无扩展名 / 点开头返回空', () {
      expect(fileExt('a/b/C.PDF'), 'pdf');
      expect(fileExt('README'), '');
      expect(fileExt('.bashrc'), '');
    });

    test('fmtBytes: B/KB/MB/GB 进制与小数位', () {
      expect(fmtBytes(512), '512 B');
      expect(fmtBytes(1536), '1.5 KB');
      expect(fmtBytes(20 * 1024), '20 KB');
      expect(fmtBytes(3 * 1024 * 1024), '3.0 MB');
      expect(fmtBytes(15 * 1024 * 1024), '15 MB');
    });
  });

  test('发送:图片与文件各拼一行 `[附件] 路径` 跟在正文后,待发区清空', () async {
    final server = await FakeServer.start();
    addTearDown(server.close);
    final c = ctrlFor(server);
    addTearDown(c.dispose);
    // 惰性视图:随到达的请求增长,不是快照
    final posts = server.bodiesFor('/api/sessions/s1/message');
    c.pendingImages.add(PendingImage('/tmp/pibuddy/img.jpg', Uint8List(0)));
    c.pendingFiles.add(PendingFile('需求文档.pdf', 10, _pdf));
    c.input.text = '看看这两个';
    expect(await c.send(), isTrue);
    await until(() => posts.isNotEmpty);
    expect(
      posts.single['text'],
      '看看这两个\n[附件] /tmp/pibuddy/img.jpg\n[附件] $_pdf',
    );
    expect(c.pendingImages, isEmpty);
    expect(c.pendingFiles, isEmpty);
    expect(c.items.whereType<UserMsg>().single.text, posts.single['text']);
  });

  test('发送失败:文件与图片一起还原到待发区,正文回输入框,不吞附件', () async {
    final server = await FakeServer.start();
    addTearDown(server.close);
    server.messageCode = 500;
    final c = ctrlFor(server);
    addTearDown(c.dispose);
    // 惰性视图:随到达的请求增长,不是快照
    final posts = server.bodiesFor('/api/sessions/s1/message');
    c.pendingImages.add(PendingImage('/tmp/pibuddy/img.jpg', Uint8List(0)));
    c.pendingFiles.add(PendingFile('需求文档.pdf', 10, _pdf));
    c.input.text = '看看';
    await c.send();
    await until(() => posts.isNotEmpty);
    expect(posts, hasLength(1));
    expect(c.items.whereType<UserMsg>().single.failed, isTrue);
    expect(c.pendingFiles.single.serverPath, _pdf);
    expect(c.pendingImages.single.serverPath, '/tmp/pibuddy/img.jpg');
    expect(c.input.text, '看看');
  });

  testWidgets('用户气泡:`[附件]` 图片渲染为图片、文件渲染为文件卡片,路径本身不显示', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.items.add(UserMsg('看这个\n[附件] /tmp/pibuddy/abc.jpg\n[附件] $_pdf'));
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    await tester.pump();
    expect(find.byType(FileCard), findsOneWidget);
    expect(find.text('需求文档.pdf'), findsOneWidget);
    expect(find.text('PDF'), findsOneWidget);
    expect(find.textContaining('abcdefghij1234'), findsNothing); // 服务器路径只在详情面板里
    expect(find.text('看这个'), findsOneWidget);
    expect(find.textContaining('[附件]'), findsNothing);
    expect(FileCard.displayName('/tmp/pibuddy/oldformat.jpg'), 'oldformat.jpg');
  });

  testWidgets('+键回归纯附件菜单(相册/拍照/文件),新会话钮短按新会话/长按临时会话', (tester) async {
    final c = ChatController();
    c.api = Api(c.settings.serverUrl, c.settings.token);
    addTearDown(c.dispose);
    await tester.pumpWidget(
      // 输入栏贴底,与真机一致:菜单要在锚点上方弹出需要上方有足够空间
      MaterialApp(
        home: Scaffold(body: Column(children: [const Spacer(), InputBar(c)])),
      ),
    );
    await tester.tap(find.byTooltip('添加附件'));
    await tester.pumpAndSettle();
    // 纯附件组,不再混放会话入口
    expect(find.text('简洁模式'), findsNothing);
    expect(find.text('临时会话'), findsNothing);
    expect(find.text('新会话'), findsNothing);
    expect(find.text('相册'), findsOneWidget);
    expect(find.text('拍照'), findsOneWidget);
    expect(find.text('文件'), findsOneWidget);
    expect(find.byTooltip('关闭菜单'), findsOneWidget);
    final anchor = tester.getCenter(find.byType(AttachButton));
    expect(tester.getCenter(find.text('文件')).dy, lessThan(anchor.dy));
    expect(tester.getCenter(find.text('拍照')).dy, lessThan(anchor.dy));
    expect(tester.getCenter(find.text('相册')).dy, lessThan(anchor.dy));
    await tester.tapAt(const Offset(5, 5)); // 遮罩
    await tester.pumpAndSettle();
    expect(find.text('相册'), findsNothing);

    // 底行新会话钮:长按进入临时会话,短按回到正式新会话
    final newBtn = find.byKey(const ValueKey('new-session-btn'));
    expect(newBtn, findsOneWidget);
    // 新会话钮与附件键均为 44×44 热区 + 40×40 正圆,与发送键同径同高
    for (final host in [newBtn, find.byType(AttachButton)]) {
      expect(tester.getSize(host), const Size(44, 44));
      final disc = find.descendant(of: host, matching: find.byType(Ink));
      expect(tester.getSize(disc), const Size(40, 40));
      final deco = tester.widget<Ink>(disc).decoration as BoxDecoration;
      expect(deco.shape, BoxShape.circle);
    }
    await tester.longPress(newBtn);
    await tester.pumpAndSettle();
    expect(c.temp, isTrue);
    await tester.tap(newBtn);
    await tester.pumpAndSettle();
    expect(c.temp, isFalse);
  });

  testWidgets('有待发送文件时发送键不再变淡(与图片一致)', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: c,
            builder: (_, _) => InputBar(c),
          ),
        ),
      ),
    );
    final faded = tester.widget<Opacity>(
      find
          .descendant(
            of: find.byType(RadialSendButton),
            matching: find.byType(Opacity),
          )
          .first,
    );
    expect(faded.opacity, 0.55);
    c.pendingFiles.add(PendingFile('a.pdf', 1, _pdf));
    c.refresh();
    await tester.pump();
    final ready = tester.widget<Opacity>(
      find
          .descendant(
            of: find.byType(RadialSendButton),
            matching: find.byType(Opacity),
          )
          .first,
    );
    expect(ready.opacity, 1);
    expect(find.text('a.pdf'), findsOneWidget);
    expect(find.text('1 B'), findsOneWidget);
    // 移除 chip → 待发区清空,发送键回到变淡
    await tester.tap(find.byTooltip('移除'));
    await tester.pump();
    expect(c.pendingFiles, isEmpty);
    expect(find.text('a.pdf'), findsNothing);
  });

  test('单附件上限 15MiB,与服务端一致', () {
    expect(attachMaxBytes, 15 * 1024 * 1024);
  });
}
