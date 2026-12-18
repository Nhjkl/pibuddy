// 输入卡上方的待发送图缩略图横排(可左右滑看、单张可移除)
part of 'input_bar.dart';

/// 待发送图缩略图:66px 方图横排,排在输入卡上方、与卡同缘;右上 ✕ 移除单张。
/// ✕ 的 44×44 热区必须完整落在可命中范围内(RenderBox.hitTest 先查自身 size.contains,
/// 父框外的部分点不中):每项 76×76 = 图 66 + 顶/右各 10 余量(顶/右余量在每项 76 盒内,
/// 外层 Padding 不另加);项间距由每项右侧 10 余量承担,不用 separator
class _PendingImages extends StatelessWidget {
  final ChatController c;
  const _PendingImages(this.c);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 2, 2, 6),
      child: SizedBox(
        height: 76,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: c.pendingImages.length,
          separatorBuilder: (_, _) => const SizedBox.shrink(),
          itemBuilder: (bc, i) {
            final img = c.pendingImages[i];
            return SizedBox(
              width: 76,
              height: 76,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Align(
                    alignment: Alignment.bottomLeft,
                    child: GestureDetector(
                      // 待发送的图也能左右滑看(只含这一组待发送缩略图)
                      onTap: () => showGalleryViewer(
                        bc,
                        index: i,
                        items: [
                          for (final p in List.of(c.pendingImages))
                            GalleryItem(
                              key: p.serverPath,
                              caption: stripUploadPrefix(
                                p.serverPath.split('/').last,
                              ),
                              load: () => p.thumb,
                            ),
                        ],
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(T.rCard),
                        child: Image.memory(
                          img.thumb,
                          width: 66,
                          height: 66,
                          fit: BoxFit.cover,
                          gaplessPlayback: true,
                          // 解码到显示尺寸:原图 2048px 直接解码是内存浪费
                          cacheWidth: (66 * MediaQuery.devicePixelRatioOf(bc))
                              .round(),
                        ),
                      ),
                    ),
                  ),
                  // 44×44 热区贴 76 盒右上角(全在可命中范围);圈 20px 定位在
                  // 缩略图右上角内 (10,10) —— 盒左上 (32,0) + Padding(14,10) → 圈心 (56,20)
                  Positioned(
                    top: 0,
                    right: 0,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => c.removePendingImage(i),
                      child: SizedBox(
                        width: 44,
                        height: 44,
                        child: Padding(
                          padding: const EdgeInsets.only(left: 14, top: 10),
                          child: Container(
                            width: 20,
                            height: 20,
                            decoration: BoxDecoration(
                              color: cs.surfaceContainerHighest,
                              shape: BoxShape.circle,
                              boxShadow: const [
                                BoxShadow(color: T.shadowTight, blurRadius: 6),
                              ],
                            ),
                            child: Icon(
                              Icons.close,
                              size: 12,
                              color: cs.onSurface,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
