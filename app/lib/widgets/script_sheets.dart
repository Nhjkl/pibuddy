// 四个底部面板(管理 / 参数表单 / 产物历史 / 运行卡,各在自己的 script_*_sheet.dart)共用的 helper。
part of 'script_button.dart';

// 产物大小统一走 util.dart 的 fmtBytes(与上传预览同一口径),不再各写一份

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
