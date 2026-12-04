import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../chat_controller.dart';
import '../models.dart';
import '../tokens.dart';

/// 旁白弹幕:带工具轮次的正文(过程旁白)不再挂在折叠条下追加又消失,
/// 落定瞬间从左下角冒泡、上飘约 45% 视口高、半程淡出(~5s)。
/// 只播报旁白(tools 非空的轮);答案走答案气泡 / 锚定气泡(ReplyPopup)。
/// 不依赖折叠条几何(ambient),简洁模式也播(那是旁白唯一的露出渠道)。
class ReplyDanmaku extends StatefulWidget {
  final ChatController c;
  final ScrollController scroll;
  const ReplyDanmaku(this.c, this.scroll, {super.key});

  @override
  State<ReplyDanmaku> createState() => _ReplyDanmakuState();
}

class _Flight {
  final AnimationController ctrl;
  final UserMsg user;
  final AssistantMsg turn;
  final int lane; // 同时多轮落定时错开的纵向泳道
  _Flight(this.ctrl, this.user, this.turn, this.lane);
}

class _ReplyDanmakuState extends State<ReplyDanmaku>
    with TickerProviderStateMixin {
  static const _fly = Duration(milliseconds: 5200);
  static const _lanes = 3;
  int _seq = -1;
  final List<_Flight> _flights = [];

  @override
  void initState() {
    super.initState();
    widget.c.addListener(_onData);
  }

  @override
  void dispose() {
    widget.c.removeListener(_onData);
    for (final f in List<_Flight>.from(_flights)) {
      f.ctrl.dispose();
    }
    super.dispose();
  }

  void _onData() {
    // 帧外通知(空闲时刻)时 postFrame 回调不会执行:无帧被调度则先安排一帧
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.idle) {
      WidgetsBinding.instance.ensureVisualUpdate();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final c = widget.c;
      // 在飞的持续校验:时间轴开了(正文本就可见)→ 快速飘完收场
      for (final f in List<_Flight>.from(_flights)) {
        if (f.user.runOpen && !f.ctrl.isCompleted) {
          f.ctrl.animateTo(
            1,
            duration: const Duration(milliseconds: 300),
            curve: T.curve,
          );
        }
      }
      if (c.replyFlashSeq == _seq) return;
      _seq = c.replyFlashSeq;
      final u = c.replyFlashUser;
      final t = c.replyFlashTurn;
      if (u == null || t == null) return;
      if (u.runOpen) return; // 时间轴开着,正文本就可见
      if (t.text.trim().isEmpty || t.tools.isEmpty) return; // 只播报旁白
      if (_flights.any((f) => identical(f.turn, t))) return; // 已在飞
      _spawn(u, t);
    });
  }

  void _spawn(UserMsg u, AssistantMsg t) {
    final ctrl = AnimationController(vsync: this, duration: _fly);
    final f = _Flight(ctrl, u, t, _flights.length.clamp(0, _lanes - 1));
    ctrl.addStatusListener((s) {
      if (s == AnimationStatus.completed) _land(f);
    });
    setState(() => _flights.add(f));
    ctrl.forward();
  }

  void _land(_Flight f) {
    if (!mounted) return;
    setState(() => _flights.remove(f));
    f.ctrl.dispose();
  }

  /// 点弹幕:展开该轮时间轴并滚回折叠条,弹幕快速飘完收场
  void _open(_Flight f) {
    if (!f.user.runOpen) widget.c.toggleRun(f.user);
    final top = widget.c.strips[f.user]?.top;
    if (top != null && widget.scroll.hasClients) {
      widget.scroll.animateTo(
        top.clamp(0.0, widget.scroll.position.maxScrollExtent),
        duration: T.durBase,
        curve: T.curve,
      );
    }
    if (!f.ctrl.isCompleted) {
      f.ctrl.animateTo(
        1,
        duration: const Duration(milliseconds: 250),
        curve: T.curve,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_flights.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (ctx, box) => Stack(
        children: [
          for (final f in _flights) _one(f, box.maxHeight),
        ],
      ),
    );
  }

  Widget _one(_Flight f, double vpHeight) {
    return AnimatedBuilder(
      animation: f.ctrl,
      builder: (ctx, _) {
        final v = f.ctrl.value;
        // 上飘:全程线性走 45% 视口高;透明度:8% 内淡入,35% 起淡出,
        // 半程(v=0.5)完全消失——"走到一半消失"
        final dy = -0.45 * vpHeight * v;
        final op = v < 0.08
            ? v / 0.08
            : v < 0.35
                ? 1.0
                : v < 0.5
                    ? 1 - (v - 0.35) / 0.15
                    : 0.0;
        return Positioned(
          left: 16,
          bottom: 12 + f.lane * 84,
          child: Opacity(
            opacity: op.clamp(0.0, 1.0),
            child: Transform.translate(
              offset: Offset(0, dy),
              child: GestureDetector(
                onTap: () => _open(f),
                child: _pill(context, f.turn.text.trim()),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _pill(BuildContext context, String text) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.inverseSurface,
      elevation: 3,
      shadowColor: Colors.black.withValues(alpha: 0.35),
      borderRadius: BorderRadius.circular(T.rInner + 4),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.72,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(11, 8, 12, 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.chat_bubble_outline,
                size: 13,
                color: cs.onInverseSurface.withValues(alpha: 0.65),
              ),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  text,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: T.fsBody,
                    height: 1.35,
                    color: cs.onInverseSurface,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
