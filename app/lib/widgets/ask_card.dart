import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../chat_controller.dart';
import '../models.dart';
import '../tokens.dart';

part 'ask_card_parts.dart';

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

  /// 真实交互(点选项/展开输入框/聚焦输入框)才转手动;
  /// 卡上随手一按或滚动不撤倒计时——减少误触导致的倒计时损失
  void _interacted() {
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
    // 服务端到期应答的 ui_resolve 一般几百毫秒内到;SSE 丢了就自己 POST 兑底(已到期 → 410 静默,乐观摘卡)
    _fallback = Timer(const Duration(milliseconds: 1500), () async {
      final v = widget.req.recommendedOption;
      if (mounted && v != null && !_sending) {
        _sending = true;
        final ok = await widget.c.answerUi(v, auto: true);
        if (!ok && mounted) setState(() => _sending = false);
      }
    });
  }

  /// 失败恢复的卡必须重新可点:AnimatedSwitcher 同 reqId 恢复时复用同一个 State,
  /// _sending 停在 true 会吞掉全部重试(断网时必现),所以失败时复位;
  /// 请求在途仍不可重复点(双击防护保留)
  Future<void> _answer(String value) async {
    if (_sending) return;
    _sending = true;
    _fallback?.cancel();
    final ok = await widget.c.answerUi(value);
    if (!ok && mounted) setState(() => _sending = false);
  }

  Future<void> _cancel() async {
    if (_sending) return;
    _sending = true;
    _fallback?.cancel();
    final ok = await widget.c.cancelUi();
    if (!ok && mounted) setState(() => _sending = false);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final req = widget.req;
    final canSend = _custom.text.trim().isNotEmpty;
    // 推荐项下标(越界夹到最后一个选项):高亮 + 到点闪选中态
    final rec = req.recommended.clamp(0, math.max(0, req.options.length - 1));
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
      // 不整卡 Listener 旁听按下——滚动/碰一下标题不撤倒计时,
      // 只有真交互(选项/输入入口/输入框聚焦)才转手动
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _AskHeader(title: req.title, onCancel: _cancel),
            // 背景说明(hint):解释语境,不是第二个问题
            if (req.message != null && req.message!.isNotEmpty)
              _AskHint(req.message!),
            // 计时条:只有服务端给了倒计时的卡才有
            if (_auto)
              _AskCaption(
                left: _left,
                total: _total,
                manual: _manual,
                expired: _expired,
              ),
            // 选项:整行竖排,文字换行不省略;推荐项高亮;视觉即热区(≥44)
            for (var i = 0; i < req.options.length; i++)
              _AskOption(
                label: req.options[i],
                recommended: i == rec,
                flash: _expired && i == rec,
                first: i == 0,
                onTap: () => _answer(req.options[i]),
              ),
            // 自定义回答:收起为入口胶囊,展开为输入行;返回选项时草稿保留(State 不销毁)
            AnimatedSwitcher(
              duration: T.durFast,
              switchInCurve: T.curve,
              switchOutCurve: T.curve,
              transitionBuilder: (child, anim) =>
                  FadeTransition(opacity: anim, child: child),
              child: _customOpen
                  ? _AskCustomInput(
                      key: const ValueKey('customOpen'),
                      controller: _custom,
                      focus: _focus,
                      canSend: canSend,
                      onChanged: () => setState(() {}),
                      onSend: () => _answer(_custom.text.trim()),
                    )
                  : _AskCustomEntry(
                      key: const ValueKey('customClosed'),
                      onTap: () {
                        _interacted();
                        setState(() => _customOpen = true);
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
