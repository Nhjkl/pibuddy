import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:file_selector/file_selector.dart';
import 'package:image_picker/image_picker.dart';

import '../api.dart';
import '../chat_controller.dart';
import '../models.dart';
import '../tokens.dart';
import '../util.dart';
import 'file_chip.dart';
import 'radial_menu.dart';

/// 底部 + 键(输入栏底行,发送键左侧):点开在上方弹出纵向栈菜单,两组 ——
/// 会话组(简洁模式 / 临时会话 / 新会话)+ 附件组(相册 / 拍照 / 文件,发丝线分隔),
/// 与忙时发送键同一套浮动菜单。原来顶栏的三个入口收归于此(顶栏只留设置)。
/// 附件选中即上传到服务器临时目录:图片进缩略图区,其它文件进文件 chip 区,上传中显示进度;
/// 发送时每个附件以 `[附件] 路径` 一行随消息带给 AI。
class AttachButton extends StatefulWidget {
  final ChatController c;
  const AttachButton(this.c, {super.key});

  @override
  State<AttachButton> createState() => _AttachButtonState();
}

class _AttachButtonState extends State<AttachButton> {
  RadialMenu? _menu;

  void _close() {
    _menu?.close();
    _menu = null;
  }

  @override
  void dispose() {
    _close();
    super.dispose();
  }

  void _open() {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final cs = Theme.of(context).colorScheme;
    final c = widget.c;
    _menu = openRadialMenu(
      context: context,
      center: box.localToGlobal(box.size.center(Offset.zero)),
      centerIcon: Icons.close,
      centerTooltip: '关闭菜单',
      onClosed: () => _menu = null,
      actions: [
        // 会话组:原顶栏三入口收归于此(简洁开关/临时会话带状态高亮)
        RadialAction(
          icon: Icons.visibility_off_outlined,
          label: '简洁模式',
          color: c.settings.compact ? cs.primary : cs.onSurfaceVariant,
          onTap: () {
            _close();
            c.toggleCompact();
          },
        ),
        RadialAction(
          icon: Icons.bolt_outlined,
          label: '临时会话',
          color: c.temp ? cs.primary : cs.onSurfaceVariant,
          onTap: () {
            _close();
            c.newSession(temp: true);
          },
        ),
        RadialAction(
          icon: Icons.add_comment_outlined,
          label: '新会话',
          color: cs.onSurfaceVariant,
          onTap: () {
            _close();
            c.newSession();
          },
        ),
        // 附件组:与上组用发丝线分隔
        RadialAction(
          icon: Icons.photo_library_outlined,
          label: '相册',
          color: cs.primary,
          dividedAbove: true,
          onTap: () {
            _close();
            _pickImage(ImageSource.gallery);
          },
        ),
        RadialAction(
          icon: Icons.photo_camera_outlined,
          label: '拍照',
          color: cs.tertiary,
          onTap: () {
            _close();
            _pickImage(ImageSource.camera);
          },
        ),
        RadialAction(
          icon: Icons.attach_file_rounded,
          label: '文件',
          color: cs.secondary,
          onTap: () {
            _close();
            _pickFile();
          },
        ),
      ],
    );
  }

  // 拍照/选图 → 上传 → 缩略图挂在输入框上方(图片 AI 用 read 工具直接看)
  Future<void> _pickImage(ImageSource src) async {
    if (!LayerGuard.begin('attach')) return; // 选图/上传期间忽略再次点击
    try {
      final api = widget.c.api;
      if (api == null) return;
      final f = await ImagePicker().pickImage(
        source: src,
        maxWidth: 2048,
        imageQuality: 85,
      );
      if (f == null) return;
      final bytes = await f.readAsBytes();
      final up = await _upload(api, f.name, bytes);
      widget.c.pendingImages.add(PendingImage(up.path, bytes));
      widget.c.refresh();
    } catch (e) {
      widget.c.commandError('上传失败: $e');
    } finally {
      LayerGuard.end('attach');
    }
  }

  // 系统文件选择器(Android SAF,不需要存储权限)→ 大小预检 → 上传 → 文件 chip
  Future<void> _pickFile() async {
    if (!LayerGuard.begin('attach')) return;
    try {
      final api = widget.c.api;
      if (api == null) return;
      final x = await openFile();
      if (x == null) return;
      if (await x.length() > attachMaxBytes) {
        widget.c.commandError('文件超过 ${fmtBytes(attachMaxBytes)} 限制');
        return;
      }
      final bytes = await x.readAsBytes();
      final up = await _upload(api, x.name, bytes);
      widget.c.pendingFiles.add(PendingFile(up.name, up.size, up.path));
      widget.c.refresh();
    } catch (e) {
      widget.c.commandError('上传失败: $e');
    } finally {
      LayerGuard.end('attach');
    }
  }

  Future<Uploaded> _upload(Api api, String name, List<int> bytes) async {
    final c = widget.c;
    c.uploading.value = UploadProgress(name, 0, bytes.length);
    try {
      return await api.upload(
        name,
        bytes,
        onProgress: (sent) {
          if (mounted) c.uploading.value = UploadProgress(name, sent, bytes.length);
        },
      );
    } finally {
      if (mounted) c.uploading.value = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: context.palette.fillSubtle,
      borderRadius: BorderRadius.circular(T.rChip),
      child: InkWell(
        onTap: _open,
        borderRadius: BorderRadius.circular(T.rChip),
        child: Tooltip(
          message: '更多操作',
          child: ConstrainedBox(
            // 底行按钮热区统一 44(input-polish 定值)
            constraints: const BoxConstraints(minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Icon(Icons.add_rounded, size: 28, color: cs.onSurfaceVariant),
            ),
          ),
        ),
      ),
    );
  }
}

/// 输入卡上方的待发送文件区:在途上传进度 chip + 已上传文件 chip(横滑)。
/// 与图片缩略图区同一层,图片在上、文件在下。
class PendingFileStrip extends StatelessWidget {
  final ChatController c;
  const PendingFileStrip(this.c, {super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<UploadProgress?>(
      valueListenable: c.uploading,
      builder: (bc, up, _) {
        final files = c.pendingFiles;
        if (up == null && files.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.fromLTRB(2, 2, 2, 6),
          child: SizedBox(
            height: 40,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: files.length + (up == null ? 0 : 1),
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (bc, i) {
                if (up != null && i == 0) {
                  return _ProgressChip(
                    name: up.name,
                    sent: up.sent,
                    total: up.total,
                  );
                }
                final f = files[i - (up == null ? 0 : 1)];
                return _PendingFileChip(
                  name: f.name,
                  size: f.size,
                  onRemove: () => c.removePendingFile(
                    i - (up == null ? 0 : 1),
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }
}

class _PendingFileChip extends StatelessWidget {
  final String name;
  final int size;
  final VoidCallback onRemove;
  const _PendingFileChip({
    required this.name,
    required this.size,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final ext = fileExt(name);
    return Container(
      constraints: const BoxConstraints(maxWidth: 260),
      padding: const EdgeInsets.only(left: 10, right: 2),
      decoration: BoxDecoration(
        color: context.palette.fillSubtle,
        borderRadius: BorderRadius.circular(T.rCard),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(fileIcon(ext), size: 18, color: cs.onSurfaceVariant),
          const SizedBox(width: 8),
          Flexible(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: T.fsLabel,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface,
                  ),
                ),
                Text(
                  fmtBytes(size),
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: T.fsMicro,
                    color: context.palette.microInk,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '移除',
            onPressed: onRemove,
            iconSize: 18,
            visualDensity: VisualDensity.compact,
            color: cs.onSurfaceVariant,
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
    );
  }
}

class _ProgressChip extends StatelessWidget {
  final String name;
  final int sent;
  final int total;
  const _ProgressChip({
    required this.name,
    required this.sent,
    required this.total,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final pct = total == 0 ? 1.0 : (sent / total).clamp(0.0, 1.0);
    return Container(
      constraints: const BoxConstraints(maxWidth: 260),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: context.palette.fillSubtle,
        borderRadius: BorderRadius.circular(T.rCard),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 16,
            height: 16,
            child: kIsWeb
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : CircularProgressIndicator(
                    value: pct,
                    strokeWidth: 2,
                    color: cs.primary,
                    backgroundColor: cs.onSurface.withValues(alpha: 0.12),
                  ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              '上传中 ${name.length > 16 ? '${name.substring(0, 16)}…' : name}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: T.fsLabel,
                fontWeight: FontWeight.w600,
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
          if (!kIsWeb) ...[
            const SizedBox(width: 6),
            Text(
              '${(pct * 100).round()}%',
              style: TextStyle(
                fontSize: T.fsMicro,
                color: context.palette.microInk,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 气泡里的文件附件卡片(用户气泡,品牌渐变底上用白色透明度派生层次):
/// 类型图标 + 文件名;点开底部弹层看路径、复制路径、下载/打开。
class FileCard extends StatelessWidget {
  final ChatController c;
  final String path;
  const FileCard(this.c, this.path, {super.key});

  /// 服务器落地名 `<id14>-<原名>` → 原名;旧格式(无 `-`)原样返回
  static String displayName(String path) {
    final base = path.split('/').last;
    final m = RegExp(r'^[0-9a-z]{14}-(.+)$').firstMatch(base);
    return m?.group(1) ?? base;
  }

  Future<void> _sheet(BuildContext context) async {
    final name = displayName(path);
    Haptics.light();
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        final pal = ctx.palette;
        final api = c.api;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(T.sp4, 0, T.sp4, T.sp4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: pal.fillSubtle,
                        borderRadius: BorderRadius.circular(T.rInner),
                      ),
                      child: Icon(
                        fileIcon(fileExt(name)),
                        size: 24,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: T.sp3),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: T.fsBody,
                              fontWeight: FontWeight.w600,
                              color: cs.onSurface,
                            ),
                          ),
                          const SizedBox(height: 2),
                          SelectableText(
                            path,
                            maxLines: 2,
                            style: TextStyle(
                              fontSize: T.fsMicro,
                              color: pal.microInk,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: T.sp3),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          await Clipboard.setData(ClipboardData(text: path));
                          if (!ctx.mounted) return;
                          toast(ctx, '路径已复制', small: true);
                        },
                        icon: const Icon(Icons.content_copy_outlined, size: 18),
                        label: const Text('复制路径'),
                      ),
                    ),
                    const SizedBox(width: T.sp2),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: api == null
                            ? null
                            : () async {
                                final ok = await launchDownload(
                                  api.s.serverUrl,
                                  api.s.token,
                                  path,
                                  name,
                                ).catchError((_) => false);
                                if (!ok && ctx.mounted) toast(ctx, '无法打开下载链接', error: true, small: true);
                              },
                        icon: const Icon(Icons.download_outlined, size: 18),
                        label: Text(kIsWeb ? '下载' : '下载 / 打开'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final name = displayName(path);
    final ext = fileExt(name);
    return Tooltip(
      message: name,
      child: Material(
        color: Colors.white.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(T.rInner),
        child: InkWell(
          borderRadius: BorderRadius.circular(T.rInner),
          onTap: () => _sheet(context),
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
