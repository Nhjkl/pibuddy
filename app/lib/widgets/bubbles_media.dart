// _TranscriptViewState 气泡构建:时间轴工具行(命令 / 结果 / 结果图)
part of 'bubbles.dart';

extension on _TranscriptViewState {
  /// 工具行:标签只用工具名(bash/read),展开才看完整命令+结果。
  /// subagent 工具走 _childRow:点开是详情页,不展开行内结果
  Widget _tlTool(BuildContext context, ToolItem t) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    if (t.children.isNotEmpty) return _childRow(context, t);
    final label = prettyTool(t.name.isNotEmpty ? t.name : t.id);
    // preview 是完整参数(优先),title 是单行标题;都没有则无命令区
    final cmd = t.preview.isNotEmpty ? t.preview : t.title;
    Widget trailing;
    if (t.running) {
      trailing = const SizedBox(
        width: 14,
        height: 14,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    } else if (t.isError) {
      trailing = Icon(Icons.close, size: 15, color: cs.error);
    } else {
      trailing = Icon(Icons.check, size: 14, color: p.success);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => c.toggleTool(t),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    // 折叠态就带上目标(bash 的命令/读写的路径),不用展开才知道干了什么
                    (t.title.isNotEmpty && t.title != label)
                        ? '$label · ${t.title}'
                        : label,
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
                trailing,
                // 收起态图片徽标:结果图藏在行内,不点开完全看不见(展开后图本身可见,不重复标)
                if (t.imgs > 0 && !t.open) ...[
                  const SizedBox(width: 6),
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
                const SizedBox(width: 4),
                Icon(
                  t.open ? Icons.expand_less : Icons.expand_more,
                  size: 15,
                  color: cs.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
        if (t.open) ...[
          // 工具结果图:缩略图懒加载(64MiB 缓存),点开全屏;字节走 /api/toolimg 不随 messages 传输
          if (t.imgs > 0)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (var i = 0; i < t.imgs; i++)
                    RemoteImage(
                      c.api,
                      '${c.sessionId}/${t.id}/$i',
                      toolImg: true,
                      key: ValueKey('${t.id}/$i'),
                      onTap: () =>
                          _openGallery(context, c, _toolImage(c, t, i)),
                    ),
                ],
              ),
            ),
          // preview 是完整命令/参数(不裁剪),title 只是单行标签;多行脚本也能完整展示
          if (cmd.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: CodeBlockView(
                cmd,
                title: '$label · 命令',
                fontSize: 12,
                inlineLines: 3, // 普通展示省略(3行/200字),全屏看完整命令
                inlineChars: 200,
              ),
            ),
          if (t.result.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: CodeBlockView(
                t.result,
                title: '$label · 结果',
                fontSize: 12,
                inlineLines: 8, // 普通展示省略(8行/500字),全屏看完整结果
                inlineChars: 500,
                color: t.isError ? cs.error : null,
              ),
            ),
        ],
      ],
    );
  }

  /// subagent 工具行:紫罗兰分组图标 + 状态/步数/耗时,点击进详情页(锁定决策:详情不在行内展开)
  Widget _childRow(BuildContext context, ToolItem t) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final runs = t.children;
    final running = runs.any((r) => r.status == 'running');
    final failed = runs.any((r) => r.status == 'failed' || r.status == 'aborted');
    final label = runs.length > 1
        ? '子代理 × ${runs.length}'
        : '子代理 · ${runs.first.agent}';
    Widget trailing;
    if (running) {
      trailing = const SizedBox(
        width: 14,
        height: 14,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    } else if (t.isError || failed) {
      trailing = Icon(Icons.close, size: 15, color: cs.error);
    } else {
      trailing = Icon(Icons.check, size: 14, color: p.success);
    }
    final steps = runs.fold<int>(0, (acc, r) => acc + r.steps);
    final elapsed = runs.fold<int>(0, (acc, r) => acc + r.elapsedMs);
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => _openChildDetail(t),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: [
            Icon(Icons.groups, size: 14, color: p.violet),
            const SizedBox(width: 6),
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
              '· $steps 步 · ${fmtDur(elapsed)}',
              style: TextStyle(
                fontSize: T.fsMicro,
                height: 1.2,
                color: cs.onSurfaceVariant,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(width: 6),
            trailing,
            const SizedBox(width: 4),
            Icon(
              Icons.chevron_right,
              size: 15,
              color: cs.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }

  void _openChildDetail(ToolItem t) {
    if (!LayerGuard.begin('child')) return;
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => ChildDetailPage(c: c, tool: t)))
        .whenComplete(() => LayerGuard.end('child'));
  }
}
