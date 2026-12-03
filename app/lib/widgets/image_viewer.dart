import 'package:flutter/material.dart';

/// 黑底全屏看图:捏合缩放/双指平移,点遮罩或右上角关闭
void showImageViewer(BuildContext context, Widget image) {
  showDialog(
    context: context,
    barrierColor: Colors.black87,
    builder: (_) => _ImageViewer(image: image),
  );
}

class _ImageViewer extends StatelessWidget {
  final Widget image;
  const _ImageViewer({required this.image});

  @override
  Widget build(BuildContext context) {
    return Dialog(
      insetPadding: EdgeInsets.zero,
      backgroundColor: Colors.transparent,
      child: Stack(
        children: [
          InteractiveViewer(
            maxScale: 6,
            minScale: 0.5,
            child: Center(
              child: SizedBox(
                width: double.infinity,
                height: double.infinity,
                child: image,
              ),
            ),
          ),
          Positioned(
            top: 40,
            right: 16,
            child: IconButton.filledTonal(
              style: IconButton.styleFrom(backgroundColor: Colors.black54),
              icon: const Icon(Icons.close, color: Colors.white),
              onPressed: () => Navigator.pop(context),
            ),
          ),
        ],
      ),
    );
  }
}
