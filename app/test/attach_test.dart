import 'dart:convert';
import 'dart:io';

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
import 'package:shared_preferences/shared_preferences.dart';

// 附件(文件上传):消息里每个附件一行 `[附件] <绝对路径>`;气泡据此渲染图片 / 文件卡片;
// 附件键(现 + 键)复用忙时发送键的纵向栈浮动菜单(会话组 + 附件组)。

const _pdf = '/tmp/pibuddy/abcdefghij1234-需求文档.pdf';

Future<void> _json(HttpRequest req, Object body, [int code = 200]) async {
  req.response.statusCode = code;
  req.response.headers.contentType = ContentType.json;
  req.response.write(jsonEncode(body));
  await req.response.close();
}

/// 进程内 stub server(send_order_test 同款):卸掉 flutter_test 的全局 HttpClient mock
Future<HttpServer> _stub({
  required List<Map<String, dynamic>> posts,
  int messageCode = 200,
}) async {
  final server = await HttpServer.bind('127.0.0.1', 0);
  server.listen((req) async {
    final path = req.uri.path;
    if (req.method == 'POST' && path == '/api/sessions') {
      await _json(req, {'id': 's1'});
    } else if (req.method == 'POST' && path == '/api/sessions/s1/message') {
      final s = await utf8.decoder.bind(req).join();
      posts.add((jsonDecode(s) as Map).cast<String, dynamic>());
      await _json(req, {'queued': false}, messageCode);
    } else if (path == '/api/sessions/s1/events') {
      req.response.statusCode = 401;
      await req.response.close(); // SSE 立即断 → 走重连,dispose 收尾
    } else {
      await _json(req, <String, dynamic>{});
    }
  });
  return server;
}

Future<void> _waitFor(bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

ChatController _ctrl(HttpServer server) {
  final c = ChatController();
  addTearDown(c.dispose);
  c.settings.serverUrl = 'http://127.0.0.1:${server.port}';
  c.settings.token = 't';
  c.api = Api(c.settings);
  return c;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  SharedPreferences.setMockInitialValues({});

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
    final posts = <Map<String, dynamic>>[];
    final server = await _stub(posts: posts);
    addTearDown(server.close);
    final c = _ctrl(server);
    c.pendingImages.add(PendingImage('/tmp/pibuddy/img.jpg', Uint8List(0)));
    c.pendingFiles.add(PendingFile('需求文档.pdf', 10, _pdf));
    c.input.text = '看看这两个';
    expect(await c.send(), isTrue);
    await _waitFor(() => posts.isNotEmpty);
    expect(posts.single['text'], '看看这两个\n[附件] /tmp/pibuddy/img.jpg\n[附件] $_pdf');
    expect(c.pendingImages, isEmpty);
    expect(c.pendingFiles, isEmpty);
    expect(c.items.whereType<UserMsg>().single.text, posts.single['text']);
  });

  test('发送失败:文件与图片一起还原到待发区,正文回输入框,不吞附件', () async {
    final posts = <Map<String, dynamic>>[];
    final server = await _stub(posts: posts, messageCode: 500);
    addTearDown(server.close);
    final c = _ctrl(server);
    c.pendingImages.add(PendingImage('/tmp/pibuddy/img.jpg', Uint8List(0)));
    c.pendingFiles.add(PendingFile('需求文档.pdf', 10, _pdf));
    c.input.text = '看看';
    await c.send();
    await _waitFor(() => posts.isNotEmpty);
    expect(posts, hasLength(1));
    expect(c.items.whereType<UserMsg>().single.failed, isTrue);
    expect(c.pendingFiles.single.serverPath, _pdf);
    expect(c.pendingImages.single.serverPath, '/tmp/pibuddy/img.jpg');
    expect(c.input.text, '看看');
  });

  testWidgets('用户气泡:`[附件]` 图片渲染为图片、文件渲染为文件卡片,路径本身不显示', (
    tester,
  ) async {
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

  testWidgets('+键:纵向栈菜单两组(会话组+附件组),中心为关闭;点遮罩收起', (
    tester,
  ) async {
    final c = ChatController();
    addTearDown(c.dispose);
    await tester.pumpWidget(
      // 输入栏贴底,与真机一致:菜单要在锚点上方弹出需要上方有足够空间
      MaterialApp(
        home: Scaffold(
          body: Column(children: [const Spacer(), InputBar(c)]),
        ),
      ),
    );
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    // 会话组(原顶栏三入口收归于此)
    expect(find.text('简洁模式'), findsOneWidget);
    expect(find.text('临时会话'), findsOneWidget);
    expect(find.text('新会话'), findsOneWidget);
    // 附件组
    expect(find.text('相册'), findsOneWidget);
    expect(find.text('拍照'), findsOneWidget);
    expect(find.text('文件'), findsOneWidget);
    expect(find.byTooltip('关闭菜单'), findsOneWidget);
    // 菜单弹出在锚点右上方:纵向栈,所有动作都在锚点上方、右缘对齐
    final anchor = tester.getCenter(find.byType(AttachButton));
    expect(tester.getCenter(find.text('文件')).dy, lessThan(anchor.dy));
    expect(tester.getCenter(find.text('拍照')).dy, lessThan(anchor.dy));
    expect(tester.getCenter(find.text('相册')).dy, lessThan(anchor.dy));
    expect(tester.getCenter(find.text('新会话')).dy, lessThan(anchor.dy));
    expect(tester.getCenter(find.text('临时会话')).dy, lessThan(anchor.dy));
    expect(tester.getCenter(find.text('简洁模式')).dy, lessThan(anchor.dy));
    await tester.tapAt(const Offset(5, 5)); // 遮罩
    await tester.pumpAndSettle();
    expect(find.text('相册'), findsNothing);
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
      find.descendant(of: find.byType(RadialSendButton), matching: find.byType(Opacity)).first,
    );
    expect(faded.opacity, 0.55);
    c.pendingFiles.add(PendingFile('a.pdf', 1, _pdf));
    c.refresh();
    await tester.pump();
    final ready = tester.widget<Opacity>(
      find.descendant(of: find.byType(RadialSendButton), matching: find.byType(Opacity)).first,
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
