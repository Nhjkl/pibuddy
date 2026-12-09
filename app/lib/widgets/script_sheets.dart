// 四个底部面板(管理 / 参数表单 / 产物历史 / 运行卡,各在自己的 script_*_sheet.dart)共用的 helper。
part of 'script_button.dart';

String _fmtSize(int n) => n >= 1048576
    ? '${(n / 1048576).toStringAsFixed(1)}M'
    : n >= 1024
    ? '${(n / 1024).toStringAsFixed(0)}K'
    : '${n}B';

/// 相对时间;服务端毫秒时间戳,加钟差再算(与浮条/管理页同源)
String _ago(int serverMs, int skewMs) {
  final d = DateTime.now().millisecondsSinceEpoch + skewMs - serverMs;
  if (d < 60e3) {
    return '刚刚';
  }
  if (d < 3600e3) {
    return '${(d / 60e3).floor()} 分钟前';
  }
  if (d < 86400e3) {
    return '${(d / 3600e3).floor()} 小时前';
  }
  return '${(d / 86400e3).floor()} 天前';
}

/// 产物下载:白名单路由 + token,交给系统浏览器(runtime 卡/产物面板两处共用)
Future<void> _downloadOutput(
  BuildContext context,
  Api? api,
  String cwd,
  RunOutput o,
) async {
  if (api == null) return;
  final u = api.uri('/api/scripts/file', {
    'cwd': cwd,
    'path': o.path,
    'token': api.s.token,
  });
  await launchUrl(u, mode: LaunchMode.externalApplication);
}
