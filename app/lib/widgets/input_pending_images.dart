// 输入卡上方的待发送图缩略图横排(可左右滑看、单张可移除)
part of 'input_bar.dart';

/// 待发送图缩略图:66px 方图横排,排在输入卡上方、与卡同缘;右上 ✕ 移除单张
class _PendingImages extends StatelessWidget {
  final ChatController c;
  const _PendingImages(this.c);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 2, 2, 6),
      child: SizedBox(
        height: 66,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: c.pendingImages.length,
          separatorBuilder: (_, _) => const SizedBox(width: 10),
          itemBuilder: (bc, i) {
            final img = c.pendingImages[i];
            return Stack(
              clipBehavior: Clip.none,
              children: [
                GestureDetector(
                  // 待发送的图也能左右滑看(只含这一组待发送缩略图)
                  onTap: () => showGalleryViewer(
                    bc,
                    index: i,
                    items: [
                      for (final p in List.of(c.pendingImages))
                        GalleryItem(
                          key: p.serverPath,
                          caption: p.serverPath.split('/').last,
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
                // 44×44 热区,视觉圈保持 20px
                Positioned(
                  top: -12,
                  right: -12,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => c.removePendingImage(i),
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: Center(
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
            );
          },
        ),
      ),
    );
  }
}
