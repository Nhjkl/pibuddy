part of 'chat_screen.dart';

// ---------------- 空状态的分段部件(由 _EmptyState 依次浮出) ----------------

/// 空状态徽标:柔光晕 + π 圆牌
class _EmptyLogo extends StatelessWidget {
  const _EmptyLogo();

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    return SizedBox(
      width: 200,
      height: 200,
      child: Stack(
        alignment: Alignment.center,
        children: [
          // 徽标背后的柔光晕:替代重阴影,给深色底一点纵深
          Container(
            width: 200,
            height: 200,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                colors: [
                  cs.primary.withValues(alpha: 0.23),
                  cs.primary.withValues(alpha: 0),
                ],
                stops: const [0.25, 1],
              ),
            ),
          ),
          Container(
            width: 76,
            height: 76,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: p.logoGradient,
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.22),
                width: 1,
              ),
              boxShadow: const [
                BoxShadow(
                  color: T.shadow,
                  blurRadius: 20,
                  offset: Offset(0, 8),
                ),
              ],
            ),
            child: Center(
              child: Text(
                'π',
                style: TextStyle(
                  fontSize: 38,
                  height: 1,
                  color: p.onLogo,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 示例提示词 chip:点一下填入输入框并直接发送
class _PromptChips extends StatelessWidget {
  final ValueChanged<String> onTap;
  const _PromptChips({required this.onTap});

  static const _prompts = ['列出当前目录的文件', '用一句话介绍你自己', '帮我看看这个项目是做什么的'];

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      alignment: WrapAlignment.center,
      children: [
        for (final p in _prompts)
          Material(
            color: context.palette.fillSubtle,
            borderRadius: BorderRadius.circular(T.rChip),
            child: InkWell(
              borderRadius: BorderRadius.circular(T.rChip),
              onTap: () => onTap(p),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: Text(
                  p,
                  style: TextStyle(
                    fontSize: T.fsBody,
                    height: 1.2,
                    color: cs.onSurface,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 最近会话:空状态最有价值的快捷入口,一键恢复上次的工作
class _RecentSessions extends StatelessWidget {
  final List<SessionInfo> recent;
  final ValueChanged<SessionInfo> onResume;
  const _RecentSessions({required this.recent, required this.onResume});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 26),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 340),
        child: Column(
          children: [
            Text(
              '继续上次的工作',
              style: TextStyle(fontSize: T.fsMicro, color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 10),
            for (final s in recent)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: _RecentSessionTile(s: s, onTap: () => onResume(s)),
              ),
          ],
        ),
      ),
    );
  }
}

/// 空状态的最近会话条目:低强调卡片,图标 + 会话名 + 相对时间
class _RecentSessionTile extends StatelessWidget {
  final SessionInfo s;
  final VoidCallback onTap;
  const _RecentSessionTile({required this.s, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final r = BorderRadius.circular(T.rInner);
    return Material(
      color: context.palette.fillSubtle,
      shape: RoundedRectangleBorder(
        borderRadius: r,
        side: BorderSide(color: context.palette.hairline),
      ),
      child: InkWell(
        borderRadius: r,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          child: Row(
            children: [
              Icon(Icons.history_rounded, size: 16, color: cs.onSurfaceVariant),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  s.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: T.fsLabel,
                    height: 1.3,
                    color: cs.onSurface,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                relTime(s.modified),
                style: TextStyle(
                  fontSize: T.fsMicro,
                  color: cs.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.chevron_right_rounded,
                size: 16,
                color: cs.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
