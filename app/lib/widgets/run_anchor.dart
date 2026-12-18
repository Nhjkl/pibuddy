import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../chat_controller.dart';
import '../models.dart';
import '../tokens.dart';
import '../util.dart';

/// 折叠条开合/筛选的滚动稳定器:tap 帧内同步量好几何,开合落地后一次 jumpTo
/// 把目标条钉回原视口位置;不做事后 animateTo,页面不抖。
class RunAnchor {
  RunAnchor._();

  /// 收起折叠条:传 [only] 只收那一条(其余展开条保持展开),不传收全部展开条。
  /// 目标条在收起后保持原视口 y;[pos] 由调用方显式给(调用点不在 Scrollable
  /// 子树内时,如收起胶囊),否则从 [context] 向上找。
  static void close(
    BuildContext context,
    ChatController c, {
    UserMsg? only,
    ScrollPosition? pos,
  }) {
    final open = c.scroll.strips.keys.where((u) => u.runOpen).toList();
    // only 不在展开集合里就没有可收的,其余条一律不动
    final closing = only != null
        ? (open.contains(only) ? [only] : <UserMsg>[])
        : open;
    if (closing.isEmpty) return;
    // 目标条:only 即它;否则离视口最近的那条(列表坐标 bottom 最大,
    // top 缺省按 0 兜底)
    UserMsg target = closing.first;
    if (only == null) {
      var best = -double.infinity;
      for (final u in closing) {
        final a = c.scroll.strips[u]!;
        final bottom = (a.top ?? 0.0) + a.height;
        if (bottom > best) {
          best = bottom;
          target = u;
        }
      }
    }
    final anchor = c.scroll.strips[target]!;
    final position = pos ?? Scrollable.maybeOf(context)?.position;
    // 无有效滚动位置或目标条没有缓存坐标:退化为只 toggle
    if (position == null ||
        !position.hasContentDimensions ||
        !position.hasPixels ||
        anchor.top == null) {
      for (final u in closing) {
        c.toggleRun(u);
      }
      return;
    }
    final viewportOffset = anchor.top! - position.pixels;
    double panelH(UserMsg u) => c.scroll.strips[u]?.panelH ?? 0;
    // 目标条上方被收掉的面板高度:目标条的列表坐标上移同样多;
    // 全部被收掉的面板高度:内容缩短,视口上限同减
    final above = closing
        .where((u) => (c.scroll.strips[u]?.top ?? 0.0) < anchor.top!)
        .fold(0.0, (s, u) => s + panelH(u));
    final total = closing.fold(0.0, (s, u) => s + panelH(u));
    for (final u in closing) {
      c.toggleRun(u);
    }
    // 同步一次到位:目标条钉回原视口 y。内容不够填时 clamp 自然落底
    final hi = math.max(position.maxScrollExtent - total, 0.0);
    position.jumpTo((anchor.top! - above - viewportOffset).clamp(0.0, hi));
    // 帧后兜底:面板量高/懒加载估算与真几何有偏差时按真实几何再修一次
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!position.hasPixels) return;
      final box = anchor.key.currentContext?.findRenderObject() as RenderBox?;
      final vp =
          position.context.storageContext.findRenderObject() as RenderBox?;
      if (box == null || !box.attached || !box.hasSize) return;
      if (vp == null || !vp.attached || !vp.hasSize) return;
      final y =
          box.localToGlobal(Offset.zero).dy - vp.localToGlobal(Offset.zero).dy;
      if ((y - viewportOffset).abs() <= 1) return;
      position.jumpTo(
        (position.pixels + y - viewportOffset).clamp(
          0.0,
          position.maxScrollExtent,
        ),
      );
    });
  }

  /// 量一条折叠条当前展开面板的真实高度写回 panelH(没挂上树/没尺寸就不动)。
  /// 筛选切换前靠它取当前高:panelH 只在布局时赋值,用户没滚过就可能是旧值。
  static void measurePanel(ChatController c, UserMsg user) {
    final a = c.scroll.strips[user];
    if (a == null) return;
    final box = a.panelKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) return;
    a.panelH = box.size.height;
  }

  /// 展开时把折叠条滚到视口顶部下方 12px(只在它已落进视口下部 40% 才滚):
  /// tap 帧内只量条的位置,滚动放到帧后做——此刻布局还没更新,贴底时
  /// maxScrollExtent 是旧值,clamp 会把目标夹回 pixels 导致不滚;帧后面板
  /// 已布局,max 与条位都是新的。减少动画时直接跳。
  static void reveal(BuildContext context, ChatController c, UserMsg user) {
    final scrollable = Scrollable.maybeOf(context);
    if (scrollable == null) return;
    final pos = scrollable.position;
    if (!pos.hasContentDimensions || !pos.hasPixels) return;
    final vp = scrollable.context.findRenderObject() as RenderBox?;
    final box =
        c.scroll.strips[user]?.key.currentContext?.findRenderObject()
            as RenderBox?;
    if (vp == null || !vp.attached || !vp.hasSize) return;
    if (box == null || !box.attached || !box.hasSize) return;
    final y =
        box.localToGlobal(Offset.zero).dy - vp.localToGlobal(Offset.zero).dy;
    if (y <= vp.size.height * 0.4) return; // 已在视口上部:不动
    final reduce = reduceMotion(context);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!pos.hasContentDimensions || !pos.hasPixels) return;
      final target = (pos.pixels + y - 12).clamp(0.0, pos.maxScrollExtent);
      if (reduce) {
        pos.jumpTo(target);
      } else {
        pos.animateTo(target, duration: T.durBase, curve: T.curve);
      }
    });
  }
}
