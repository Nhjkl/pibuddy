import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../api.dart';
import 'image_viewer.dart';

/// 从服务端 /api/file 拉取上传的图片并显示;失败时退回显示路径文本
/// (如 48h 后被清理或服务端换了环境)。
class RemoteImage extends StatefulWidget {
  final Api? api;
  final String path;
  const RemoteImage(this.api, this.path, {super.key});

  @override
  State<RemoteImage> createState() => _RemoteImageState();
}

class _RemoteImageState extends State<RemoteImage> {
  Uint8List? _bytes;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final api = widget.api;
    if (api == null) return _fail();
    try {
      final b = await api.getFile(widget.path);
      if (mounted) setState(() => _bytes = b);
    } catch (_) {
      _fail();
    }
  }

  void _fail() {
    if (mounted) setState(() => _failed = true);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (_failed) {
      return SelectableText(widget.path, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant));
    }
    if (_bytes == null) {
      return Container(
        width: 140,
        height: 100,
        decoration: BoxDecoration(color: cs.surfaceContainerHigh.withValues(alpha: 0.4), borderRadius: BorderRadius.circular(10)),
        child: const Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
      );
    }
    return GestureDetector(
      onTap: () => showImageViewer(context, Image.memory(_bytes!, fit: BoxFit.contain)),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 260, maxHeight: 300),
          child: Image.memory(_bytes!, fit: BoxFit.contain),
        ),
      ),
    );
  }
}
