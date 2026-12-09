// 输入卡内路径条下方的已选 skill tag
part of 'input_bar.dart';

/// 已选 skill tag:发送时拼 /skill:name;✕ 只卸技能,参数文本原样保留。
/// 未选时占一个零高的无限宽占位,让切换动画有稳定的落点
class _SkillTag extends StatelessWidget {
  final ChatController c;
  const _SkillTag(this.c);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return AnimatedSwitcher(
      duration: T.durBase,
      switchInCurve: T.curve,
      switchOutCurve: T.curve,
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: ScaleTransition(
          scale: Tween(begin: 0.96, end: 1.0).animate(anim),
          child: child,
        ),
      ),
      child: c.selectedSkill == null
          ? const SizedBox(key: ValueKey('noTag'), width: double.infinity)
          : Padding(
              key: ValueKey('tag-${c.selectedSkill!.name}'),
              padding: const EdgeInsets.only(top: 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: _Chip(
                  icon: Icons.bolt_outlined,
                  iconColor: cs.primary,
                  label: c.selectedSkill!.name,
                  labelColor: cs.onSurface,
                  tooltip: '发送时将展开为完整指令',
                  onTap: () {},
                  dense: true,
                  trailing: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => c.clearSelectedSkill(),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 6,
                      ), // 热区≥26px
                      child: Icon(
                        Icons.close,
                        size: 14,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}
