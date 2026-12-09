// 决策卡的纯渲染段:标题行 / 背景说明 / 计时条 / 选项行 / 自定义输入与入口。
// 只收值与回调;倒计时 Ticker、兜底 Timer、防双击与转手动都留在 ask_card.dart 的 _AskCardBodyState。
part of 'ask_card.dart';

/// 标题行:问号图标(品牌色)+ 问题本体 + 取消✕(热区≥40,无二次确认)
class _AskHeader extends StatelessWidget {
  final String title;
  final VoidCallback onCancel;
  const _AskHeader({required this.title, required this.onCancel});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(Icons.call_split, size: 16, color: p.accent),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            title,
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
            onPressed: onCancel,
          ),
        ),
      ],
    );
  }
}

/// 背景说明(hint):解释语境,不是第二个问题
class _AskHint extends StatelessWidget {
  final String message;
  const _AskHint(this.message);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 2, 0, 0),
      child: Text(
        message,
        style: TextStyle(
          fontSize: T.fsLabel,
          height: 1.45,
          color: cs.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// 计时条:圆环+秒数 "N 秒后按推荐继续 · 点一下改手动";
/// 转手动后同一位置换成 "已改为手动,等你选择"(布局不跳);到点换 "已按推荐继续"
class _AskCaption extends StatelessWidget {
  final ValueNotifier<double> left; // 剩余 ms(State 的表,ticker 驱动)
  final double total; // 总时长 ms
  final bool manual; // 已转手动:停表,等用户
  final bool expired; // 表走完:等服务端 ui_resolve 收卡
  const _AskCaption({
    required this.left,
    required this.total,
    required this.manual,
    required this.expired,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final accent = cs.primary;
    return Padding(
      padding: const EdgeInsets.only(top: 8, left: 1, bottom: 2),
      child: Semantics(
        container: true,
        button: !manual && !expired,
        label: manual
            ? '已改为手动选择'
            : expired
            ? '已按推荐继续'
            : '倒计时,点按改为手动选择',
        child: AnimatedBuilder(
          animation: left,
          builder: (context, _) {
            final sec = (left.value / 1000).ceil().clamp(0, 99);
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
                if (expired)
                  Icon(Icons.check_circle_outline, size: 14, color: accent)
                else if (manual)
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
                        progress: left.value / total,
                        color: accent,
                        track: p.hairline,
                      ),
                    ),
                  ),
                const SizedBox(width: 6),
                if (manual)
                  Text('已改为手动，等你选择', style: muted)
                else if (expired)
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

/// 选项整行:文字换行不省略;推荐项品牌色描边+淡底+「推荐」标;到点闪选中态(实底)
class _AskOption extends StatelessWidget {
  final String label;
  final bool recommended;
  final bool flash; // 到点:推荐项闪选中态
  final bool first; // 首项与上方内容的间距比项间距大
  final VoidCallback onTap;
  const _AskOption({
    required this.label,
    required this.recommended,
    required this.flash,
    required this.first,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final r = BorderRadius.circular(T.rCard);
    final fill = flash
        ? cs.primary
        : recommended
        ? cs.primary.withValues(
            alpha: cs.brightness == Brightness.dark ? 0.09 : 0.07,
          )
        : p.fillSubtle;
    final border = flash
        ? cs.primary
        : recommended
        ? cs.primary.withValues(alpha: 0.55)
        : p.hairline;
    return Padding(
      padding: EdgeInsets.only(top: first ? 10 : 6),
      child: InkWell(
        borderRadius: r,
        onTap: onTap,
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
                    fontWeight: recommended ? FontWeight.w600 : FontWeight.w500,
                    color: flash ? cs.onPrimary : cs.onSurface,
                  ),
                ),
              ),
              if (recommended) ...[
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

/// 展开的自定义输入行:1-1000 字符;空白禁发送(按钮禁用态,防双击由 State 的 _sending 兜底)
class _AskCustomInput extends StatelessWidget {
  final TextEditingController controller;
  final FocusNode focus;
  final bool canSend;
  final VoidCallback onChanged;
  final VoidCallback onSend;
  const _AskCustomInput({
    super.key,
    required this.controller,
    required this.focus,
    required this.canSend,
    required this.onChanged,
    required this.onSend,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: TextField(
              controller: controller,
              focusNode: focus,
              minLines: 1,
              maxLines: 4,
              maxLength: 1000,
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
                  color: cs.onSurfaceVariant.withValues(alpha: 0.6),
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                filled: true,
                fillColor: p.fillSubtle,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(T.rCard),
                  borderSide: BorderSide.none,
                ),
              ),
              onChanged: (_) => onChanged(),
              onSubmitted: canSend ? (_) => onSend() : null,
            ),
          ),
          const SizedBox(width: 8),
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
                    : cs.onSurfaceVariant.withValues(alpha: 0.5),
              ),
              style: IconButton.styleFrom(
                backgroundColor: canSend ? cs.primary : p.fillSubtle,
              ),
              tooltip: '发送自定义回答',
              onPressed: canSend ? onSend : null,
            ),
          ),
        ],
      ),
    );
  }
}

/// 收起的自定义入口胶囊:点击是真交互,由 State 先撤服务端倒计时再展开
class _AskCustomEntry extends StatelessWidget {
  final VoidCallback onTap;
  const _AskCustomEntry({super.key, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.edit_outlined, size: 14, color: cs.onSurfaceVariant),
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
    );
  }
}
