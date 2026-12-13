import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;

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
/// 点确认后弹窗本体切成粒子四散消散,播完才 pop 返回 true;截帧失败退回普通关闭。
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
/// 切成 cell 粒子(取真实像素色,向外散射+上飘+渐隐)替换本体播放,收尾 pop(true)。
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
    final size = boundary.size;
    ui.Image? snap;
    try {
      snap = await boundary.toImage(pixelRatio: 2);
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
    const cell = 7.0; // 粒子粒度(逻辑 px):越小越细腻,行列数封顶防大弹窗爆量
    final cols = (size.width / cell).ceil().clamp(2, 56);
    final rows = (size.height / cell).ceil().clamp(2, 56);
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
        if (a < 8) continue; // 圆角外透明区不生成粒子
        final nx = (c + .5) / cols - .5;
        final ny = (r + .5) / rows - .5;
        final len = math.sqrt(nx * nx + ny * ny);
        final dir = len < 1e-6
            ? const Offset(0, -1)
            : Offset(nx / len, ny / len);
        // 向外散射 + 随机抖动(偏上)+ 随机速度与启动延迟
        final v = dir + Offset(rnd.nextDouble() - .5, rnd.nextDouble() - .7);
        final d = v.distance;
        pts.add(_Particle(
          origin: Offset((c + .5) * cw, (r + .5) * ch),
          color: Color.fromARGB(a, px[i], px[i + 1], px[i + 2]),
          vel: d < 1e-6
              ? const Offset(0, -1)
              : v / d * (0.4 + rnd.nextDouble() * 0.6),
          delay: rnd.nextDouble() * 0.22,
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
      _ctl = ctl..forward();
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
  final Offset vel; // 单位方向 × 速度系数(占最大位移的比例)
  final double delay; // 0~0.22 启动延迟占比

  _Particle({
    required this.origin,
    required this.color,
    required this.vel,
    required this.delay,
  });
}

class _ScatterPainter extends CustomPainter {
  final ui.Image snap;
  final List<_Particle> pts;
  final double cellW, cellH, t;

  _ScatterPainter({
    required this.snap,
    required this.pts,
    required this.cellW,
    required this.cellH,
    required this.t,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // 残影:前 18% 让原帧快速淡去,与粒子层无缝衔接,看不出「整块→像素」跳变
    if (t < 0.18) {
      final p = Paint()
        ..filterQuality = FilterQuality.medium
        ..color = Color.fromRGBO(0, 0, 0, 1 - t / 0.18);
      canvas.drawImageRect(
        snap,
        Rect.fromLTWH(0, 0, snap.width.toDouble(), snap.height.toDouble()),
        Offset.zero & size,
        p,
      );
    }
    final maxDist = size.longestSide * 0.55;
    final rise = size.height * 0.12; // 整体上飘量
    final paint = Paint()..isAntiAlias = false;
    for (final p in pts) {
      final tp = ((t - p.delay) / (1 - p.delay)).clamp(0.0, 1.0);
      if (tp >= 1) continue;
      final e = Curves.easeOutCubic.transform(tp);
      final alpha = p.color.a * (1 - tp) * (1 - tp);
      if (alpha <= 0.01) continue;
      paint.color = p.color.withValues(alpha: alpha);
      final s = 1 - 0.3 * e;
      canvas.drawRect(
        Rect.fromCenter(
          center: p.origin +
              Offset(p.vel.dx * maxDist * e, p.vel.dy * maxDist * e - rise * e),
          width: cellW * s,
          height: cellH * s,
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_ScatterPainter old) => old.t != t;
}
