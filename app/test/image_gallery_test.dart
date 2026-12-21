import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/gestures.dart' show kDoubleTapMinTime;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';
import 'package:pibuddy_app/widgets/image_viewer.dart';
import 'package:pibuddy_app/widgets/input_bar.dart';
import 'package:pibuddy_app/widgets/remote_image.dart';

import 'support/fake_server.dart';

/// 会话图集:点会话里任意一张图(用户上传的 / 工具结果图)→ 从这张开始看整个会话的图,
/// 左右滑切图;放大时翻页手势让给平移。缩略图与大图共用一份字节缓存。
/// 字节走 Api 子类直接回(见 remote_image_test.dart 的说明:FakeAsync 区里不出 socket)
void main() {
  initTestEnv();
  tearDown(resetTestEnv);

  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
  );

  /// 一条用户消息两张图 + 一条工具行两张结果图 → 图集共 4 张(时间轴展开时都渲染缩略图)
  ChatController fourImages(Api api) {
    final c = ChatController();
    addTearDown(c.dispose);
    c.api = api;
    c.sessionId = 's1';
    c.items.add(
      UserMsg('看这两张 /tmp/pic.png /tmp/pic2.png', ts: 1700000000000)
        ..runOpen = true,
    );
    final a = AssistantMsg()
      ..streaming = false
      ..text = '截图好了';
    a.tools.add(
      ToolItem(id: 't9', name: 'screenshot', title: '截图')
        ..running = false
        ..imgs = 2,
    );
    c.items.add(a);
    return c;
  }

  /// 缩略图解码在真引擎线程:等它完成,否则 Image 未解码是 0x0 点不到
  Future<void> decodeThumbs(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
  }

  test('sessionGallery:按时间顺序收集用户图(去上传前缀的文件名)与工具图(工具名 · 标题),按类型走对应接口', () async {
    final api = _FakeApi(png);
    final c = ChatController();
    addTearDown(c.dispose);
    c.api = api;
    c.sessionId = 's1';
    c.items.add(
      UserMsg(
        '<skill name="html-proto">…</skill>\n看这两张\n'
        '/tmp/pibuddy/mfn3k2x1a2b3cz-IMG.jpg\n/tmp/pibuddy/b.png',
        ts: 1,
      ),
    );
    c.items.add(UserMsg('没有图的消息', ts: 2));
    c.items.add(ErrorMsg('出错了'));
    final a = AssistantMsg()..streaming = false;
    a.tools.add(ToolItem(id: '9', name: 'screenshot', title: '截图')..imgs = 2);
    a.tools.add(ToolItem(id: '10', name: 'bash', title: 'ls')..imgs = 0);
    a.tools.add(
      ToolItem(id: '11', name: 'mcp__chrome_devtools__take_screenshot')
        ..imgs = 1,
    );
    c.items.add(a);

    final g = sessionGallery(c);
    expect(g.map((e) => e.key), [
      'u:/tmp/pibuddy/mfn3k2x1a2b3cz-IMG.jpg#0',
      'u:/tmp/pibuddy/b.png#1',
      't9#0',
      't9#1',
      't11#0',
    ]);
    expect(g.map((e) => e.caption), [
      'IMG.jpg',
      'b.png',
      'screenshot · 截图',
      'screenshot · 截图',
      'chrome_devtools · take_screenshot',
    ]);

    await g[0].load();
    await g[1].load();
    expect(api.fileCalls, [
      '/tmp/pibuddy/mfn3k2x1a2b3cz-IMG.jpg',
      '/tmp/pibuddy/b.png',
    ]);
    await g[2].load();
    await g[4].load();
    expect(api.toolCalls, ['s1/9/0', 's1/11/0']);
  });

  testWidgets('点第 2 张用户图 → 从它开始看(2 / 4),左滑到工具图;点工具图也从它开始', (tester) async {
    final api = _FakeApi(png);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(fourImages(api)))),
    );
    await tester.pumpAndSettle();
    await decodeThumbs(tester);
    // 行即入口:工具缩略图在详情底单里,先点行开底单才看得到(2 用户图 + 2 工具图)
    await tester.tap(
      find
          .ancestor(
            of: find.text('screenshot · 截图'),
            matching: find.byType(InkWell),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(find.byType(RawImage), findsNWidgets(4));

    // 底单挡住了时间轴(点击落 ModalBarrier),先关底单再点用户图(底单占屏 85%,点顶部露出的遮罩)
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    expect(find.byType(RawImage), findsNWidgets(2));

    await tester.tap(find.byType(RawImage).at(1));
    await tester.pumpAndSettle();
    expect(find.text('2 / 4'), findsOneWidget);
    expect(find.text('pic2.png'), findsOneWidget); // 小字:文件名

    await tester.drag(find.byType(PageView), const Offset(-600, 0));
    await tester.pumpAndSettle();
    expect(find.text('3 / 4'), findsOneWidget);
    // 工具行标题在背后的时间轴里也有同名文本,限定在看图器内找
    expect(
      find.descendant(
        of: find.byType(Dialog),
        matching: find.text('screenshot · 截图'),
      ),
      findsOneWidget,
    );

    // 关闭 → 再点第一张工具图:重开底单(缩略图只在底单里),从它开始
    await tester.tap(
      find.descendant(
        of: find.byType(Dialog),
        matching: find.byIcon(Icons.close),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(PageView), findsNothing);
    await tester.tap(
      find
          .ancestor(
            of: find.text('screenshot · 截图'),
            matching: find.byType(InkWell),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(find.byType(RawImage), findsNWidgets(4));
    await tester.tap(find.byType(RawImage).at(2));
    await tester.pumpAndSettle();
    expect(find.text('3 / 4'), findsOneWidget);
  });

  testWidgets('放大时翻页手势让给平移:捏合放大后左右滑不切图,双击缩回恢复翻页', (tester) async {
    final api = _FakeApi(png);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(fourImages(api)))),
    );
    await tester.pumpAndSettle();
    await decodeThumbs(tester);
    await tester.tap(find.byType(RawImage).at(0));
    await tester.pumpAndSettle();
    expect(find.text('1 / 4'), findsOneWidget);

    PageView pageView() => tester.widget<PageView>(find.byType(PageView));
    double scale() => tester
        .widget<InteractiveViewer>(find.byType(InteractiveViewer).first)
        .transformationController!
        .value
        .getMaxScaleOnAxis();
    expect(pageView().physics, isA<PageScrollPhysics>());

    // 双指向外捏合(间距 80 → 260)→ 放大
    final center = tester.getCenter(find.byType(InteractiveViewer).first);
    final f1 = await tester.startGesture(
      center - const Offset(40, 0),
      pointer: 1,
    );
    final f2 = await tester.startGesture(
      center + const Offset(40, 0),
      pointer: 2,
    );
    await f1.moveBy(const Offset(-90, 0));
    await f2.moveBy(const Offset(90, 0));
    await tester.pump();
    await f1.up();
    await f2.up();
    await tester.pump();
    expect(pageView().physics, isA<NeverScrollableScrollPhysics>());

    // 放大态左右滑 = 平移,不切图
    await tester.drag(find.byType(PageView), const Offset(-600, 0));
    expect(find.text('1 / 4'), findsOneWidget);

    // 双击缩回 1x → 恢复翻页
    await tester.tap(find.byType(InteractiveViewer).first);
    await tester.pump(kDoubleTapMinTime);
    await tester.tap(find.byType(InteractiveViewer).first);
    await tester.pumpAndSettle();
    expect(scale(), closeTo(1, 0.01));
    expect(pageView().physics, isA<PageScrollPhysics>());
    await tester.drag(find.byType(PageView), const Offset(-600, 0));
    await tester.pumpAndSettle();
    expect(find.text('2 / 4'), findsOneWidget);
  });

  testWidgets('图集里的图拉不到 → 该页显示(图片加载失败)不转圈;单张无小字时不显示计数', (tester) async {
    final api = _FakeApi(png);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () => showGalleryViewer(
                ctx,
                items: [
                  GalleryItem(
                    key: 'gone',
                    load: () => loadImageBytes(api, '/tmp/gone.png'),
                  ),
                ],
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('(图片加载失败)'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('1 / 1'), findsNothing);
  });

  testWidgets('输入框待发送的缩略图也能左右滑(只含这一组待发送图)', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    // serverPath 带 14 位上传前缀:图集小字剥掉前缀只显原名
    c.pendingImages.add(PendingImage('/tmp/pibuddy/mfn3k2x1a2b3cz-a.jpg', png));
    c.pendingImages.add(PendingImage('/tmp/pibuddy/b.jpg', png));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Column(children: [const Spacer(), InputBar(c)])),
      ),
    );
    await decodeThumbs(tester);
    // ✕ 的 44×44 热区盖住缩略图右上角(点那里是移除),开图集要点图内避开热区的位置
    final imgBL = tester.getBottomLeft(find.byType(RawImage).first);
    await tester.tapAt(imgBL + const Offset(12, -12));
    await tester.pumpAndSettle();
    expect(find.text('1 / 2'), findsOneWidget);
    expect(find.text('a.jpg'), findsOneWidget);
    await tester.drag(find.byType(PageView), const Offset(-600, 0));
    await tester.pumpAndSettle();
    expect(find.text('2 / 2'), findsOneWidget);
    expect(find.text('b.jpg'), findsOneWidget);
  });

  testWidgets('待发缩略图 ✕:缩略图右上角外 6px(44×44 热区内)可点中移除', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.pendingImages.add(PendingImage('/tmp/pibuddy/a.jpg', png));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              const Spacer(),
              ListenableBuilder(listenable: c, builder: (_, _) => InputBar(c)),
            ],
          ),
        ),
      ),
    );
    await decodeThumbs(tester);
    // ✕ 热区必须盖到缩略图外 6px:改前 ✕ 盒溢出行高之外,该点不参与命中,列表不变
    final corner = tester.getTopRight(find.byType(Image).first);
    await tester.tapAt(corner + const Offset(6, -6));
    await tester.pump();
    expect(c.pendingImages, isEmpty);
  });
}

/// 测试替身:字节直接回(微任务完成);记录调用用于断言
class _FakeApi extends Api {
  final Uint8List bytes;
  final fileCalls = <String>[];
  final toolCalls = <String>[];
  _FakeApi(this.bytes) : super('srv', 't');

  @override
  Future<Uint8List> getFile(String path) async {
    fileCalls.add(path);
    if (path == '/tmp/gone.png') throw StateError('404');
    return bytes;
  }

  @override
  Future<Uint8List> getToolImgSpec(String spec) async {
    toolCalls.add(spec);
    return bytes;
  }
}
