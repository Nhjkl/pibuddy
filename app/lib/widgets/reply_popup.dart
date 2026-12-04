import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../chat_controller.dart';
import '../models.dart';
import '../tokens.dart';

/// 折叠条 💬 图标上方的悬浮回复气泡(带尖尖指向图标):
/// 中间轮正文被折叠埋掉 / 用户滚离贴底位置时,落定的正文短暂浮出预览;
/// 点气泡展开该轮时间轴并滚回折叠条;数秒后自动淡出。
/// 不弹的情形:简洁模式(条都没渲染)/ 时间轴已开(内容可见)/
/// 末轮且贴底(答案气泡就在视口里)/ 折叠条不在视口(锚无可指)。
class ReplyPopup extends StatefulWidget {
  final ChatController c;
  final ScrollController scroll;
  /// 贴底状态(ChatScreen 传入):末轮答案在视口里时,末轮的 flash 不弹。
  final bool stick;
  const ReplyPopup(this.c, this.scroll, {super.key, this.stick = true});

  @override
  State<ReplyPopup> createState() => _ReplyPopupState();
}

class _ReplyPopupState extends State<ReplyPopup> {
  static const _hold = Duration(seconds: 5);
  static const _fade = Duration(milliseconds: 180);

  OverlayEntry? _entry;
  UserMsg? _user;
  AssistantMsg? _turn;
  int _seq = -1;
  Timer? _timer;
  final ValueNotifier<bool> _shown = ValueNotifier(false);

  @override
  void initState() {
    super.initState();
    widget.c.addListener(_check);
    widget.scroll.addListener(_check);
  }

  @override
  void didUpdateWidget(covariant ReplyPopup old) {
    super.didUpdateWidget(old);
    if (old.stick != widget.stick) _check();
  }

  @override
  void dispose() {
    widget.c.removeListener(_check);
    widget.scroll.removeListener(_check);
    _timer?.cancel();
    _entry?.remove();
    _shown.dispose();
    super.dispose();
  }

  /// 全部渲染走 OverlayEntry,本体不占位
  @override
  Widget build(BuildContext context) => const SizedBox.shrink();

  void _check() {
    // 帧外通知(空闲时刻)时 postFrame 回调不会执行:若无帧被调度则先安排一帧
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.idle) {
      WidgetsBinding.instance.ensureVisualUpdate();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final c = widget.c;
      if (c.replyFlashSeq == _seq) {
        // 已展示时持续校验:时间轴开了 / 条滚出视口 / 被懒加载卸载 → 收
        if (_entry != null &&
            (_user?.runOpen == true || !_anchorVisible(_user))) {
          _fadeOut();
        }
        return;
      }
      _seq = c.replyFlashSeq;
      final u = c.replyFlashUser;
      final t = c.replyFlashTurn;
      if (u == null || t == null) return;
      if (c.settings.compact || u.runOpen) return; // 内容可见或条不存在
      // 末轮且贴底:答案气泡正在视口里,不重复弹
      if (widget.stick &&
          c.items.isNotEmpty &&
          identical(c.items.last, t)) {
        return;
      }
      if (!_anchorVisible(u)) return;
      _show(u, t);
    });
  }

  /// 折叠条是否在视口内(用缓存的列表坐标,同 CollapseRunsPill 判定;
  /// 且条不能贴视口顶,否则气泡向上放不下)
  bool _anchorVisible(UserMsg? u) {
    if (u == null || !widget.scroll.hasClients) return false;
    final a = widget.c.strips[u];
    final top = a?.top;
    if (top == null) return false;
    final px = widget.scroll.position.pixels;
    final vp = widget.scroll.position.viewportDimension;
    if (px >= top + a!.height || top < px) return false; // 滚过/未滚到
    final vpBox = widget.scroll.position.context.storageContext
        .findRenderObject() as RenderBox?;
    if (vpBox == null || !vpBox.attached) return false;
    final inView = top - px; // 条顶在视口内的 y
    return inView > 120; // 气泡约百来高,再往上顶不进屏幕
  }

  void _show(UserMsg u, AssistantMsg t) {
    _timer?.cancel();
    final same = identical(u, _user) && identical(t, _turn);
    _user = u;
    _turn = t;
    if (_entry == null) {
      _entry = OverlayEntry(builder: (_) => _buildEntry());
      Overlay.of(context, rootOverlay: true).insert(_entry!);
    } else if (!same) {
      _entry!.markNeedsBuild(); // 换内容重排(同轮 → 只续时)
    }
    _shown.value = true;
    _timer = Timer(_hold, _fadeOut);
  }

  void _fadeOut() {
    if (_entry == null) return;
    _timer?.cancel();
    _shown.value = false; // 动画结束回调里 _hideNow
    _timer = Timer(_fade, _hideNow);
  }

  void _hideNow() {
    _entry?.remove();
    _entry = null;
    _user = null;
    _turn = null;
  }

  /// 点气泡:展开该轮时间轴并滚回折叠条(折叠不改变条的列表坐标,top 仍有效)
  void _openTimeline() {
    final u = _user;
    _fadeOut();
    if (u == null) return;
    if (!u.runOpen) widget.c.toggleRun(u);
    final top = widget.c.strips[u]?.top;
    if (top != null && widget.scroll.hasClients) {
      widget.scroll.animateTo(
        top.clamp(0.0, widget.scroll.position.maxScrollExtent),
        duration: T.durBase,
        curve: T.curve,
      );
    }
  }

  Widget _buildEntry() {
    final u = _user!;
    final anchor = widget.c.strips[u];
    // 尖尖固定在泡左 16px,让泡水平挪到正对 💬 图标中心
    var dx = 0.0;
    final ictx = anchor?.replyIconKey.currentContext;
    if (ictx != null) {
      final ib = ictx.findRenderObject() as RenderBox?;
      if (ib != null && ib.hasSize) dx = ib.size.width / 2 - 16;
    }
    final text = _turn?.text.trim() ?? '';
    return Stack(
      children: [
        // 不挡列表滚动(translucent),点空白处即收
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: _fadeOut,
          ),
        ),
        CompositedTransformFollower(
          link: anchor?.replyLink ?? LayerLink(),
          targetAnchor: Alignment.topLeft,
          followerAnchor: Alignment.bottomLeft,
          offset: Offset(dx, -8),
          child: AnimatedBuilder(
            animation: _shown,
            builder: (_, __) => AnimatedScale(
              scale: _shown.value ? 1 : 0.92,
              duration: _fade,
              curve: T.curve,
              alignment: Alignment.bottomLeft,
              child: AnimatedOpacity(
                opacity: _shown.value ? 1 : 0,
                duration: _fade,
                onEnd: () {
                  if (!_shown.value) _hideNow();
                },
                child: GestureDetector(
                  onTap: _openTimeline,
                  child: _bubble(context, text),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _bubble(BuildContext context, String text) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Material(
          color: cs.surfaceContainerHighest,
          elevation: 4,
          shadowColor: Colors.black.withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(T.rInner + 4),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.of(context).size.width - 48,
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
              child: Text(
                text,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: T.fsBody,
                  height: 1.4,
                  color: cs.onSurface,
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(left: 10),
          child: CustomPaint(
            size: const Size(12, 6),
            painter: _TailPainter(cs.surfaceContainerHighest),
          ),
        ),
      ],
    );
  }
}

/// 尖尖:指向 💬 图标的下三角
class _TailPainter extends CustomPainter {
  final Color color;
  _TailPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final p = Path()
      ..moveTo(0, 0)
      ..lineTo(size.width, 0)
      ..lineTo(size.width * 0.55, size.height)
      ..close();
    canvas.drawPath(p, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _TailPainter old) => old.color != color;
}
