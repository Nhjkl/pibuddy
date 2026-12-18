import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:file_selector/file_selector.dart';
import 'package:image_picker/image_picker.dart';

import '../api.dart';
import '../chat_controller.dart';
import '../models.dart';
import '../tokens.dart';
import '../util.dart';
import 'chip_strip.dart';
import 'circle_icon_button.dart';
import 'file_icon.dart';
import 'radial_menu.dart';

/// 底部 + 键(输入栏底行,发送键左侧):纯附件入口(相册 / 拍照 / 文件),
/// 点开在上方弹出纵向栈菜单,与忙时发送键同一套浮动菜单。
/// 附件选中即上传到服务器临时目录:图片进缩略图区,其它文件进文件 chip 区,上传中显示进度;
/// 发送时每个附件以 `[附件] 路径` 一行随消息带给 AI。
class AttachButton extends StatefulWidget {
  final ChatController c;
  const AttachButton(this.c, {super.key});

  @override
  State<AttachButton> createState() => _AttachButtonState();
}

class _AttachButtonState extends State<AttachButton> {
  final _host = RadialMenuHost();

  @override
  void dispose() {
    _host.dispose();
    super.dispose();
  }

  void _open() {
    final cs = Theme.of(context).colorScheme;
    _host.open(
      context,
      centerIcon: Icons.close,
      centerTooltip: '关闭菜单',
      actions: [
        RadialAction(
          icon: Icons.photo_library_outlined,
          label: '相册',
          color: cs.primary,
          onTap: () {
            _pickImage(ImageSource.gallery);
          },
        ),
        RadialAction(
          icon: Icons.photo_camera_outlined,
          label: '拍照',
          color: cs.tertiary,
          onTap: () {
            _pickImage(ImageSource.camera);
          },
        ),
        RadialAction(
          icon: Icons.attach_file_rounded,
          label: '文件',
          color: cs.secondary,
          onTap: () {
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
      // 附件不挂上:消息照常可发,可重新选图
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
      // 附件不挂上:消息照常可发,可重新选文件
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
          if (mounted) {
            c.uploading.value = UploadProgress(name, sent, bytes.length);
          }
        },
      );
    } finally {
      if (mounted) c.uploading.value = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    // 44×44 拇指热区包住 40×40 正圆,与新会话/发送键同径,展开菜单时中心关闭钮严丝合缝;
    // Tooltip 原来未设 triggerMode,框架默认 longPress,显式写出保住改前行为
    return CircleIconButton(
      icon: Icons.add_rounded,
      iconSize: 26,
      tooltip: '添加附件',
      tooltipTriggerMode: TooltipTriggerMode.longPress,
      onTap: _open,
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
        return ChipStrip(
          itemCount: files.length + (up == null ? 0 : 1),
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
              onRemove: () => c.removePendingFile(i - (up == null ? 0 : 1)),
            );
          },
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
    return PendingChip(
      maxWidth: 260,
      icon: fileIcon(fileExt(name)),
      onRemove: onRemove,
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
      decoration: chipDeco(context),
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
              '上传中 ${clip(name, 16)}',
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
