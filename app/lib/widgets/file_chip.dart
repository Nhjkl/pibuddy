import 'package:flutter/material.dart' show IconData, Icons;
import 'package:url_launcher/url_launcher.dart';


/// 文件扩展名 → 类型图标(待发送 chip / 气泡文件卡片 / 附件弹层共用)
IconData fileIcon(String ext) => switch (ext) {
  'pdf' => Icons.picture_as_pdf_outlined,
  'doc' || 'docx' || 'odt' || 'rtf' => Icons.description_outlined,
  'xls' || 'xlsx' || 'csv' || 'ods' => Icons.table_chart_outlined,
  'ppt' || 'pptx' || 'odp' => Icons.slideshow_outlined,
  'zip' ||
  'rar' ||
  '7z' ||
  'tar' ||
  'gz' ||
  'tgz' ||
  'bz2' ||
  'xz' => Icons.folder_zip_outlined,
  'mp3' ||
  'wav' ||
  'ogg' ||
  'm4a' ||
  'flac' ||
  'aac' => Icons.audio_file_outlined,
  'mp4' || 'mov' || 'mkv' || 'avi' || 'webm' => Icons.video_file_outlined,
  'js' ||
  'ts' ||
  'dart' ||
  'py' ||
  'java' ||
  'kt' ||
  'go' ||
  'rs' ||
  'c' ||
  'cpp' ||
  'h' ||
  'sh' ||
  'json' ||
  'yaml' ||
  'yml' ||
  'toml' ||
  'xml' ||
  'html' ||
  'css' => Icons.code,
  'txt' ||
  'md' ||
  'log' ||
  'conf' ||
  'ini' ||
  'env' => Icons.text_snippet_outlined,
  _ => Icons.insert_drive_file_outlined,
};

/// 交给系统处理已上传的附件:web 触发浏览器下载,Android 交给浏览器/系统下载器
/// (非图片类型服务端按 attachment 下发)。走 /api/file?path=&token=,返回是否成功拉起。
Future<bool> launchDownload(
  String serverUrl,
  String token,
  String path,
  String name,
) {
  final base = serverUrl.replaceAll(RegExp(r'/+$'), '');
  final uri = Uri.parse(
    '$base/api/file?path=${Uri.encodeQueryComponent(path)}'
    '&token=${Uri.encodeQueryComponent(token)}'
    '&name=${Uri.encodeQueryComponent(name)}',
  );
  return launchUrl(uri, mode: LaunchMode.platformDefault);
}
