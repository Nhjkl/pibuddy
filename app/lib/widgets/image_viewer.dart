import 'dart:async' show FutureOr;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show Uint8List;
import 'package:flutter/material.dart';

import '../tokens.dart';

/// 看图器里的一页。[key] 在图集内唯一定位「点的是第几张」;
/// [caption] 是底部小字(文件名/工具名),可空。
class GalleryItem {
  final String key;
  final String? caption;

  /// 字节惰性取:已拉过的(缩略图)走共用 LRU 缓存即时命中;
  /// 同步给得出的(本地缩略图)不闪加载态
  final FutureOr<Uint8List> Function() load;
  const GalleryItem({required this.key, required this.load, this.caption});
}

/// 黑底全屏图集:左右滑切图,捏合缩放/双指平移,双击在 1x ↔ 2.5x 间切换,
/// 点右上角关闭。放大状态下翻页手势让给平移——图片贴边继续滑也不会误切走,
/// 缩回 1x(或双击)才恢复翻页
void showGalleryViewer(
  BuildContext context, {
  required List<GalleryItem> items,
  int index = 0,
}) {
  if (items.isEmpty) return;
  showDialog(
    context: context,
    barrierColor: Colors.black,
    builder: (_) => _GalleryViewer(items: items, index: index),
  );
}

class _GalleryViewer extends StatefulWidget {
  final List<GalleryItem> items;
  final int index;
  const _GalleryViewer({required this.items, required this.index});

  @override
  State<_GalleryViewer> createState() => _GalleryViewerState();
}

class _GalleryViewerState extends State<_GalleryViewer> {
  late final _pc = PageController(initialPage: widget.index);
  late int _page = widget.index;

  /// 各页当前缩放(页自己上报)。只有当前页可能被放大:放大的页翻不走,
  /// 离开过的页都已缩回 1x,所以不用管离屏页被回收后的陈旧值
  final _scales = <int, double>{};
  static const _zoomedAbove = 1.01;
  bool get _zoomed => (_scales[_page] ?? 1) > _zoomedAbove;

  void _onScale(int i, double s) {
    if (!mounted) return;
    final was = _zoomed;
    _scales[i] = s;
    // 只在「放大 ⇄ 原大」切换时重建(翻页手势归属变了),缩放过程逐帧不重建
    if (i == _page && was != _zoomed) setState(() {});
  }

  @override
  void dispose() {
    _pc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.items.length;
    final mq = MediaQuery.of(context);
    final top = math.max(16.0, mq.padding.top + 8);
    final bottom = math.max(16.0, mq.padding.bottom + 12);
    final caption = widget.items[_page].caption;
    final showCaption = caption != null && caption.isNotEmpty;
    return Dialog(
      insetPadding: EdgeInsets.zero,
      backgroundColor: Colors.transparent,
      child: Stack(
        children: [
          PageView.builder(
            controller: _pc,
            // 放大时锁翻页:单指拖动交给 InteractiveViewer 平移;
            // 1x 时拖动 18px 即被翻页认领(缩放手势要 36px 才认领),不冲突
            physics: _zoomed
                ? const NeverScrollableScrollPhysics()
                : const PageScrollPhysics(),
            // 相邻页提前物化:字节预取,滑过去不先见转圈
            allowImplicitScrolling: true,
            itemCount: n,
            onPageChanged: (i) => setState(() => _page = i),
            itemBuilder: (_, i) => _GalleryPage(
              key: ValueKey(widget.items[i].key),
              item: widget.items[i],
              viewSize: mq.size,
              onScale: (s) => _onScale(i, s),
            ),
          ),
          Positioned(
            top: top,
            right: 12,
            child: IconButton.filledTonal(
              style: IconButton.styleFrom(backgroundColor: Colors.black54),
              icon: const Icon(Icons.close, color: Colors.white),
              onPressed: () => Navigator.pop(context),
            ),
          ),
          if (n > 1 || showCaption)
            Positioned(
              left: 0,
              right: 0,
              bottom: bottom,
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: mq.size.width * 0.8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(T.rPill),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (n > 1)
                          Text(
                            '${_page + 1} / $n',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: T.fsLabel,
                              height: 1.2,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        if (showCaption)
                          Padding(
                            padding: EdgeInsets.only(top: n > 1 ? 2 : 0),
                            child: Text(
                              caption,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: T.fsMicro,
                                height: 1.2,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 单页:取字节 → 可缩放图。缩放经 [onScale] 上报给看图器决定翻页手势归属
class _GalleryPage extends StatefulWidget {
  final GalleryItem item;
  final ValueChanged<double> onScale;
  final Size viewSize; // 解码上限按屏幕算:全屏看够清晰,又不把 12MP 原图整个解进内存
  const _GalleryPage({
    super.key,
    required this.item,
    required this.onScale,
    required this.viewSize,
  });

  @override
  State<_GalleryPage> createState() => _GalleryPageState();
}

class _GalleryPageState extends State<_GalleryPage>
    with SingleTickerProviderStateMixin {
  final _tc = TransformationController();
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: T.durBase,
  )..addListener(_tick);
  Tween<Matrix4>? _tween;
  Uint8List? _bytes;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _tc.addListener(_report);
    try {
      final r = widget.item.load();
      if (r is Uint8List) {
        _bytes = r;
      } else {
        r.then(_ok, onError: (Object _) => _fail());
      }
    } catch (_) {
      // 同步读/解码失败:直接进失败占位
      _failed = true;
    }
  }

  void _ok(Uint8List b) {
    if (mounted) setState(() => _bytes = b);
  }

  void _fail() {
    if (mounted) setState(() => _failed = true);
  }

  void _tick() {
    final t = _tween;
    if (t != null) _tc.value = t.evaluate(_anim);
  }

  void _report() => widget.onScale(_tc.value.getMaxScaleOnAxis());

  /// 双击:放大时回 1x;1x 时以点击处为中心放大到 2.5x(该点在缩放前后不动)
  void _onDoubleTap(TapDownDetails d) {
    const s = 2.5;
    final zoomed = _tc.value.getMaxScaleOnAxis() > 1.01;
    // 注意括号:`cond ? a : b..x()` 的级联会作用在整个条件表达式上,两个分支都被放大
    final end = zoomed
        ? Matrix4.identity()
        : (Matrix4.identity()
            // 以点击处为中心放大:该点缩放前后不动(位移 = -(s-1)·p)
            ..translateByDouble(
              -d.localPosition.dx * (s - 1),
              -d.localPosition.dy * (s - 1),
              0,
              1,
            )
            ..scaleByDouble(s, s, s, 1));
    _tween = Matrix4Tween(begin: _tc.value.clone(), end: end);
    _anim.forward(from: 0);
  }

  @override
  void dispose() {
    _anim.dispose();
    _tc.removeListener(_report);
    _tc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_bytes == null) {
      return Center(
        child: _failed
            ? const Text(
                '(图片加载失败)',
                style: TextStyle(color: Colors.white70, fontSize: T.fsLabel),
              )
            : const CircularProgressIndicator(color: Colors.white54),
      );
    }
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque, // 黑边区域也算在图上
      onDoubleTapDown: _onDoubleTap,
      onDoubleTap: () {},
      child: InteractiveViewer(
        transformationController: _tc,
        minScale: 1,
        maxScale: 6,
        child: SizedBox.expand(
          child: Image(
            // 等比缩到 2 倍屏幕以内(只缩不放):长截图/大照片不会整张解码撑爆内存
            image: ResizeImage(
              MemoryImage(_bytes!),
              width: (widget.viewSize.width * dpr * 2).round(),
              height: (widget.viewSize.height * dpr * 2).round(),
              policy: ResizeImagePolicy.fit,
            ),
            fit: BoxFit.contain,
            gaplessPlayback: true,
          ),
        ),
      ),
    );
  }
}
