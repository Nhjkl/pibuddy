// 「产物下载」底部面板:按次列出本项目历次运行的产物,可下载。
part of 'script_button.dart';

class _OutputsSheet extends StatefulWidget {
  final ChatController c;
  const _OutputsSheet({required this.c});
  @override
  State<_OutputsSheet> createState() => _OutputsSheetState();
}

class _OutputsSheetState extends State<_OutputsSheet> {
  late final Future<List<OutputRec>> _future;

  @override
  void initState() {
    super.initState();
    final api = widget.c.api;
    final cwd = widget.c.cwdPath;
    _future = api == null
        ? Future.error(StateError('还没连接服务'))
        : fetchOutputs(api, cwd);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final skew = widget.c.serverSkewMs;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(T.sp4, T.sp2, T.sp4, T.sp4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.only(bottom: T.sp2),
              child: Text(
                '产物下载',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            FutureBuilder<List<OutputRec>>(
              future: _future,
              builder: (ctx, snap) {
                if (snap.connectionState != ConnectionState.done) {
                  return const SizedBox(
                    height: 120,
                    child: Center(child: CircularProgressIndicator()),
                  );
                }
                if (snap.hasError) {
                  return SizedBox(
                    height: 120,
                    child: Center(
                      child: Text(
                        '加载失败,下拉重试或稍后再看',
                        style: TextStyle(
                          color: p.thinking,
                          fontSize: T.fsLabel,
                        ),
                      ),
                    ),
                  );
                }
                final recs = snap.data ?? const <OutputRec>[];
                if (recs.isEmpty) {
                  return SizedBox(
                    height: 120,
                    child: Center(
                      child: Text(
                        '还没有产物记录\n跑带 @output 的按钮后会出现在这里',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: p.thinking,
                          fontSize: T.fsLabel,
                        ),
                      ),
                    ),
                  );
                }
                return Flexible(
                  child: _OutputList(
                    recs: recs,
                    skew: skew,
                    onDownload: (rec, o) =>
                        _downloadOutput(context, widget.c.api, rec.cwd, o),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

String _recStateLabel(String s) {
  switch (s) {
    case 'running':
      return '运行中';
    case 'done':
      return '完成';
    case 'failed':
      return '失败';
    case 'aborted':
      return '已停止';
    case 'timeout':
      return '超时';
    default:
      return s;
  }
}
