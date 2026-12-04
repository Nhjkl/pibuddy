import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;

/// 把后端一阵一阵推来的文本平滑地"打"出来:
/// - 基础速度 45 字/秒,积压越多越快(约 0.3s 内追平),所以既不会落后太多,也不会一坨一坨跳出;
/// - 非流式(历史/完成/中止)直接显示全文,不做动画;
/// - 不在代理对中间截断(emoji 不会被切成乱码)。
class Typewriter extends StatefulWidget {
  final String text;
  final bool streaming;
  final VoidCallback? onGrow;
  final Widget Function(String shown) builder;
  const Typewriter({
    required this.text,
    required this.streaming,
    required this.builder,
    this.onGrow,
  });

  @override
  State<Typewriter> createState() => _TypewriterState();
}

class _TypewriterState extends State<Typewriter>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  double _pos = 0; // 已显示的字符数(小数,慢速时也能逐帧累积)
  int _len = 0;
  Duration _last = Duration.zero;

  @override
  void initState() {
    super.initState();
    _sync(initial: true);
  }

  @override
  void didUpdateWidget(Typewriter old) {
    super.didUpdateWidget(old);
    // 流式中文本反而变短 = 换了一条消息(会话切换/重发),从头开始打
    if (widget.streaming && widget.text.length < _len) {
      _pos = 0;
      _len = 0;
    }
    _sync();
  }

  void _sync({bool initial = false}) {
    if (!widget.streaming) {
      if (_ticker.isActive) _ticker.stop();
      _pos = widget.text.length.toDouble();
      _len = widget.text.length;
      return;
    }
    if (initial) {
      _pos = 0;
      _len = 0;
    }
    if (!_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    }
  }

  void _tick(Duration elapsed) {
    final dt = (elapsed - _last).inMicroseconds / 1e6;
    _last = elapsed;
    final target = widget.text.length;
    final backlog = target - _pos;
    if (backlog <= 0) return;
    final speed = math.max(45.0, backlog / 0.3);
    _pos = math.min(target.toDouble(), _pos + speed * dt);
    var len = _pos.floor();
    if (len < target && _isLowSurrogate(widget.text.codeUnitAt(len))) len++;
    if (len != _len) {
      setState(() => _len = len);
      widget.onGrow?.call();
    }
  }

  static bool _isLowSurrogate(int cu) => cu >= 0xDC00 && cu <= 0xDFFF;

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final n = _len.clamp(0, widget.text.length);
    return widget.builder(widget.text.substring(0, n));
  }
}
