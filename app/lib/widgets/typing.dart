import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;

import '../util.dart';

/// 把后端一阵一阵推来的文本平滑地"打"出来:
/// - 基础速度按"视觉宽度"计:44 宽度/秒,中文/全角按 2 宽度、拉丁/代码按 1 宽度
///   → 中文约 22 字/秒,英文/代码约 44 字符/秒;
/// - 积压越多越快(约 0.3s 内追平),所以既不会落后太多,也不会一坨一坨跳出;
/// - 非流式(历史/完成/中止)直接显示全文,不做动画;
/// - State 新建时文本就已存在(快照重建/重连/冷启动/滑出视口后回来),
///   视为"已经显示过的历史",直接落位,不逐字重打 —— 否则整段重打会让页面
///   大幅跳动;只有 mount 之后新到的 delta 才参与打字;
/// - 不在字素簇中间截断(ZWJ 序列/旗帜/组合字符等多码元字素不会被切成乱码)。
class Typewriter extends StatefulWidget {
  final String text;
  final bool streaming;
  final VoidCallback? onGrow;
  final Widget Function(String shown) builder;
  const Typewriter({
    super.key,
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
  /// 基础速度:宽度单位/秒;追平窗口:秒
  static const double _baseSpeed = 44;
  static const double _catchUp = 0.3;

  late final Ticker _ticker = createTicker(_tick);
  double _wPos = 0; // 已打出的视觉宽度(小数,逐帧累积)
  double _wShown = 0; // 前 _len 个码元的宽度合计
  double _wTarget = 0; // 全文视觉宽度(随文本增长增量扫描)
  int _len = 0; // 已显示的 UTF-16 码元数
  int _scanned = 0; // _wTarget 已扫描到的码元游标
  Duration _last = Duration.zero;

  /// CJK/全角字符按 2 个宽度单位计(信息密度≈两个拉丁字符)。
  /// 按 UTF-16 code unit 逐码元计宽:代理对两半各计 1,扩展平面字符不整体按 2 宽计
  /// (codeUnitAt 永远取不到 > 0xFFFF 的值,所以区间只对 BMP 生效)。
  static double _weightOf(String s, int i) {
    final c = s.codeUnitAt(i);
    final wide =
        (c >= 0x2E80 && c <= 0x9FFF) || // CJK 部首/注音/日文/汉字
        (c >= 0xF900 && c <= 0xFAFF) || // CJK 兼容表意
        (c >= 0xFF01 && c <= 0xFF60); // 全角标点/字母
    return wide ? 2.0 : 1.0;
  }

  static bool _isHighSurrogate(int cu) => cu >= 0xD800 && cu <= 0xDBFF;
  static bool _isLowSurrogate(int cu) => cu >= 0xDC00 && cu <= 0xDFFF;

  /// 增量扫描全文宽度:只扫 _scanned 之后的新增部分;文本变短则重扫
  void _scan() {
    final t = widget.text;
    if (_scanned > t.length) {
      _scanned = 0;
      _wTarget = 0;
    }
    for (var i = _scanned; i < t.length; i++) {
      _wTarget += _weightOf(t, i);
    }
    _scanned = t.length;
  }

  @override
  void initState() {
    super.initState();
    _sync(initial: true);
  }

  /// builder 闭包捕获外层 context(主题色);主题或配色切换时外层气泡会重 build 并传入
  /// 新的 Typewriter widget,但本 State 仍存活。这里监听主题亮度与主色变化:变了就 setState
  /// 强制重跑 builder,让闭包在新 context 下重取 Theme,避免子树停在旧主题。
  (Brightness, Color)? _themeKey;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final cs = Theme.of(context).colorScheme;
    final key = (cs.brightness, cs.primary);
    if (_themeKey != null && _themeKey != key) {
      // 主题或配色切换:重建(重跑 builder 闭包),子树拿到新样式
      _themeKey = key;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    }
    _themeKey = key;
    // 无障碍:系统开启“减少动画”时全文直接落位,不打字
    if (reduceMotion(context)) _settle();
  }

  /// 减少动画:停帧并全文立即落位(不打字)
  void _settle() {
    if (_ticker.isActive) _ticker.stop();
    _scan();
    _wPos = _wTarget;
    _wShown = _wTarget;
    _len = widget.text.length;
  }

  @override
  void didUpdateWidget(Typewriter old) {
    super.didUpdateWidget(old);
    // 主题/样式变化时外层传入的 builder 闭包已捕获新 context,
    // 但本 State 不重 build 就不会调用它 —— 主动重建一次让闭包生效。
    if (!identical(widget.builder, old.builder)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    }
    // 流式中文本反而变短 = 换了一条消息(会话切换/重发),从头开始打
    if (widget.streaming && widget.text.length < _len) {
      _wPos = 0;
      _wShown = 0;
      _len = 0;
    }
    // 减少动画模式下不做逐帧打字
    if (reduceMotion(context)) {
      _settle();
      return;
    }
    _sync();
  }

  void _sync({bool initial = false}) {
    _scan();
    if (!widget.streaming) {
      if (_ticker.isActive) _ticker.stop();
      _wPos = _wTarget;
      _wShown = _wTarget;
      _len = widget.text.length;
      return;
    }
    if (initial) {
      // mount 前已存在的文本直接落位(见类注释);此后 delta 走正常打字
      _wPos = _wTarget;
      _wShown = _wTarget;
      _len = widget.text.length;
    }
    // 没有积压时不启动逐帧回调,等 didUpdateWidget 带来新文本再启动
    if (!_ticker.isActive && _wTarget > _wPos) {
      _last = Duration.zero;
      _ticker.start();
    }
  }

  void _tick(Duration elapsed) {
    final dt = (elapsed - _last).inMicroseconds / 1e6;
    _last = elapsed;
    _scan();
    final backlog = _wTarget - _wPos;
    if (backlog <= 0) return;
    final speed = math.max(_baseSpeed, backlog / _catchUp);
    _wPos = math.min(_wTarget, _wPos + speed * dt);

    final t = widget.text;
    // 已追平全文(含浮点误差) → 直接显示完整剩余部分
    if (_wPos >= _wTarget - 1e-9) {
      if (_len != t.length) {
        setState(() {
          _len = t.length;
          _wShown = _wTarget;
        });
        widget.onGrow?.call();
      }
      return;
    }
    // 按宽度推进显示长度;代理对成对显示
    var len = _len;
    var w = _wShown;
    while (len < t.length) {
      var cw = _weightOf(t, len);
      var step = 1;
      if (len + 1 < t.length &&
          _isHighSurrogate(t.codeUnitAt(len)) &&
          _isLowSurrogate(t.codeUnitAt(len + 1))) {
        cw += _weightOf(t, len + 1);
        step = 2;
      }
      if (w + cw > _wPos + 1e-9) break; // 这个字符还没"打"完
      w += cw;
      len += step;
    }
    if (len != _len) {
      setState(() {
        _len = len;
        _wShown = w;
      });
      widget.onGrow?.call();
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.text;
    if (_len >= t.length) return widget.builder(t);
    // _len 是码元数(宽度步进,恒落在完整码点上);交付前回退到完整字素簇边界,
    // 多码元字素(ZWJ 序列/旗帜/组合字符)不会被码元切面切开
    final buf = StringBuffer();
    var cu = 0;
    for (final g in t.characters) {
      if (cu + g.length > _len) break;
      buf.write(g);
      cu += g.length;
    }
    return widget.builder(buf.toString());
  }
}
