// 「管理」底部面板:本项目按钮按 @group 分组排成双列卡,点卡出操作菜单(带参数跑/改/删/最近一次)。
part of 'script_button.dart';

class _ManageSheet extends StatefulWidget {
  final ChatController c;

  /// 打开管理页时的页面 context:二级菜单必须挂在页面上——
  /// 弹层自己的 context 随 pop 卸载,二级菜单里读 MediaQuery 直接崩
  /// (「带参数运行」「最近一次运行」曾因此必崩,review 2026-12-08 #1)
  final BuildContext pageContext;
  const _ManageSheet({required this.c, required this.pageContext});
  @override
  State<_ManageSheet> createState() => _ManageSheetState();
}

class _ManageSheetState extends State<_ManageSheet> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final sc = widget.c.scripts;
    final all = sc.scripts;
    final q = _q.trim().toLowerCase();
    final list = q.isEmpty
        ? all
        : all
              .where(
                (s) => '${s.title} ${s.desc} ${s.group} ${s.file}'
                    .toLowerCase()
                    .contains(q),
              )
              .toList();
    // 分组:按 @group 首次出现顺序,未分组的归「其它」;整体只有一组时省组头
    final order = <String>[];
    final byGroup = <String, List<PbScript>>{};
    for (final s in list) {
      final g = s.group.isEmpty ? '其它' : s.group;
      if (!byGroup.containsKey(g)) {
        byGroup[g] = [];
        order.add(g);
      }
      byGroup[g]!.add(s);
    }
    final showHeaders =
        order.length > 1 || (order.length == 1 && order.first != '其它');
    // 双列卡宽:屏宽 - 左右 16×2 - 列间 8
    final cardW = (MediaQuery.sizeOf(context).width - 32 - 8) / 2;
    return SafeArea(
      child: ConstrainedBox(
        // 按钮多时限高滚动,防 Column 溢出
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.72,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '管理按钮',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                        Text(
                          all.isEmpty
                              ? '还没有任何按钮'
                              : '${all.length} 个 · 改 / 删交给 AI',
                          style: TextStyle(
                            fontSize: T.fsMicro,
                            color: p.thinking,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (all.isNotEmpty)
                    IconButton(
                      tooltip: '重新扫描',
                      icon: const Icon(Icons.refresh_rounded, size: 20),
                      onPressed: () => sc.refresh(
                        widget.c.api,
                        widget.c.cwdPath,
                        force: true,
                      ),
                    ),
                ],
              ),
            ),
            if (all.length >= 8)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                child: TextField(
                  onChanged: (v) => setState(() => _q = v),
                  style: const TextStyle(fontSize: T.fsBody),
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: const Icon(Icons.search_rounded, size: 18),
                    hintText: '搜索按钮…',
                    hintStyle: TextStyle(
                      fontSize: T.fsMicro,
                      color: p.thinking,
                    ),
                    filled: true,
                    fillColor: p.codeBg,
                    contentPadding: const EdgeInsets.symmetric(vertical: 10),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(T.rInner),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
            if (all.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
                child: Column(
                  children: [
                    Icon(Icons.widgets_outlined, size: 32, color: p.thinking),
                    const SizedBox(height: 8),
                    Text(
                      '本项目还没有快捷按钮',
                      style: const TextStyle(fontSize: T.fsBody),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.tonalIcon(
                      onPressed: sc.generatePrompt.isEmpty
                          ? null
                          : () {
                              Navigator.pop(context);
                              widget.c.input.text = sc.generatePrompt;
                              widget.c.send();
                            },
                      icon: const Icon(Icons.auto_awesome_rounded, size: 16),
                      label: const Text('让 AI 按规范生成'),
                    ),
                  ],
                ),
              )
            else
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.only(bottom: 8),
                  children: [
                    for (final g in order) ...[
                      if (showHeaders)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
                          child: Text(
                            g,
                            style: TextStyle(
                              fontSize: T.fsMicro,
                              fontWeight: FontWeight.w700,
                              color: p.thinking,
                            ),
                          ),
                        ),
                      // 双列卡片:一屏看得下更多按钮(原型拍板 b);组头下方空 4 再排
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final s in byGroup[g]!) _card(s, cardW),
                          ],
                        ),
                      ),
                    ],
                    if (list.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          '没有匹配「$_q」的按钮',
                          style: TextStyle(
                            fontSize: T.fsMicro,
                            color: p.thinking,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 双列管理卡(原型 manage-sheet b):类型图标+标题 / 标签行 / 底部状态+行内快捷钮。
  /// 点卡体进操作菜单(带参数跑、改、删、最近一次、复制路径),行内钮直达高频动作。
  Widget _card(PbScript s, double w) {
    final p = context.palette;
    final sc = widget.c.scripts;
    final running = sc.runningOf(s);
    final last = sc.lastRunOf(s);
    final iconColor = s.isOpen ? p.tool : (s.isSend ? p.thinking : p.accent);
    void closeThen(void Function(BuildContext page) go) {
      Navigator.pop(context);
      final page = widget.pageContext; // 二级页挂页面 context,弹层即将卸载
      if (!page.mounted) return;
      go(page);
    }

    Widget act(IconData i, String sem, Color c, VoidCallback on) => Semantics(
      button: true,
      label: sem,
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: on,
        child: SizedBox(
          width: 30,
          height: 30,
          child: Icon(i, size: 15, color: c),
        ),
      ),
    );

    return SizedBox(
      width: w,
      child: Material(
        color: p.fillSubtle,
        borderRadius: BorderRadius.circular(T.rCard),
        child: InkWell(
          borderRadius: BorderRadius.circular(T.rCard),
          onTap: () => closeThen((page) => showScriptMenu(page, widget.c, s)),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(_iconFor(s), size: 16, color: iconColor),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        s.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: T.fsLabel,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(spacing: 4, runSpacing: 4, children: _tags(s)),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(child: _status(running, last)),
                    act(
                      Icons.play_arrow_rounded,
                      '运行 ${s.title}',
                      iconColor,
                      () => closeThen((page) => tapScript(page, widget.c, s)),
                    ),
                    act(
                      Icons.edit_outlined,
                      '修改按钮 ${s.title}',
                      p.tool,
                      () => closeThen(
                        (_) => _prefill(
                          widget.c,
                          '请修改项目快捷按钮「${s.title}」(脚本 ${s.file}):',
                        ),
                      ),
                    ),
                    act(
                      Icons.delete_outline_rounded,
                      '删除按钮 ${s.title}',
                      p.danger,
                      () => closeThen(
                        (_) => _prefill(
                          widget.c,
                          '请删除项目快捷按钮「${s.title}」及脚本文件 ${s.file}。',
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 标签行:类型 / 需确认(信息性,用 fsMicro 警示色)/ 参数数 / 产物数
  List<Widget> _tags(PbScript s) {
    final p = context.palette;
    Widget tag(String t, {Color? c, Color? bc, bool info = false}) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: bc ?? p.hairline),
      ),
      child: Text(
        t,
        style: TextStyle(
          fontSize: info ? T.fsMicro : T.fsMicroDecor,
          color: c ?? p.microInk,
        ),
      ),
    );
    return [
      tag(
        s.isRun
            ? '运行'
            : s.isSend
            ? '发送'
            : '打开',
      ),
      if (s.confirm.isNotEmpty)
        tag('需确认', c: p.warn, bc: p.warn.withValues(alpha: .4), info: true),
      if (s.params.isNotEmpty) tag('${s.params.length} 参数'),
      if (s.outputs.isNotEmpty) tag('产物 ${s.outputs.length}'),
    ];
  }

  /// 卡底状态:运行中小圆点(拍板:不描边不耗时)/ 上次结果+相对时间 / —
  Widget _status(ScriptRun? running, ScriptRun? last) {
    final p = context.palette;
    if (running != null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: p.accent, shape: BoxShape.circle),
          ),
          const SizedBox(width: 5),
          Text(
            '运行中',
            style: TextStyle(fontSize: T.fsMicro, color: p.accent),
          ),
        ],
      );
    }
    if (last != null) {
      final ok = last.ok;
      final icon = ok
          ? Icons.check_rounded
          : last.state == 'aborted'
          ? Icons.stop_circle_outlined
          : Icons.error_outline_rounded;
      final c = ok
          ? p.success
          : (last.state == 'aborted' ? p.thinking : p.danger);
      final t = last.endedAt > 0 ? last.endedAt : last.startedAt;
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: c),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              _ago(t, widget.c.serverSkewMs),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: T.fsMicro, color: c),
            ),
          ),
        ],
      );
    }
    return Text(
      '—',
      style: TextStyle(fontSize: T.fsMicro, color: p.microInk),
    );
  }
}
