import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OffsetLayer, RenderRepaintBoundary;
import 'package:flutter/scheduler.dart' show SchedulerBinding;

import '../error_log.dart';
import '../tokens.dart';

/// 底部弹层公共参数:可滚动 + 拖把 + 统一遮罩;maxH 为屏高占比限高
Future<R?> showSheet<R>(
  BuildContext context, {
  double? maxH,
  required WidgetBuilder builder,
}) => showModalBottomSheet<R>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  barrierColor: T.barrier,
  constraints: maxH == null
      ? null
      : BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * maxH),
  builder: builder,
);

/// 通用确认框:取消 + 确认两钮,返回是否确认(任意方式关闭 = false)。
/// [destructive] = 确认钮红色实底(删除类确认);纯文本内容传 [content],
/// 复杂内容传 [contentWidget],二选一。
/// 点确认后弹窗原地化沙(矩形轮廓保持),再被一阵风从左向右吹散,播完才 pop 返回 true;
/// 截帧失败退回普通关闭。
Future<bool> confirmDialog(
  BuildContext context, {
  required String title,
  String? content,
  Widget? contentWidget,
  String action = '删除',
  bool destructive = true,
  Color? barrierColor,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    barrierColor: barrierColor,
    builder: (_) => _ConfirmDissolve(
      title: title,
      content: content,
      contentWidget: contentWidget,
      action: action,
      destructive: destructive,
    ),
  );
  return ok == true;
}

/// 确认框宿主:常态是 RepaintBoundary 包着的 AlertDialog;确认后截当前帧
/// 切成细沙粒子(取真实像素色):先原位保持(轮廓不变),再被风从左向右
/// 按列吹走,播完 pop(true)。
class _ConfirmDissolve extends StatefulWidget {
  final String title;
  final String? content;
  final Widget? contentWidget;
  final String action;
  final bool destructive;

  const _ConfirmDissolve({
    required this.title,
    required this.action,
    required this.destructive,
    this.content,
    this.contentWidget,
  });

  @override
  State<_ConfirmDissolve> createState() => _ConfirmDissolveState();
}

class _ConfirmDissolveState extends State<_ConfirmDissolve>
    with SingleTickerProviderStateMixin {
  final GlobalKey _boundaryKey = GlobalKey();
  final GlobalKey _dialogKey = GlobalKey();
  AnimationController? _ctl;
  ui.Image? _snap;
  List<_Particle>? _pts;
  Size? _size;
  Rect _rect = Rect.zero; // 截帧范围(卡片矩形,边界局部坐标),残影要画回这个位置
  double _cellW = 0, _cellH = 0;

  @override
  void dispose() {
    _ctl?.dispose();
    _snap?.dispose();
    super.dispose();
  }

  /// 弹窗卡片(AlertDialog 内的 Material)在截帧边界里的矩形。AlertDialog 内部是撑满的
  /// Align,边界本身是整屏大:只截卡片这一块,整屏 2x 截图又大又慢。
  Rect? _cardRect(_RenderCardBoundary boundary) {
    RenderBox? card;
    void visit(Element e) {
      if (card != null) return;
      if (e.widget is Material) {
        final r = e.renderObject;
        if (r is RenderBox) card = r;
        return;
      }
      e.visitChildElements(visit);
    }

    _dialogKey.currentContext?.visitChildElements(visit);
    final box = card;
    if (box == null || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero, ancestor: boundary) & box.size;
  }

  Future<void> _confirm() async {
    if (_ctl != null) return; // 消散进行中,防重复触发
    final obj = _boundaryKey.currentContext?.findRenderObject();
    final boundary = obj is _RenderCardBoundary ? obj : null;
    if (boundary == null) {
      Navigator.pop(context, true);
      return;
    }
    // 拷贝成纯 Size:boundary.size 是 debug 用的 _DebugSize,直接传给 CustomPaint 会触发布局断言
    final size = Size(boundary.size.width, boundary.size.height);
    var rect = _cardRect(boundary) ?? (Offset.zero & size); // 截帧范围(边界局部坐标)
    ui.Image? snap;
    try {
      // 刚点完按钮,边界还标着待重绘(墨水效果):等下一帧画完再截,画面才是当下的
      await SchedulerBinding.instance.endOfFrame;
      if (!mounted) return;
      rect = _cardRect(boundary) ?? (Offset.zero & size);
      // then<ui.Image?> 把 Future 的运行期类型参数真正变成可空:直接拿 toImage 的 Future<Image>
      // 去 timeout,onTimeout 返回 null 会在调用处被运行期类型检查当场抛错
      final Future<ui.Image?> pending = boundary
          .toImageRect(rect, pixelRatio: 2)
          .then<ui.Image?>((img) => img);
      // 栅格化迟迟不返回(栅格线程卡住、测试的假时钟)就超时退回普通关闭,不让弹窗卡死;迟到的图直接释放
      snap = await pending.timeout(
        const Duration(milliseconds: 600),
        onTimeout: () {
          debugPrint('[confirm] 截帧超时,退回普通关闭 rect=$rect');
          pending.then((img) => img?.dispose(), onError: (_) {});
          return null;
        },
      );
    } catch (e) {
      ErrorLog.add('confirm 截帧失败: $e'); // 截帧失败:退回普通关闭,记日志便于追查
    }
    if (!mounted) {
      snap?.dispose();
      return;
    }
    if (snap == null) {
      Navigator.pop(context, true); // 截帧失败退回普通关闭
      return;
    }
    final bd = await snap.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (!mounted) {
      snap.dispose();
      return;
    }
    if (bd == null) {
      snap.dispose();
      Navigator.pop(context, true);
      return;
    }
    final px = bd.buffer.asUint8List();
    var cell = 3.0; // 沙粒格距(逻辑 px),颗粒只占格子的一部分、彼此留缝;总量封顶,大弹窗自动加粗
    var cols = (rect.width / cell).ceil().clamp(2, 160);
    var rows = (rect.height / cell).ceil().clamp(2, 160);
    while (cols * rows > 12000) {
      cell += 0.3;
      cols = (rect.width / cell).ceil().clamp(2, 160);
      rows = (rect.height / cell).ceil().clamp(2, 160);
    }
    final rnd = math.Random();
    final pts = <_Particle>[];
    final cw = rect.width / cols;
    final ch = rect.height / rows;
    // 酥松波:从卡片上几个随机种子处向外扩散,格子按到最近种子的距离决定先后,
    // 再叠加一点「左边先酥」(和后面风从左吹来同一个方向)——比逐格白噪音更像风化
    final seeds = List.generate(
      (rect.width * rect.height / 9000).round().clamp(4, 10),
      (_) => (
        Offset(
          rect.left + rnd.nextDouble() * rect.width,
          rect.top + rnd.nextDouble() * rect.height,
        ),
        0.02 + rnd.nextDouble() * 0.04, // 种子起酥时刻
      ),
      growable: false,
    );
    final spread = 0.10 / rect.width; // 波速:横穿卡片用 10% 的时长
    double thawAt(Offset p, int c) {
      var best = 1.0;
      for (final (sp, st) in seeds) {
        final cand = st + (sp - p).distance * spread;
        if (cand < best) best = cand;
      }
      return best + 0.06 * c / cols + (rnd.nextDouble() - .5) * 0.024;
    }

    for (var r = 0; r < rows; r++) {
      for (var c = 0; c < cols; c++) {
        final sx = (((c + .5) * snap.width / cols).toInt()).clamp(
          0,
          snap.width - 1,
        );
        final sy = (((r + .5) * snap.height / rows).toInt()).clamp(
          0,
          snap.height - 1,
        );
        final i = (sy * snap.width + sx) * 4;
        final a = px[i + 3];
        if (a < 8) continue; // 圆角外透明区不生成沙粒
        final center = Offset(
          rect.left + (c + .5) * cw,
          rect.top + (r + .5) * ch,
        );
        pts.add(
          _Particle(
            cell: center, // 整格实心时的位置:严丝合缝铺满卡片,拼出原图的马赛克
            // 落点:横向小抖动 + 略微下沉(酥了之后受重力),颗粒不排成死板的网格
            origin: Offset(
              center.dx + (rnd.nextDouble() - .5) * cw * 0.38,
              center.dy + (0.06 + rnd.nextDouble() * 0.22) * ch,
            ),
            color: Color.fromARGB(a, px[i], px[i + 1], px[i + 2]),
            grain: 0.48 + rnd.nextDouble() * 0.26, // 颗粒占格子的比例:越小缝越明显
            // 整格 → 颗粒的「化沙」:酥松波到了才开始,每粒用时不同,不像整齐划一的收缩
            thaw: thawAt(center, c),
            thawDur: 0.06 + rnd.nextDouble() * 0.04,
            // 化沙完、停一拍,再按横向位置依次被风吹走(从左向右)
            delay: 0.36 + 0.24 * c / cols + 0.05 * rnd.nextDouble(),
            wind: 0.55 + rnd.nextDouble() * 0.45,
            lift: 0.5 + rnd.nextDouble() * 0.5, // 上扬高度个体差异
            swayAmp: 1.5 + rnd.nextDouble() * 3.5,
            jP: rnd.nextDouble() * math.pi * 2,
          ),
        );
      }
    }
    final ctl = AnimationController(vsync: this, duration: T.durScatter);
    setState(() {
      _snap = snap;
      _pts = pts;
      _size = size;
      _rect = rect;
      _cellW = cw;
      _cellH = ch;
      _ctl = ctl;
    });
    await ctl.forward();
    if (!mounted) return;
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final ctl = _ctl;
    if (ctl == null) {
      return _CardBoundary(
        key: _boundaryKey,
        child: AlertDialog(
          key: _dialogKey,
          title: Text(widget.title),
          content:
              widget.contentWidget ??
              (widget.content == null ? null : Text(widget.content!)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              style: widget.destructive
                  ? FilledButton.styleFrom(
                      backgroundColor: cs.error,
                      foregroundColor: cs.onError,
                    )
                  : null,
              onPressed: _confirm,
              child: Text(widget.action),
            ),
          ],
        ),
      );
    }
    return AnimatedBuilder(
      animation: ctl,
      builder: (context, _) => CustomPaint(
        size: _size!,
        painter: _ScatterPainter(
          snap: _snap!,
          pts: _pts!,
          card: _rect,
          cellW: _cellW,
          cellH: _cellH,
          t: ctl.value,
        ),
      ),
    );
  }
}

class _Particle {
  final Offset cell; // 整格实心时的中心(网格正中)
  final Offset origin; // 化沙后的颗粒中心(带抖动)
  final Color color;
  final double grain; // 颗粒占格子的比例(<1 即颗粒间留缝)
  final double thaw; // 整格缩成颗粒的起步时刻(占整段比例)
  final double thawDur; // 整格缩成颗粒用时(占整段比例)
  final double delay; // 起步时刻(占整段比例):先停一小段,再按横向位置,风从左向右
  final double wind; // 横向吹走速度系数
  final double lift; // 上扬高度系数
  final double swayAmp; // 上下轻微摆幅 px
  final double jP; // 摆动相位个体偏差

  _Particle({
    required this.cell,
    required this.origin,
    required this.color,
    required this.grain,
    required this.thaw,
    required this.thawDur,
    required this.delay,
    required this.wind,
    required this.lift,
    required this.swayAmp,
    required this.jP,
  });
}

/// 只截卡片那一块的 RepaintBoundary:`RenderRepaintBoundary.layer` 是 protected,
/// 取子区域的 `OffsetLayer.toImage(bounds)` 只能在 RenderObject 子类里做。
class _CardBoundary extends SingleChildRenderObjectWidget {
  const _CardBoundary({super.key, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderCardBoundary();
}

class _RenderCardBoundary extends RenderRepaintBoundary {
  /// 截 [bounds](本边界局部坐标)这一块;边界还没合成过(没有 layer)就报错
  Future<ui.Image> toImageRect(Rect bounds, {double pixelRatio = 1.0}) {
    final layer = this.layer;
    if (layer is! OffsetLayer) {
      return Future<ui.Image>.error(StateError('boundary has no layer'));
    }
    return layer.toImage(bounds, pixelRatio: pixelRatio);
  }
}

/// 风吹沙散:确认后弹窗原地化沙——颗粒比格子小、彼此留缝,矩形轮廓保持,先停一
/// 小段让人看清沙粒态;随后风从左向右吹过,沙粒按列被带走——沿风向水平吹走、
/// 轻微上扬、拉长成沙痕、渐隐;不向外炸开。
class _ScatterPainter extends CustomPainter {
  final ui.Image snap;
  final List<_Particle> pts;
  final Rect card; // 快照只截了卡片这一块,残影按原位画回去
  final double cellW, cellH, t;
  static const _fade = 0.06; // 原图淡出时长(占整段比例):原图盖在马赛克上面淡掉,画面无跳变
  static const _life = 0.35; // 单粒寿命(占整段比例):最晚起步(0.65)的也在整段末尾归零

  _ScatterPainter({
    required this.snap,
    required this.pts,
    required this.card,
    required this.cellW,
    required this.cellH,
    required this.t,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final carry = size.width * 0.55; // 沿风向吹走的距离
    final liftMax = size.height * 0.16; // 上扬高度
    final paint = Paint()..isAntiAlias = true; // 圆颗粒要抗锯齿,不然 1px 级会闪硬边
    final solid = Paint(); // 整格实心不能抗锯齿:相邻格子的亚像素边会透出发丝缝
    for (final p in pts) {
      // 化沙:整格实心(严丝合缝 = 原图马赛克)缩成留缝颗粒并挪到带抖动的落点,方 → 圆
      final thaw = ((t - p.thaw) / p.thawDur).clamp(0.0, 1.0);
      final prog = ((t - p.delay) / _life).clamp(0.0, 1.0);
      if (prog >= 1) continue;
      if (prog <= 0) {
        if (thaw <= 0) {
          solid.color = p.color;
          // 各向外多画一点:非抗锯齿矩形在亚像素边上按四舍五入取整,严丝合缝反而会漏 1px 缝
          canvas.drawRect(
            Rect.fromCenter(
              center: p.cell,
              width: cellW + 0.5,
              height: cellH + 0.5,
            ),
            solid,
          );
          continue;
        }
        // 先撑一下再松开、稳住:酥松波扫过的那一格「垮」成颗粒、略微下沉,而不是匀速收缩
        final e = Curves.easeInOutCubic.transform(thaw);
        final w = cellW * (1 + (p.grain - 1) * e);
        final h = cellH * (1 + (p.grain - 1) * e);
        paint.color = p.color;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(
              center: Offset.lerp(p.cell, p.origin, e)!,
              width: w,
              height: h,
            ),
            Radius.circular(w * 0.5 * e),
          ),
          paint,
        );
        continue;
      }
      final alpha = p.color.a * math.pow(1 - prog, 1.4).toDouble();
      if (alpha <= 0.01) continue;
      final ex = Curves.easeIn.transform(prog); // 风是加速带走的
      final wob = math.sin(prog * math.pi * 2 + p.jP) * p.swayAmp * ex;
      final pos =
          p.origin + Offset(p.wind * carry * ex, -p.lift * liftMax * ex + wob);
      // 沿风向拉长成沙痕,竖向略收窄
      final w = cellW * p.grain * (1 + 2.2 * ex);
      final h = cellH * p.grain * (1 - 0.3 * ex);
      paint.color = p.color.withValues(alpha: alpha);
      canvas.drawRect(Rect.fromCenter(center: pos, width: w, height: h), paint);
    }
    // 原图盖在最上面淡出(开头 _fade):下面是严丝合缝的马赛克,两者几乎一样,
    // 清晰的字 → 3px 马赛克这一跳被淡出抹平,随后马赛克才开始酥松成沙
    if (t < _fade) {
      final p = Paint()
        ..filterQuality = FilterQuality.medium
        ..color = Color.fromRGBO(0, 0, 0, 1 - t / _fade);
      canvas.drawImageRect(
        snap,
        Rect.fromLTWH(0, 0, snap.width.toDouble(), snap.height.toDouble()),
        card,
        p,
      );
    }
  }

  @override
  bool shouldRepaint(_ScatterPainter old) => old.t != t;
}
