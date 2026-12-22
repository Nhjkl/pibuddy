// _TranscriptViewState 气泡构建:时间轴工具行(行即入口 / 子代理行 / 结果图)
part of 'bubbles.dart';

extension on _TranscriptViewState {
  /// 工具行「行即入口」:点整行开详情底单,行内不再展开命令/结果/缩略图
  /// (docs/plans/tool-row-entry.md)。subagent 工具走 _childRow:点开是详情页
  Widget _tlTool(BuildContext context, ToolItem t, {Widget? tag}) {
    final p = context.palette;
    if (t.children.isNotEmpty) return _childRow(context, t, tag: tag);
    final label = prettyTool(t.name.isNotEmpty ? t.name : t.id);
    // 有任一内容才可点(空壳工具不可点、无箭头)
    final hasDetail =
        t.title.isNotEmpty ||
        t.preview.isNotEmpty ||
        t.result.isNotEmpty ||
        t.imgs > 0;
    // 规模提示只在跑完时算;在跑时转圈,不显行数
    final hint = t.running ? '' : toolResultHint(t);
    return tlToolHead(
      context,
      text: toolHeadText(t, label),
      isError: t.isError,
      trailing: _StatusTrailing(running: t.running, failed: t.isError),
      hint: hint.isEmpty
          ? null
          : Text(
              hint,
              style: TextStyle(
                fontSize: T.fsMicroDecor,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
      // 图片徽标:imgs>0 就显(缩略图只在底单里)
      badge: t.imgs > 0
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.photo_outlined, size: 13, color: p.violet),
                const SizedBox(width: 2),
                Text(
                  '${t.imgs}',
                  style: TextStyle(
                    fontSize: T.fsLabel,
                    fontWeight: FontWeight.w600,
                    color: p.violet,
                  ),
                ),
              ],
            )
          : null,
      // 进详情用 chevron_right(子代理行同款语义);空壳行无箭头
      chevron: hasDetail,
      navigate: hasDetail,
      onTap: hasDetail
          ? () => showToolDetailSheet(
              context,
              tool: t,
              label: label,
              listenable: c,
              imageBuilder: (i) => RemoteImage(
                c.api,
                '${c.sessionId}/${t.id}/$i',
                toolImg: true,
                key: ValueKey('sheet/${t.id}/$i'),
                onTap: () => _openGallery(context, c, _toolImage(c, t, i)),
              ),
            )
          : null,
      tag: tag,
    );
  }

  /// subagent 工具行:图标由时间轴节点(tlNode groups)提供,行内只有标签 + 步数/耗时,点击进详情页(锁定决策:详情不在行内展开)
  Widget _childRow(BuildContext context, ToolItem t, {Widget? tag}) {
    final cs = Theme.of(context).colorScheme;
    final runs = t.children;
    // preparing(占位/预备帧)也算运行中:转圈不停,盲窗里行不塌成静态
    final running = runs.any(
      (r) => r.status == 'running' || r.status == 'preparing',
    );
    final failed = runs.any(
      (r) => r.status == 'failed' || r.status == 'aborted',
    );
    final label = runs.length > 1
        ? '子代理 × ${runs.length}'
        : '子代理 · ${runs.first.agent}';
    final trailing = _StatusTrailing(
      running: running,
      failed: t.isError || failed,
    );
    final steps = runs.fold<int>(0, (acc, r) => acc + r.steps);
    final elapsed = runs.fold<int>(0, (acc, r) => acc + r.elapsedMs);
    final steers = runs.fold<int>(0, (acc, r) => acc + r.steers);
    // 全部还在 preparing:无步数/耗时可言,显示「准备中」
    final preparing = runs.every((r) => r.status == 'preparing');
    return InkWell(
      borderRadius: BorderRadius.circular(T.rTiny),
      onTap: () => _openChildDetail(t),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: T.fsLabel,
                  height: 1.3,
                  fontWeight: FontWeight.w500,
                  color: t.isError ? cs.error : cs.onSurface,
                ),
              ),
            ),
            Text(
              preparing ? '· 准备中' : '· $steps 步 · ${fmtDur(elapsed)}',
              style: TextStyle(
                fontSize: T.fsMicro,
                height: 1.2,
                color: cs.onSurfaceVariant,
                fontFeatures: T.tabular,
              ),
            ),
            if (steers > 0)
              Text(
                ' · 插话 $steers',
                style: TextStyle(
                  fontSize: T.fsMicro,
                  height: 1.2,
                  color: cs.primary,
                  fontFeatures: T.tabular,
                ),
              ),
            // 轮次胶囊(筛选模式):在状态图标之前,✓ 与箭头保持在行尾成对
            if (tag != null) ...[const SizedBox(width: 6), tag],
            const SizedBox(width: 6),
            trailing,
            const SizedBox(width: 4),
            Icon(Icons.chevron_right, size: 15, color: cs.onSurfaceVariant),
          ],
        ),
      ),
    );
  }

  void _openChildDetail(ToolItem t) {
    if (!LayerGuard.begin('child')) return;
    Navigator.of(context)
        .push(
          MaterialPageRoute(
            builder: (_) => ChildDetailPage(c: c, tool: t),
          ),
        )
        .whenComplete(() => LayerGuard.end('child'));
  }
}
