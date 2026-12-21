import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';
import 'package:pibuddy_app/widgets/remote_image.dart';

import 'support/fake_server.dart';

/// 展示服务端返回图片的功能(RemoteImage):
/// 1. 用户气泡回显:消息里的图片路径 → GET /api/file → 显示字节
/// 2. 工具结果图:imgs>0 → GET `/api/toolimg/<sessionId>/<toolCallId>/<idx>`
/// 3. 失败退回路径文本;点图进全屏查看器;同 path+server 走 LRU 缓存不重复拉
/// (会话图集的左右滑/缩放见 image_gallery_test.dart)
///
/// 分两层:路由/鉴权用真本地 HttpServer(普通 test,无 FakeAsync 限制);
/// 展示层用 Api 子类直接回字节 —— widget 的 _load 在 FakeAsync 区发起的
/// 真实 socket IO 事件出不了 fake zone,连 runAsync 窗口也收不到连接。
void main() {
  tearDown(resetTestEnv);
  initTestEnv();

  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
  );

  // ---------- 路由层:真本地服务端 ----------
  test(
    'Api.getFile → /api/file?path= 带鉴权;getToolImgSpec → 编码后的 /api/toolimg 三段',
    () async {
      final sawFile = <String>[]; // query path
      final sawTool = <List<String>>[]; // pathSegments
      String? auth;
      final server = await startFakeServer();
      server.unknownStatus = 404; // 只允许这两条路由,别的都是 bug
      server.routes['/api/file'] = (req, _) async {
        auth = req.headers.value('authorization');
        final p = req.uri.queryParameters['path'] ?? '';
        sawFile.add(p);
        if (p == '/tmp/gone.png') {
          req.response.statusCode = 404;
          await req.response.close();
          return;
        }
        req.response.headers.contentType = ContentType.binary;
        req.response.add(png);
        await req.response.close();
      };
      // fixture 路由按精确 path 匹配(无前缀路由):键 = spec 各段 encodeComponent 后的样子
      server.routes['/api/toolimg/s%201/t%209/0'] = (req, _) async {
        sawTool.add(req.uri.pathSegments.sublist(2));
        req.response.headers.contentType = ContentType.binary;
        req.response.add(png);
        await req.response.close();
      };

      final api = Api(server.baseUrl, 't');

      final bytes = await api.getFile('/tmp/pic.png');
      expect(bytes, png);
      expect(sawFile, ['/tmp/pic.png']);
      expect(auth, 'Bearer t');

      // spec 里带空格 → encodeComponent,服务端收到的 segment 解码后还原
      final tool = await api.getToolImgSpec('s 1/t 9/0');
      expect(tool, png);
      expect(sawTool.single, ['s 1', 't 9', '0']);

      // 404 → 抛异常(RemoteImage 据此退回路径文本)
      await expectLater(api.getFile('/tmp/gone.png'), throwsException);
    },
  );

  // ---------- 展示层:Api 子类直接回字节 ----------
  _FakeApi fakeApi(String tag) => _FakeApi(tag, png);

  testWidgets('RemoteImage:先占位加载态,字节到位显示图片;点图进全屏查看器', (tester) async {
    final api = fakeApi('srv1');
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: RemoteImage(api, '/tmp/pic.png'))),
    );
    expect(find.byType(CircularProgressIndicator), findsOneWidget); // 加载占位
    expect(api.fileCalls, 1); // 发起拉取

    await tester.pumpAndSettle(); // 微任务回字节 → Image;无spinner可 settle
    expect(find.byType(Image), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    // 解码在真引擎线程:runAsync 等它完成,否则 Image 未解码是 0x0 点不到
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
    expect(find.byType(RawImage), findsOneWidget); // 解码完成真像素上屏

    // 点图 → 全屏查看器
    await tester.tap(find.byType(RawImage));
    await tester.pumpAndSettle();
    expect(
      find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_GalleryViewer',
      ),
      findsOneWidget,
    );
  });

  testWidgets('LRU 缓存:同 path+server 的时间轴重渲染不再走网络', (tester) async {
    final api = fakeApi('srv2');
    var widgets = MaterialApp(
      home: Scaffold(body: RemoteImage(api, '/tmp/pic.png')),
    );
    await tester.pumpWidget(widgets);
    await tester.pumpAndSettle();
    expect(api.fileCalls, 1);

    // 重渲染:多挂一个同路径实例(第二实例 initState 命中缓存)
    widgets = MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            RemoteImage(api, '/tmp/pic.png'),
            RemoteImage(api, '/tmp/pic.png'),
          ],
        ),
      ),
    );
    await tester.pumpWidget(widgets);
    await tester.pumpAndSettle();
    expect(api.fileCalls, 1); // 没有第二次拉取
    expect(find.byType(Image), findsNWidgets(2));

    // 换 server 前缀 → 不误命中旧字节
    final apiB = fakeApi('srv2-b');
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: RemoteImage(apiB, '/tmp/pic.png'))),
    );
    expect(apiB.fileCalls, 1);
  });

  testWidgets('加载失败退回:抛错显示路径文本;toolImg spec 非法显示(图片加载失败)', (tester) async {
    final api = fakeApi('srv3');
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: RemoteImage(api, '/tmp/gone.png'))),
    );
    await tester.pumpAndSettle();
    expect(find.text('/tmp/gone.png'), findsOneWidget); // 退回路径文本
    expect(find.byType(Image), findsNothing);

    // toolImg:spec 段数≠3 → ArgumentError → 失败文本,不占位
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: RemoteImage(api, 'bad-spec', toolImg: true)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('(图片加载失败)'), findsOneWidget);
    expect(api.toolCalls, isEmpty); // 没打请求
  });

  testWidgets('用户气泡回显:消息里的图片路径抽出渲染并加载,正文保留', (tester) async {
    final api = fakeApi('srv4');
    final c = ChatController();
    addTearDown(c.dispose);
    c.api = api;
    c.items.add(UserMsg('看看这张 /tmp/pic.png 行不行', ts: 1700000000000));
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );

    expect(find.byType(RemoteImage), findsOneWidget); // 路径被抽成图片位
    expect(find.textContaining('看看这张'), findsOneWidget); // 正文保留
    await tester.pumpAndSettle();
    expect(api.fileCalls, 1);
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('工具气泡结果图:行即入口后缩略图只在底单里,按 sessionId/toolCallId/idx 拉', (
    tester,
  ) async {
    final api = fakeApi('srv5');
    final c = ChatController();
    addTearDown(c.dispose);
    c.api = api;
    c.sessionId = 's1';
    final a = AssistantMsg()
      ..streaming = false
      ..text = '截图好了';
    a.tools.add(
      ToolItem(id: 't9', name: 'screenshot', title: '截图')
        ..running = false
        ..imgs = 2,
    );
    c.items.add(
      UserMsg('截个图', ts: 1700000000000)..runOpen = true,
    ); // 工具行在展开时间轴里
    c.items.add(a);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );

    // 行内没有缩略图,也不发请求
    expect(find.byType(RemoteImage), findsNothing);
    expect(api.toolCalls, isEmpty);
    // 点行开底单:两张缩略图按每张一个 idx 拉
    await tester.tap(
      find
          .ancestor(
            of: find.text('screenshot · 截图'),
            matching: find.byType(InkWell),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(find.byType(RemoteImage), findsNWidgets(2));
    expect(api.toolCalls, ['s1/t9/0', 's1/t9/1']); // 每张图一个 idx
  });

  testWidgets('图片徽标:行尾显示 📷N,点行开底单缩略图在底单里', (tester) async {
    final api = fakeApi('srv6');
    final c = ChatController();
    addTearDown(c.dispose);
    c.api = api;
    c.sessionId = 's1';
    final a = AssistantMsg()
      ..streaming = false
      ..text = '读到了';
    a.tools.add(
      ToolItem(id: 't1', name: 'read', title: 'a.png')
        ..running = false
        ..imgs = 1,
    );
    c.items.add(UserMsg('看下图', ts: 1700000000000)..runOpen = true);
    c.items.add(a);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );

    // 行尾徽标 + 轮次条图片 chip(展开态也在)都在,图未加载、也没发请求
    expect(find.byIcon(Icons.photo_outlined), findsNWidgets(2));
    expect(find.text('1'), findsOneWidget);
    expect(find.byType(RemoteImage), findsNothing);
    expect(api.toolCalls, isEmpty);

    // 点行开底单:徽标保留,缩略图在底单里加载
    await tester.tap(
      find
          .ancestor(
            of: find.text('read · a.png'),
            matching: find.byType(InkWell),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.photo_outlined), findsNWidgets(2));
    expect(find.text('1'), findsOneWidget);
    expect(find.byType(RemoteImage), findsOneWidget);
    expect(api.toolCalls, ['s1/t1/0']);
  });

  testWidgets('折叠条图片 chip:轮内有结果图时折叠条显示 📷N(不展开也知道哪轮有图)', (tester) async {
    final api = fakeApi('srv7');
    final c = ChatController();
    addTearDown(c.dispose);
    c.api = api;
    c.sessionId = 's1';
    final a = AssistantMsg()
      ..streaming = false
      ..text = '好了';
    a.tools.add(
      ToolItem(id: 't2', name: 'read', title: 'b.png')
        ..running = false
        ..imgs = 2,
    );
    c.items.add(UserMsg('看下图', ts: 1700000000000)); // runOpen 默认 false → 折叠条
    c.items.add(a);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );

    expect(find.byIcon(Icons.photo_outlined), findsOneWidget); // chip
    expect(find.text('×2'), findsOneWidget); // chip 计数格式 ×N(imgs=2 才带数)
    // 无障碍摘要提图片,读屏用户也能定位
    final sem = tester.widgetList(
      find.byWidgetPredicate(
        (w) => w is Semantics && (w.properties.label ?? '').contains('图片×2'),
      ),
    );
    expect(sem, isNotEmpty);
    expect(find.byType(RemoteImage), findsNothing); // 折叠态不拉字节
  });
}

/// 测试替身:字节直接回(微任务完成,不碰真实 socket);记录调用用于断言
class _FakeApi extends Api {
  final Uint8List bytes;
  int fileCalls = 0;
  final toolCalls = <String>[];
  _FakeApi(String tag, this.bytes) : super(tag, 't');

  @override
  Future<Uint8List> getFile(String path) async {
    fileCalls++;
    if (path == '/tmp/gone.png') throw const HttpException('404');
    return bytes;
  }

  @override
  Future<Uint8List> getToolImgSpec(String spec) async {
    final parts = spec.split('/');
    if (parts.length != 3) throw ArgumentError('toolimg spec: $spec');
    toolCalls.add(spec);
    return bytes;
  }
}
