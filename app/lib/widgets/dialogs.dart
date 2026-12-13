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
/// 点确认后弹窗本体切成细沙随风慢慢飘散,播完才 pop 返回 true;截帧失败退回普通关闭。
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
/// 切成细沙粒子(取真实像素色),风从左向右扫过:粒子依次起步、右飘上浮、
/// 正弦摇摆、渐隐缩小,播完 pop(true)。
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
    var cell = 2.7; // 沙粒粒度(逻辑 px);粒子总量封顶,大弹窗自动加粗
    var cols = (size.width / cell).ceil().clamp(2, 160);
    var rows = (size.height / cell).ceil().clamp(2, 160);
    while (cols * rows > 9800) {
      cell += 0.4;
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
          origin: Offset((c + .5) * cw, (r + .5) * ch),
          color: Color.fromARGB(a, px[i], px[i + 1], px[i + 2]),
          delay: 0.28 * c / cols + 0.06 * r / rows + 0.16 * rnd.nextDouble(),
          wind: 0.35 + rnd.nextDouble() * 0.65,
          scale: 0.8 + rnd.nextDouble() * 0.4,
          jA: 0.7 + rnd.nextDouble() * 0.6, // 流带摆幅个体差异
          jP: rnd.nextDouble() * math.pi,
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
  final double delay; // 起步时刻(占整段比例):风从左向右扫 + 随机
  final double wind; // 横向飘移系数
  final double scale; // 沙粒大小抖动
  final double jA; // 流带摆幅个体差异
  final double jP; // 摆动相位个体偏差

  _Particle({
    required this.origin,
    required this.color,
    required this.delay,
    required this.wind,
    required this.scale,
    required this.jA,
    required this.jP,
  });
}

class _ScatterPainter extends CustomPainter {
  final ui.Image snap;
  final List<_Particle> pts;
  final double cellW, cellH, t;
  static const _life = 0.5; // 单粒寿命(占整段比例):起步再晚也在整段末尾同时归零

  _ScatterPainter({
    required this.snap,
    required this.pts,
    required this.cellW,
    required this.cellH,
    required this.t,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // 残影:开头 10% 原帧快速淡去,盖住「原图 → 沙粒」的取样差
    if (t < 0.10) {
      final p = Paint()
        ..filterQuality = FilterQuality.medium
        ..color = Color.fromRGBO(0, 0, 0, 1 - t / 0.10);
      canvas.drawImageRect(
        snap,
        Rect.fromLTWH(0, 0, snap.width.toDouble(), snap.height.toDouble()),
        Offset.zero & size,
        p,
      );
    }
    final maxDx = size.width * 0.26;
    final lift = size.height * 0.10; // 起步时被风轻轻抳起
    final fall = size.height * 0.75; // 随后加速倾泻
    final paint = Paint()..isAntiAlias = false;
    for (final p in pts) {
      final prog = ((t - p.delay) / _life).clamp(0.0, 1.0);
      if (prog >= 1) continue;
      final fade = math.pow(1 - prog, 1.2).toDouble();
      final alpha = p.color.a * fade;
      if (alpha <= 0.01) continue;
      final ex = Curves.easeOutQuad.transform(prog);
      paint.color = p.color.withValues(alpha: alpha);
      // 流带摇曳:相位由位置推(同一水平带的沙一起走),个体只留小偏差
      final sway = math.sin(
            p.origin.dy * 0.05 +
                p.origin.dx * 0.015 +
                prog * math.pi * 1.8 +
                p.jP,
          ) *
          3.0 *
          p.jA *
          ex;
      // 先被风抳起一点,再重力加速倾泻;ex/幂次都从 0 起步,未起步沙粒原地不动
      final dy = fall * math.pow(prog, 1.7) - lift * ex;
      // 水平方向拉长成沙痕,竖向略收窄
      final w = cellW * p.scale * (1 + 0.5 * prog);
      final h = cellH * p.scale * (1 - 0.15 * prog);
      canvas.drawRect(
        Rect.fromCenter(
          center: p.origin +
              Offset(p.wind * maxDx * ex + sway, dy),
          width: w,
          height: h,
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_ScatterPainter old) => old.t != t;
}
