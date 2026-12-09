// 运行结束后按 ## 步骤折叠的日志段,嵌在运行卡里。
part of 'script_button.dart';

/// 结束后的日志:按 ## 步骤折叠成段(服务端每行带步骤下标 k),默认只展开最后一段;
/// 行没有步骤标记(k 全 -1)时退化为单段「输出」。初始滚到底部。
class _StepLogs extends StatefulWidget {
  final ScriptRun r;
  const _StepLogs({required this.r});
  @override
  State<_StepLogs> createState() => _StepLogsState();
}

class _StepLogsState extends State<_StepLogs> {
  final _ctl = ScrollController();
  // initState 里一次算死分组与默认展开:若在 build 里 if(_expanded.isEmpty) 兜底,会把用户收起的最后一段又弹回
  late final List<int> _order;
  late final Map<int, List<RunLine>> _groups;
  late final Set<int> _expanded;

  @override
  void initState() {
    super.initState();
    _order = <int>[];
    _groups = <int, List<RunLine>>{};
    for (final l in widget.r.lines) {
      if (!_groups.containsKey(l.k)) {
        _groups[l.k] = [];
        _order.add(l.k);
      }
      _groups[l.k]!.add(l);
    }
    _expanded = _order.isEmpty ? <int>{} : {_order.last};
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_ctl.hasClients) _ctl.jumpTo(_ctl.position.maxScrollExtent);
    });
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  TextStyle _lineStyle(RunLine l) {
    final p = context.palette;
    return TextStyle(
      fontSize: T.fsMicro,
      height: 1.35,
      fontFamily: 'monospace',
      color: l.s == 'err' ? p.danger : p.tool,
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final r = widget.r;
    if (r.lines.isEmpty) {
      return Center(
        child: Text(
          '无输出',
          style: TextStyle(fontSize: T.fsMicro, color: p.thinking),
        ),
      );
    }
    // builder 化 + 纯 Text:结束态日志可达 MAX_LINES=2000 行,一次性建全部 SelectableText 低端机明显卡;
    // 复制诉求由「复制尾部 50 行」动作承担
    return ListView.builder(
      controller: _ctl,
      itemCount: _order.length,
      itemBuilder: (context, i) {
        final k = _order[i];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              onTap: () => setState(() {
                _expanded.contains(k) ? _expanded.remove(k) : _expanded.add(k);
              }),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    Icon(
                      _expanded.contains(k)
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      size: 14,
                      color: p.thinking,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        k >= 0 && k < r.steps.length ? r.steps[k] : '输出',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: T.fsMicro,
                          fontWeight: FontWeight.w600,
                          color: p.thinking,
                        ),
                      ),
                    ),
                    Text(
                      '${_groups[k]!.length} 行',
                      style: TextStyle(
                        fontSize: T.fsMicroDecor,
                        color: p.thinking,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (_expanded.contains(k))
              for (final l in _groups[k]!) Text(l.line, style: _lineStyle(l)),
          ],
        );
      },
    );
  }
}
