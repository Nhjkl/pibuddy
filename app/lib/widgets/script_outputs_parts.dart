// 「产物下载」面板的纯渲染段:历次运行的产物清单。
// 拉取 future 与加载/失败/空三态的判定(FutureBuilder)留在 script_outputs_sheet.dart 的 _OutputsSheetState;这里只收记录与回调。
part of 'script_button.dart';

/// 产物清单:每次运行一行标题(名称 + 时间·状态),下面挂该次的产物;
/// 文件还在的带下载图标可点,已不在的置灰
class _OutputList extends StatelessWidget {
  final List<OutputRec> recs;
  final int skew; // 本机与服务端钟差:startedAt 是服务端时间戳
  final void Function(OutputRec rec, RunOutput o) onDownload;
  const _OutputList({
    required this.recs,
    required this.skew,
    required this.onDownload,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ListView(
      shrinkWrap: true,
      children: [
        for (final rec in recs) ...[
          Padding(
            padding: const EdgeInsets.only(top: T.sp2, bottom: T.sp1),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    rec.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: T.fsLabel,
                    ),
                  ),
                ),
                Text(
                  '${agoMs(rec.startedAt, skew)} · ${_recStateLabel(rec.state)}',
                  style: TextStyle(color: p.thinking, fontSize: T.fsMicro),
                ),
              ],
            ),
          ),
          for (final o in rec.outputs)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                Icons.insert_drive_file_outlined,
                size: 20,
                color: o.fresh ? p.success : p.thinking,
              ),
              title: Text(
                '${o.name} · ${fmtBytes(o.size)}',
                style: const TextStyle(fontSize: T.fsLabel),
              ),
              subtitle: o.rel.contains('/')
                  ? Text(
                      o.rel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: T.fsMicro,
                        fontFamily: 'monospace',
                      ),
                    )
                  : null,
              trailing: o.exists
                  ? Icon(Icons.download_rounded, size: 20, color: p.accent)
                  : Text(
                      '已不在',
                      style: TextStyle(color: p.thinking, fontSize: T.fsMicro),
                    ),
              onTap: o.exists ? () => onDownload(rec, o) : null,
            ),
        ],
      ],
    );
  }
}
