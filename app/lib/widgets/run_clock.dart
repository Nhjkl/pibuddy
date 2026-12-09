// 运行指示动画:简洁模式呼吸点、折叠条耗时活表、工作图标弹跳
part of 'bubbles.dart';

/// 简洁模式等接口/轮间空档的呼吸点(详细模式这段由折叠条负责)
class _DotsBlock extends _Block {
  const _DotsBlock();
  @override
  Key get key => const ValueKey('compact-dots');
  @override
  int get fingerprint => 0;
}

/// 简洁模式的"处理中"动画:三点依次明暗呼吸,无文字
class _CompactDots extends StatefulWidget {
  const _CompactDots();

  @override
  State<_CompactDots> createState() => _CompactDotsState();
}

class _CompactDotsState extends State<_CompactDots>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ac = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final rm = reduceMotion(context);
    if (rm && _ac.isAnimating) {
      _ac.stop();
    } else if (!rm && !_ac.isAnimating) {
      _ac.repeat();
    }
  }

  @override
  void dispose() {
    _ac.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final dots = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < 3; i++)
          AnimatedBuilder(
            animation: _ac,
            builder: (_, _) {
              // 三角波呼吸,三点相位错开 0.18
              final t = ((_ac.value - i * 0.18) % 1.0 + 1.0) % 1.0;
              final o = 0.25 + 0.75 * (1 - (2 * t - 1).abs());
              return Opacity(
                opacity: o,
                child: Container(
                  width: 7,
                  height: 7,
                  margin: const EdgeInsets.only(right: 5),
                  decoration: BoxDecoration(
                    color: cs.primary,
                    shape: BoxShape.circle,
                  ),
                ),
              );
            },
          ),
      ],
    );
    // 无障碍:减少动画时三点静态等亮,仍是“等待中”信号
    if (!reduceMotion(context)) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: dots,
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Opacity(opacity: 0.85, child: dots),
    );
  }
}

/// 折叠条尾注活表:任务在跑时每秒走一格,收敛后父级换回静态 Text。跟 _Breath 一样挂在
/// 帧时钟上(run 期间本来就一直出帧),只在字变了才 setState,不碰整条 chips;起点取一次
/// 本机钟,之后按帧时间累加(手机/PC 钟差用 skewMs 换算到服务端时间轴)。
class _RunClock extends StatefulWidget {
  final int startTs; // 服务端时间轴上的起点(用户消息 ts)
  final int skewMs; // 服务端钟 − 本机钟
  final TextStyle style;
  const _RunClock({
    required this.startTs,
    required this.skewMs,
    required this.style,
  });

  @override
  State<_RunClock> createState() => _RunClockState();
}

class _RunClockState extends State<_RunClock>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  late int _t0 = DateTime.now().millisecondsSinceEpoch; // 起跑时的本机钟
  late String _text = fmtDur(_elapsedAt(0));

  int _elapsedAt(int frameMs) =>
      math.max(0, _t0 + frameMs + widget.skewMs - widget.startTs);

  void _tick(Duration elapsed) {
    final t = fmtDur(_elapsedAt(elapsed.inMilliseconds));
    if (t != _text) setState(() => _text = t);
  }

  @override
  void initState() {
    super.initState();
    _ticker.start();
  }

  @override
  void didUpdateWidget(_RunClock old) {
    super.didUpdateWidget(old);
    if (old.skewMs != widget.skewMs || old.startTs != widget.startTs) {
      // 钟差中途估出来了:从现在起按新钟差算
      _t0 = DateTime.now().millisecondsSinceEpoch;
      _text = fmtDur(_elapsedAt(0));
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Text(_text, style: widget.style);
}

/// 工作中的图标弹跳:小皮球原地上下蹦,落地压扁、空中拉伸,active=false 时静态图标。
/// 弹跳高度走真抛物线 hop=4t(1-t)(离地快、顶点飘,像受重力),落地瞬间 scaleX 挤宽/
/// scaleY 压扁模拟碰撞。全部 Transform 绘制层,宽度零变化,不引入布局抖动。
/// 独立 StatefulWidget 自驱动 AnimationController,不依赖外部 setState
class _Breath extends StatefulWidget {
  final IconData icon;
  final Color color;
  final bool active;
  const _Breath({
    required this.icon,
    required this.color,
    required this.active,
  });

  @override
  State<_Breath> createState() => _BreathState();
}

class _BreathState extends State<_Breath> with SingleTickerProviderStateMixin {
  late final AnimationController _ctl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 620),
  );

  @override
  void initState() {
    super.initState();
    if (widget.active) _ctl.repeat();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final rm = reduceMotion(context);
    if (widget.active && !rm && !_ctl.isAnimating) {
      _ctl.repeat();
    } else if ((!widget.active || rm) && _ctl.isAnimating) {
      _ctl
        ..stop()
        ..value = 1;
    }
  }

  @override
  void didUpdateWidget(_Breath old) {
    super.didUpdateWidget(old);
    final rm = reduceMotion(context);
    if (widget.active && !rm && !_ctl.isAnimating) {
      _ctl.repeat();
    } else if ((!widget.active || rm) && _ctl.isAnimating) {
      _ctl
        ..stop()
        ..value = 1;
    }
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  // 弹跳几何(13px 图标实测顺眼值):最高升 3.5px,落地压扁 20%、挤宽 18%,
  // 挤压按 (1-hop)^4 收窄——只在触地瞬间一闪,空中完全不变形。
  static const _hopHeight = 3.5;
  static const _squashY = 0.20;
  static const _stretchX = 0.18;

  @override
  Widget build(BuildContext context) {
    // 无障碍:减少动画时不弹跳,但保留轮廓→实心的状态信号
    if (!widget.active || reduceMotion(context)) {
      return Icon(
        widget.active ? _filledOf(widget.icon) : widget.icon,
        size: 13,
        color: widget.color,
      );
    }
    // 工作中:轮廓变实心(实心/轮廓的形状差远比亮度差醒目)+ 皮球弹跳。
    // t 每周期 0→1:hop 抛物线 0→1→0,起跳/落地都在周期首尾,repeat() 无缝循环。
    final icon = Icon(_filledOf(widget.icon), size: 13, color: widget.color);
    return AnimatedBuilder(
      animation: _ctl,
      builder: (context, child) {
        final t = _ctl.value;
        final hop = 4 * t * (1 - t); // 真抛物线:重力感,离地加速、顶点飘
        final squash = math.pow(1 - hop, 4).toDouble();
        // 不加 Opacity 脉动:明暗循环读起来是闪烁;跳动+压扁已足够表达工作态
        return Transform.translate(
          offset: Offset(0, -_hopHeight * hop),
          child: Transform(
            alignment: Alignment.bottomCenter, // 压扁锚在地面,像球着地
            transform: Matrix4.diagonal3Values(
              1 + _stretchX * squash,
              1 - _squashY * squash,
              1,
            ),
            child: child,
          ),
        );
      },
      child: icon,
    );
  }

  /// 轮廓图标 → 实心变体:工作态的“变实”信号
  static IconData _filledOf(IconData i) => switch (i) {
    Icons.cloud_outlined => Icons.cloud,
    Icons.psychology_alt => Icons.psychology,
    Icons.build_outlined => Icons.build,
    Icons.cancel_outlined => Icons.cancel,
    Icons.chat_bubble_outline => Icons.chat_bubble,
    _ => i,
  };
}
