import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../api.dart';
import 'image_viewer.dart';

/// 从服务端 /api/file 拉取上传的图片并显示;失败时退回显示路径文本
/// (如 48h 后被清理或服务端换了环境)。
class RemoteImage extends StatefulWidget {
  final Api? api;

  /// 默认: /api/file 的 path 参数(已上传图片);
  /// toolImg=true: `sessionId`/`toolCallId`/`idx`(工具结果图,按需从会话现抽)
  final String path;
  final bool toolImg;
  const RemoteImage(this.api, this.path, {super.key, this.toolImg = false});

  @override
  State<RemoteImage> createState() => _RemoteImageState();
}

class _RemoteImageState extends State<RemoteImage> {
  Uint8List? _bytes;
  bool _failed = false;

  // path→字节 LRU 缓存:时间轴重渲染/滑屏回归不重新走网络;按字节预算封顶内存(比按张数更稳:大图不撑爆)
  // key 带服务端前缀:切换 server 后同路径不同图,不会误命中旧字节
  static final _cache = <String, Uint8List>{};
  static const _cacheMaxBytes = 64 << 20; // 64 MiB
  static int _bytesTotal = 0;
  static String _key(Api? api, String path) => '${api?.s.serverUrl ?? ''}|$path';

  @override
  void initState() {
    super.initState();
    final key = _key(widget.api, widget.path);
    final hit = _cache.remove(key);
    if (hit != null) {
      _cache[key] = hit; // 重插队尾 = LRU touch
      _bytes = hit;
    } else {
      _load();
    }
  }

  Future<void> _load() async {
    final api = widget.api;
    if (api == null) return _fail();
    try {
      final b = widget.toolImg
          ? await api.getToolImgSpec(widget.path)
          : await api.getFile(widget.path);
      if (!mounted) return;
      final key = _key(api, widget.path);
      _cache.remove(key);
      _cache[key] = b;
      _bytesTotal += b.length;
      while (_bytesTotal > _cacheMaxBytes && _cache.isNotEmpty) {
        final k = _cache.keys.first;
        _bytesTotal -= _cache.remove(k)!.length;
      }
      setState(() => _bytes = b);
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
      return SelectableText(
        widget.toolImg ? '(图片加载失败)' : widget.path,
        style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
      );
    }
    if (_bytes == null) {
      return Container(
        width: 140,
        height: 100,
        decoration: BoxDecoration(
          color: cs.surfaceContainerHigh.withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(10),
        ),
        child: const Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    return GestureDetector(
      onTap: () =>
          showImageViewer(context, Image.memory(_bytes!, fit: BoxFit.contain)),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 260, maxHeight: 300),
          // 只给宽:cacheWidth+cacheHeight 同给是 BoxFit.fill 语义,会把图拉变形
          child: Image.memory(
            _bytes!,
            fit: BoxFit.contain,
            gaplessPlayback: true,
            cacheWidth: (260 * MediaQuery.devicePixelRatioOf(context)).round(),
          ),
        ),
      ),
    );
  }
}
