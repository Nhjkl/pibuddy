// 用户气泡里的文件附件卡片:类型图标 + 文件名,点按下载/打开(唯一使用方 bubbles_user.dart)
part of 'bubbles.dart';

/// 气泡里的文件附件卡片(用户气泡纯色品牌底上用白色透明度派生层次):
/// 类型图标 + 文件名;点按直接下载/打开。
class FileCard extends StatelessWidget {
  final ChatController c;
  final String path;
  const FileCard(this.c, this.path, {super.key});

  /// 服务器落地名 `<id14>-<原名>` → 原名;旧格式(无 `-`)原样返回
  static String displayName(String path) =>
      stripUploadPrefix(path.split('/').last);

  Future<void> _open(BuildContext context) async {
    Haptics.light();
    final api = c.api;
    if (api == null) return;
    final ok = await launchDownload(
      api.serverUrl,
      api.token,
      path,
      displayName(path),
    ).catchError((_) => false);
    if (!ok && context.mounted) {
      toast(context, '无法打开下载链接', error: true, small: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final name = displayName(path);
    final ext = fileExt(name);
    return Tooltip(
      message: name,
      child: Material(
        // 白色半透明底/描边:叠在用户气泡纯色品牌底上派生层次,与主题无关,保留 Colors.white
        color: Colors.white.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(T.rInner),
        child: InkWell(
          borderRadius: BorderRadius.circular(T.rInner),
          onTap: () => _open(context),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(T.rInner),
              border: Border.all(color: Colors.white.withValues(alpha: 0.28)),
            ),
            constraints: const BoxConstraints(maxWidth: 240),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(fileIcon(ext), size: 22, color: T.textOnGradient),
                const SizedBox(width: 10),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: T.fsLabel,
                          fontWeight: FontWeight.w600,
                          height: 1.25,
                          color: T.textOnGradient,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        ext.toUpperCase().isEmpty ? '文件' : ext.toUpperCase(),
                        style: TextStyle(
                          fontSize: T.fsMicroDecor,
                          fontWeight: FontWeight.w500,
                          color: T.textOnGradient.withValues(alpha: 0.75),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
