import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/scheduler.dart' show SchedulerBinding;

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
  AnimationController? _ctl;
  ui.Image? _snap;
  List<_Particle>? _pts;
  Size? _size;
  double _cellW = 0, _cellH = 0;

  @override
  void dispose() {
    _ctl?.dispose();
    _snap?.dispose();
    super.dispose();
  }

  Future<void> _confirm() async {
    if (_ctl != null) return; // 消散进行中,防重复触发
    final obj = _boundaryKey.currentContext?.findRenderObject();
    final boundary = obj is RenderRepaintBoundary ? obj : null;
    if (boundary == null) {
      Navigator.pop(context, true);
      return;
    }
    // 拷贝成纯 Size:boundary.size 是 debug 用的 _DebugSize,直接传给 CustomPaint 会触发布局断言
    final size = Size(boundary.size.width, boundary.size.height);
    ui.Image? snap;
    try {
      // 刚点完按钮,边界还标着待重绘(墨水效果):等下一帧画完再截,否则 debug 下 toImage 断言失败
      await SchedulerBinding.instance.endOfFrame;
      if (!mounted) return;
      final Future<ui.Image?> pending = boundary.toImage(pixelRatio: 2);
      // 栅格化迟迟不返回(栅格线程卡住、测试的假时钟)就超时退回普通关闭,不让弹窗卡死;迟到的图直接释放
      snap = await pending.timeout(const Duration(milliseconds: 400), onTimeout: () {
        pending.then((img) => img?.dispose(), onError: (_) {});
        return null;
      });
    } catch (_) {}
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
    var cols = (size.width / cell).ceil().clamp(2, 160);
    var rows = (size.height / cell).ceil().clamp(2, 160);
    while (cols * rows > 12000) {
      cell += 0.3;
      cols = (size.width / cell).ceil().clamp(2, 160);
      rows = (size.height / cell).ceil().clamp(2, 160);
    }
    final rnd = math.Random();
    final pts = <_Particle>[];
    final cw = size.width / cols;
    final ch = size.height / rows;
    for (var r = 0; r < rows; r++) {
      for (var c = 0; c < cols; c++) {
        final sx = (((c + .5) * snap.width / cols).toInt())
            .clamp(0, snap.width - 1);
        final sy = (((r + .5) * snap.height / rows).toInt())
            .clamp(0, snap.height - 1);
        final i = (sy * snap.width + sx) * 4;
        final a = px[i + 3];
        if (a < 8) continue; // 圆角外透明区不生成沙粒
        pts.add(_Particle(
          // 格子中心 + 小抖动,颗粒不排成死板的网格
          origin: Offset(
            (c + .5) * cw + (rnd.nextDouble() - .5) * cw * 0.38,
            (r + .5) * ch + (rnd.nextDouble() - .5) * ch * 0.38,
          ),
          color: Color.fromARGB(a, px[i], px[i + 1], px[i + 2]),
          grain: 0.48 + rnd.nextDouble() * 0.26, // 颗粒占格子的比例:越小缝越明显
          // 先整体停一小段(沙粒态,让人看清颗粒和间隙),再按横向位置依次被风吹走
          delay: 0.14 + 0.34 * c / cols + 0.05 * rnd.nextDouble(),
          wind: 0.55 + rnd.nextDouble() * 0.45,
          lift: 0.5 + rnd.nextDouble() * 0.5, // 上扬高度个体差异
          swayAmp: 1.5 + rnd.nextDouble() * 3.5,
          jP: rnd.nextDouble() * math.pi * 2,
        ));
      }
    }
    final ctl = AnimationController(vsync: this, duration: T.durScatter);
    setState(() {
      _snap = snap;
      _pts = pts;
      _size = size;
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
      return RepaintBoundary(
        key: _boundaryKey,
        child: AlertDialog(
          title: Text(widget.title),
          content: widget.contentWidget ??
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
          cellW: _cellW,
          cellH: _cellH,
          t: ctl.value,
        ),
      ),
    );
  }
}

class _Particle {
  final Offset origin;
  final Color color;
  final double grain; // 颗粒占格子的比例(<1 即颗粒间留缝)
  final double delay; // 起步时刻(占整段比例):先停一小段,再按横向位置,风从左向右
  final double wind; // 横向吹走速度系数
  final double lift; // 上扬高度系数
  final double swayAmp; // 上下轻微摆幅 px
  final double jP; // 摆动相位个体偏差

  _Particle({
    required this.origin,
    required this.color,
    required this.grain,
    required this.delay,
    required this.wind,
    required this.lift,
    required this.swayAmp,
    required this.jP,
  });
}

/// 风吹沙散:确认后弹窗原地化沙——颗粒比格子小、彼此留缝,矩形轮廓保持,先停一
/// 小段让人看清沙粒态;随后风从左向右吹过,沙粒按列被带走——沿风向水平吹走、
/// 轻微上扬、拉长成沙痕、渐隐;不向外炸开。
class _ScatterPainter extends CustomPainter {
  final ui.Image snap;
  final List<_Particle> pts;
  final double cellW, cellH, t;
  static const _life = 0.46; // 单粒寿命(占整段比例):最晚起步(0.53)的也在整段末尾归零

  _ScatterPainter({
    required this.snap,
    required this.pts,
    required this.cellW,
    required this.cellH,
    required this.t,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // 残影:开头 6% 原帧快速淡去——弹窗「化沙」的瞬间,留缝的沙粒原位原色接住画面
    if (t < 0.06) {
      final p = Paint()
        ..filterQuality = FilterQuality.medium
        ..color = Color.fromRGBO(0, 0, 0, 1 - t / 0.06);
      canvas.drawImageRect(
        snap,
        Rect.fromLTWH(0, 0, snap.width.toDouble(), snap.height.toDouble()),
        Offset.zero & size,
        p,
      );
    }
    final carry = size.width * 0.55; // 沿风向吹走的距离
    final liftMax = size.height * 0.16; // 上扬高度
    final paint = Paint()..isAntiAlias = true; // 圆颗粒要抗锯齿,不然 1px 级会闪硬边
    for (final p in pts) {
      final prog = ((t - p.delay) / _life).clamp(0.0, 1.0);
      if (prog >= 1) continue;
      if (prog <= 0) {
        // 未被吹到:原位原色的小颗粒,之间留缝,整体仍保持弹窗轮廓
        paint.color = p.color;
        canvas.drawCircle(p.origin, cellW * p.grain * 0.5, paint);
        continue;
      }
      final alpha = p.color.a * math.pow(1 - prog, 1.4).toDouble();
      if (alpha <= 0.01) continue;
      final ex = Curves.easeIn.transform(prog); // 风是加速带走的
      final wob = math.sin(prog * math.pi * 2 + p.jP) * p.swayAmp * ex;
      final pos = p.origin + Offset(p.wind * carry * ex, -p.lift * liftMax * ex + wob);
      // 沿风向拉长成沙痕,竖向略收窄
      final w = cellW * p.grain * (1 + 2.2 * ex);
      final h = cellH * p.grain * (1 - 0.3 * ex);
      paint.color = p.color.withValues(alpha: alpha);
      canvas.drawRect(
        Rect.fromCenter(center: pos, width: w, height: h),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_ScatterPainter old) => old.t != t;
}
