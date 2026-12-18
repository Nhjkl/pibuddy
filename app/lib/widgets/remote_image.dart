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

  /// 点图回调;不传 = 单图全屏。会话里的图由气泡传入:从这张开始看整个会话的图集
  final VoidCallback? onTap;
  const RemoteImage(
    this.api,
    this.path, {
    super.key,
    this.toolImg = false,
    this.onTap,
  });

  @override
  State<RemoteImage> createState() => _RemoteImageState();
}

// path→字节 LRU 缓存(缩略图与看图器共用):时间轴重渲染/滑屏回归/点开大图
// 都不重走网络;按字节预算封顶内存(比按张数更稳:大图不撑爆)
// key 带服务端前缀:切换 server 后同路径不同图,不会误命中旧字节
final _cache = <String, Uint8List>{};
const _cacheMaxBytes = 64 << 20; // 64 MiB
int _bytesTotal = 0;
final _inflight = <String, Future<Uint8List>>{};

String _cacheKey(Api? api, String path, {bool toolImg = false}) =>
    '${api?.serverUrl ?? ''}|${toolImg ? 'tool|' : ''}|$path';

/// 已缓存的字节(同步;命中即挪到队尾 = LRU touch),没缓存返回 null
Uint8List? _peekImageBytes(Api? api, String path, {bool toolImg = false}) {
  final key = _cacheKey(api, path, toolImg: toolImg);
  final hit = _cache.remove(key);
  if (hit != null) _cache[key] = hit;
  return hit;
}

/// 取图字节:缓存命中直接给,否则拉取并缓存;并发请求同一路径只拉一次
Future<Uint8List> loadImageBytes(
  Api? api,
  String path, {
  bool toolImg = false,
}) {
  final hit = _peekImageBytes(api, path, toolImg: toolImg);
  if (hit != null) return Future.value(hit);
  final key = _cacheKey(api, path, toolImg: toolImg);
  // 回调用块体:箭头函数会把 remove 返回的「这个 future 自己」交给 whenComplete 等待 → 自锁死
  return _inflight[key] ??= _fetch(api, path, toolImg: toolImg).whenComplete(
    () {
      _inflight.remove(key);
    },
  );
}

Future<Uint8List> _fetch(Api? api, String path, {required bool toolImg}) async {
  if (api == null) throw StateError('api 未就绪');
  final b = toolImg ? await api.getToolImgSpec(path) : await api.getFile(path);
  final key = _cacheKey(api, path, toolImg: toolImg);
  final old = _cache.remove(key);
  if (old != null) _bytesTotal -= old.length;
  _cache[key] = b;
  _bytesTotal += b.length;
  while (_bytesTotal > _cacheMaxBytes && _cache.isNotEmpty) {
    final k = _cache.keys.first;
    _bytesTotal -= _cache.remove(k)!.length;
  }
  return b;
}

class _RemoteImageState extends State<RemoteImage> {
  Uint8List? _bytes;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    // 同步命中缓存(别的气泡或看图器刚拉过)→ 直接出图,不闪占位
    final hit = _peekImageBytes(
      widget.api,
      widget.path,
      toolImg: widget.toolImg,
    );
    if (hit != null) {
      _bytes = hit;
    } else {
      _load();
    }
  }

  Future<void> _load() async {
    try {
      final b = await loadImageBytes(
        widget.api,
        widget.path,
        toolImg: widget.toolImg,
      );
      if (mounted) setState(() => _bytes = b);
    } catch (_) {
      // 拉图失败:占位不气泡,不打断浏览
      _fail();
    }
  }

  void _fail() {
    if (mounted) setState(() => _failed = true);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bytes = _bytes;
    if (_failed) {
      return SelectableText(
        widget.toolImg ? '(图片加载失败)' : widget.path,
        style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
      );
    }
    if (bytes == null) {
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
      onTap:
          widget.onTap ??
          () => showGalleryViewer(
            context,
            items: [GalleryItem(key: widget.path, load: () => bytes)],
          ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 260, maxHeight: 300),
          // 只给宽:cacheWidth+cacheHeight 同给是 BoxFit.fill 语义,会把图拉变形
          child: Image.memory(
            bytes,
            fit: BoxFit.contain,
            gaplessPlayback: true,
            cacheWidth: (260 * MediaQuery.devicePixelRatioOf(context)).round(),
          ),
        ),
      ),
    );
  }
}
