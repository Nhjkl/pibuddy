import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../chat_controller.dart';
import '../models.dart';
import '../tokens.dart';

/// 决策卡(ask_user):输入区上方自然长出的单选分岔,不是系统权限弹窗。
/// 层序:决策卡 → 技能联想 → 主输入卡;显隐由 controller.pendingReq 驱动,
/// AnimatedSwitcher(durFast) 按 reqId 换卡做淡入缩放,不闪整卡。
/// 选项=整行竖排(文字换行,永不省略);推荐项高亮 + 「推荐」标。
/// 倒计时由服务端驱动(req.autoDelaySec,到期服务端按推荐项应答),卡上只做视觉与兜底:
/// 卡上任何按下先转手动(撤服务端倒计时)——要更多时间碰一下就行,不用抢;
/// 模型没给倒计时的卡(不可逆/高成本决策)没有计时条,一直等。
/// 自定义=展开输入框(1-1000 字符,空白禁发,返回保留草稿);
/// ✕ 取消无二次确认;普通发送键与决策卡互不干扰(发送≠取消)。
class AskCard extends StatelessWidget {
  final ChatController c;
  const AskCard(this.c, {super.key});

  @override
  Widget build(BuildContext context) {
    final req = c.pendingReq;
    return AnimatedSwitcher(
      duration: T.durFast,
      switchInCurve: T.curve,
      switchOutCurve: T.curve,
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: ScaleTransition(
          scale: Tween(begin: 0.96, end: 1.0).animate(anim),
          child: child,
        ),
      ),
      child: req == null
          // 占位保持宽撑满但零高:卡片出现/消失不顶动输入区布局
          ? const SizedBox(key: ValueKey('noAsk'), width: double.infinity)
          // 以 reqId 为 key:换卡时 State 重建,旧卡草稿不串到新卡
          : _AskCardBody(key: ValueKey('ask-${req.id}'), c: c, req: req),
    );
  }
}

class _AskCardBody extends StatefulWidget {
  final ChatController c;
  final UiRequest req;
  const _AskCardBody({super.key, required this.c, required this.req});

  @override
  State<_AskCardBody> createState() => _AskCardBodyState();
}

class _AskCardBodyState extends State<_AskCardBody>
    with SingleTickerProviderStateMixin {
  final _custom = TextEditingController();
  final _focus = FocusNode();
  bool _customOpen = false;
  bool _sending = false; // 防双击:断网时连点会叠请求(在线时乐观摘卡自然挡住)

  // ---- 倒计时(服务端驱动,这里只做视觉与兜底) ----
  late final bool _auto; // 这张卡有倒计时(服务端 req.autoDelaySec)
  late double _total; // 总时长 ms
  late double _initial; // 起始剩余 ms(快照恢复的卡可能不满格)
  Ticker? _ticker;
  final _left = ValueNotifier<double>(0); // 剩余 ms
  bool _manual = false; // 已转手动(本机或另一端):停表,等用户
  bool _expired = false; // 表走完:推荐项闪选中态,等服务端 ui_resolve 收卡
  Timer? _fallback; // 到点后 ui_resolve 迟迟不来,自己 POST 兜底

  @override
  void initState() {
    super.initState();
    final req = widget.req;
    final sec = req.autoDelaySec;
    _auto = sec != null && req.options.isNotEmpty;
    if (sec != null && _auto) {
      _total = sec * 1000;
      // 现场收到的卡从满格起;快照恢复的按服务端 deadline 折算(两端时钟可能偏差,夹到 [0, total])
      _initial = widget.c.pendingReqLive
          ? _total
          : ((req.deadline ?? 0) - DateTime.now().millisecondsSinceEpoch)
                .clamp(0.0, _total)
                .toDouble();
      _left.value = _initial;
      _manual = widget.c.pendingReqHeld;
      if (!_manual) {
        // 走 ticker 的单调 elapsed 而非墙钟:退后台回来不跳秒;到期以服务端为准,这里只做视觉与兜底
        _ticker = createTicker((elapsed) {
          final left = math.max(0.0, _initial - elapsed.inMilliseconds);
          _left.value = left;
          if (left <= 0) _onExpired();
        })..start();
      }
    }
    widget.c.addListener(_onController);
    _focus.addListener(_onFocus);
  }

  @override
  void dispose() {
    _ticker?.dispose();
    _fallback?.cancel();
    _left.dispose();
    widget.c.removeListener(_onController);
    _focus.removeListener(_onFocus);
    _custom.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// 另一端(或本机)已让服务端撤掉倒计时:一起停表
  void _onController() {
    if (widget.c.pendingReqHeld) _setManual();
  }

  /// 键盘走进自定义输入框(web/外接键盘没有按下事件):视为接管,转手动
  void _onFocus() {
    if (_focus.hasFocus) _setManual();
  }

  void _setManual() {
    if (_manual) return;
    _manual = true;
    _ticker?.stop();
    _ticker?.dispose();
    _ticker = null;
    _fallback?.cancel();
    if (mounted) setState(() {});
  }

  /// 卡上任何按下:有倒计时且还没转手动 → 撤服务端倒计时(一次),再让原控件处理点击/滚动
  void _onPointerDown(PointerDownEvent _) {
    if (!_auto || _manual || _expired || _sending) return;
    _setManual();
    widget.c.manualUi();
  }

  void _onExpired() {
    if (_expired) return;
    _ticker?.stop();
    _ticker?.dispose();
    _ticker = null;
    setState(() => _expired = true);
    // 服务端到期应答的 ui_resolve 一般几百毫秒内到;SSE 丢了就自己 POST(已到期 → 410 静默,乐观摘卡)
    _fallback = Timer(const Duration(milliseconds: 1500), () {
      final v = widget.req.recommendedOption;
      if (mounted && v != null && !_sending) {
        _sending = true;
        widget.c.answerUi(v, auto: true);
      }
    });
  }

  void _answer(String value) {
    if (_sending) return;
    _sending = true;
    _fallback?.cancel();
    widget.c.answerUi(value);
  }

  void _cancel() {
    if (_sending) return;
    _sending = true;
    _fallback?.cancel();
    widget.c.cancelUi();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final req = widget.req;
    final canSend = _custom.text.trim().isNotEmpty;
    return Container(
      margin: const EdgeInsets.only(top: 2, bottom: 8),
      constraints: BoxConstraints(
        // 窄屏防顶出视口:内容超高时卡片内部滚动,选项始终可达
        maxHeight: math.min(MediaQuery.sizeOf(context).height * 0.55, 440),
      ),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: cs.brightness == Brightness.dark
            ? cs.surfaceContainerLow.withValues(alpha: 0.96)
            : cs.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(T.rCard),
        border: Border.all(color: p.hairline),
        boxShadow: p.shadowLift,
      ),
      // Listener 不进手势竞技场:只旁听按下,InkWell/TextField/滚动照常
      child: Listener(
        onPointerDown: _onPointerDown,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 标题行:问号图标(品牌色)+ 问题本体 + 取消✕(热区≥40,无二次确认)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Icon(Icons.call_split, size: 16, color: p.accent),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      req.title,
                      style: TextStyle(
                        fontSize: T.fsBody,
                        height: 1.4,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  SizedBox(
                    width: 40,
                    height: 40,
                    child: IconButton(
                      padding: EdgeInsets.zero,
                      iconSize: 16,
                      tooltip: '取消,不回答(可稍后在对话里补充)',
                      icon: Icon(Icons.close, color: cs.onSurfaceVariant),
                      onPressed: _cancel,
                    ),
                  ),
                ],
              ),
              // 背景说明(hint):解释语境,不是第二个问题
              if (req.message != null && req.message!.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 2, 0, 0),
                  child: Text(
                    req.message!,
                    style: TextStyle(
                      fontSize: T.fsLabel,
                      height: 1.45,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
              // 计时条:只有服务端给了倒计时的卡才有
              if (_auto) _caption(cs, p),
              // 选项:整行竖排,文字换行不省略;推荐项高亮;视觉即热区(≥44)
              for (var i = 0; i < req.options.length; i++) _option(i, cs, p),
              // 自定义回答:收起为入口胶囊,展开为输入行;返回选项时草稿保留(State 不销毁)
              AnimatedSwitcher(
                duration: T.durFast,
                switchInCurve: T.curve,
                switchOutCurve: T.curve,
                transitionBuilder: (child, anim) =>
                    FadeTransition(opacity: anim, child: child),
                child: _customOpen
                    ? Padding(
                        key: const ValueKey('customOpen'),
                        padding: const EdgeInsets.only(top: 10),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _custom,
                                focusNode: _focus,
                                minLines: 1,
                                maxLines: 4,
                                maxLength: 1000,
                                autofocus: true,
                                style: TextStyle(
                                  fontSize: T.fsBody,
                                  height: 1.4,
                                  color: cs.onSurface,
                                ),
                                decoration: InputDecoration(
                                  isDense: true,
                                  counterText: '',
                                  hintText: '输入你自己的答案…',
                                  hintStyle: TextStyle(
                                    fontSize: T.fsBody,
                                    color: cs.onSurfaceVariant.withValues(
                                      alpha: 0.6,
                                    ),
                                  ),
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                  filled: true,
                                  fillColor: p.fillSubtle,
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(
                                      T.rCard,
                                    ),
                                    borderSide: BorderSide.none,
                                  ),
                                ),
                                onChanged: (_) => setState(() {}),
                                onSubmitted: canSend
                                    ? (_) => _answer(_custom.text.trim())
                                    : null,
                              ),
                            ),
                            const SizedBox(width: 8),
                            // 空白禁发送:按钮禁用态;防双击由 _sending 兜底
                            SizedBox(
                              width: 44,
                              height: 44,
                              child: IconButton(
                                padding: EdgeInsets.zero,
                                icon: Icon(
                                  Icons.arrow_upward_rounded,
                                  size: 20,
                                  color: canSend
                                      ? cs.onPrimary
                                      : cs.onSurfaceVariant.withValues(
                                          alpha: 0.5,
                                        ),
                                ),
                                style: IconButton.styleFrom(
                                  backgroundColor: canSend
                                      ? cs.primary
                                      : p.fillSubtle,
                                ),
                                tooltip: '发送自定义回答',
                                onPressed: canSend
                                    ? () => _answer(_custom.text.trim())
                                    : null,
                              ),
                            ),
                          ],
                        ),
                      )
                    : Padding(
                        key: const ValueKey('customClosed'),
                        padding: const EdgeInsets.only(top: 8),
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => setState(() => _customOpen = true),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.edit_outlined,
                                  size: 14,
                                  color: cs.onSurfaceVariant,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  '自定义回答',
                                  style: TextStyle(
                                    fontSize: T.fsLabel,
                                    fontWeight: FontWeight.w600,
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 计时条:圆环+秒数 "N 秒后按推荐继续 · 点一下改手动";
  /// 转手动后同一位置换成 "已改为手动,等你选择"(布局不跳);到点换 "已按推荐继续"
  Widget _caption(ColorScheme cs, Palette p) {
    final accent = cs.primary;
    return Padding(
      padding: const EdgeInsets.only(top: 8, left: 1, bottom: 2),
      child: Semantics(
        container: true,
        button: !_manual && !_expired,
        label: _manual
            ? '已改为手动选择'
            : _expired
            ? '已按推荐继续'
            : '倒计时,点按改为手动选择',
        child: AnimatedBuilder(
          animation: _left,
          builder: (context, _) {
            final sec = (_left.value / 1000).ceil().clamp(0, 99);
            final muted = TextStyle(
              fontSize: T.fsLabel,
              height: 1.3,
              color: cs.onSurfaceVariant,
            );
            final strong = TextStyle(
              fontSize: T.fsLabel,
              height: 1.3,
              color: accent,
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            );
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_expired)
                  Icon(Icons.check_circle_outline, size: 14, color: accent)
                else if (_manual)
                  Icon(
                    Icons.pause_circle_outline,
                    size: 14,
                    color: cs.onSurfaceVariant,
                  )
                else
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CustomPaint(
                      painter: _RingPainter(
                        progress: _left.value / _total,
                        color: accent,
                        track: p.hairline,
                      ),
                    ),
                  ),
                const SizedBox(width: 6),
                if (_manual)
                  Text('已改为手动，等你选择', style: muted)
                else if (_expired)
                  Text('已按推荐继续', style: strong)
                else
                  Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(text: '$sec 秒后按推荐继续', style: strong),
                        const TextSpan(text: ' · 点一下改手动'),
                      ],
                      style: muted,
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// 选项整行:文字换行不省略;推荐项品牌色描边+淡底+「推荐」标;到点闪选中态(实底)
  Widget _option(int i, ColorScheme cs, Palette p) {
    final req = widget.req;
    final label = req.options[i];
    final rec =
        i == req.recommended.clamp(0, math.max(0, req.options.length - 1));
    final flash = rec && _expired;
    final r = BorderRadius.circular(T.rCard);
    final fill = flash
        ? cs.primary
        : rec
        ? cs.primary.withValues(
            alpha: cs.brightness == Brightness.dark ? 0.09 : 0.07,
          )
        : p.fillSubtle;
    final border = flash
        ? cs.primary
        : rec
        ? cs.primary.withValues(alpha: 0.55)
        : p.hairline;
    return Padding(
      padding: EdgeInsets.only(top: i == 0 ? 10 : 6),
      child: InkWell(
        borderRadius: r,
        onTap: () => _answer(label),
        child: AnimatedContainer(
          duration: T.durFast,
          curve: T.curve,
          width: double.infinity,
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          decoration: BoxDecoration(
            color: fill,
            borderRadius: r,
            border: Border.all(color: border),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: T.fsBody,
                    height: 1.35,
                    fontWeight: rec ? FontWeight.w600 : FontWeight.w500,
                    color: flash ? cs.onPrimary : cs.onSurface,
                  ),
                ),
              ),
              if (rec) ...[
                const SizedBox(width: 8),
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(6, 2, 6, 2),
                    decoration: BoxDecoration(
                      color: flash
                          ? cs.onPrimary.withValues(alpha: 0.22)
                          : cs.primary.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '推荐',
                      style: TextStyle(
                        fontSize: T.fsMicro,
                        height: 1.2,
                        fontWeight: FontWeight.w700,
                        color: flash ? cs.onPrimary : cs.primary,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 倒计时圆环:底环 hairline,剩余弧品牌色,顺时针消耗
class _RingPainter extends CustomPainter {
  final double progress; // 剩余比例 0..1
  final Color color;
  final Color track;
  const _RingPainter({
    required this.progress,
    required this.color,
    required this.track,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromCircle(
      center: size.center(Offset.zero),
      radius: size.width / 2 - 1,
    );
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(rect, 0, math.pi * 2, false, stroke..color = track);
    final p = progress.clamp(0.0, 1.0);
    if (p > 0) {
      canvas.drawArc(
        rect,
        -math.pi / 2,
        math.pi * 2 * p,
        false,
        stroke..color = color,
      );
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.progress != progress || old.color != color || old.track != track;
}
