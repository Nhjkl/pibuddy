import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../chat_controller.dart';
import '../models.dart';
import '../tokens.dart';
import '../util.dart';
import 'image_viewer.dart';
import 'radial_send_button.dart';
import 'sessions_sheet.dart';

// ---------------- 输入栏 + 模型面板 + 上下文表 ----------------

class InputBar extends StatelessWidget {
  final ChatController c;
  const InputBar(this.c, {super.key});

  /// 上下文表点击 → 用量明细(本轮 + 累计)
  Future<void> _ctxSheet(BuildContext context) async {
    if (!LayerGuard.begin('ctxSheet')) return; // 连点防重
    try {
      final cs = Theme.of(context).colorScheme;
    final win = c.modelCw[c.curModel];
    final last = c.lastUsage();
    final (turns, tin, tout) = c.usageTotals();
    Widget row(String label, String v) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          SizedBox(
            width: 88,
            child: Text(
              label,
              style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
            ),
          ),
          Expanded(
            child: Text(
              v,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
    await showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Token 用量',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: cs.onSurface,
                ),
              ),
              const SizedBox(height: 8),
              if (win != null)
                Text(
                  '上下文窗口 ${fmtTok(win)} · 已用 ${fmtTok(c.ctxUsed() ?? 0)}',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
              const Divider(height: 22),
              if (last == null)
                Text(
                  '当前模型未报告用量',
                  style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
                )
              else ...[
                Text(
                  '本轮',
                  style: TextStyle(
                    fontSize: 12,
                    color: cs.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                row(
                  '输入(含缓存)',
                  fmtTok(
                    ((last['input'] ?? 0) as num).toInt() +
                        ((last['cacheRead'] ?? 0) as num).toInt() +
                        ((last['cacheWrite'] ?? 0) as num).toInt(),
                  ),
                ),
                row(
                  '其中缓存命中',
                  fmtTok(((last['cacheRead'] ?? 0) as num).toInt()),
                ),
                row('输出', fmtTok(((last['output'] ?? 0) as num).toInt())),
                const SizedBox(height: 4),
                Text(
                  '累计 $turns 轮',
                  style: TextStyle(
                    fontSize: 12,
                    color: cs.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                row('输入合计', fmtTok(tin)),
                row('输出合计', fmtTok(tout)),
                row('总计', fmtTok(tin + tout)),
              ],
            ],
          ),
        ),
      ),
    );
    } finally {
      LayerGuard.end('ctxSheet');
    }
  }

  // 拍照/选图 → 上传到服务器临时目录 → 缩略图挂在输入框上方,发送时路径随消息带给 AI
  Future<void> _attach(BuildContext context) async {
    if (!LayerGuard.begin('attach')) return; // 连点防重:选图/上传期间忽略再次点击
    try {
      final api = c.api;
      if (api == null) return;
      final src = await showModalBottomSheet<ImageSource>(
        context: context,
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.photo_outlined),
                title: const Text('相册'),
                onTap: () => Navigator.pop(ctx, ImageSource.gallery),
              ),
              ListTile(
                leading: const Icon(Icons.photo_camera_outlined),
                title: const Text('拍照'),
                onTap: () => Navigator.pop(ctx, ImageSource.camera),
              ),
            ],
          ),
        ),
      );
      if (src == null) return;
      try {
        final f = await ImagePicker().pickImage(
          source: src,
          maxWidth: 2048,
          imageQuality: 85,
        );
        if (f == null) return;
        c.status = '上传图片…';
        c.refresh();
        final bytes = await f.readAsBytes();
        final p = await api.upload(f.name, bytes);
        if (c.status == '上传图片…') c.status = ''; // 不覆盖流式期间的状态行
        c.pendingImages.add(PendingImage(p, bytes));
        c.refresh();
      } catch (e) {
        c.error('上传失败: $e');
      }
    } finally {
      LayerGuard.end('attach');
    }
  }

  // 模型/思考等级切换:底部弹层,点空白处关闭(与上下文用量弹层一致)
  Future<void> _modelSheet(BuildContext context) async {
    if (!LayerGuard.begin('modelSheet')) return; // 连点防重
    try {
      if (c.models.isEmpty) c.loadModels();
      await showModalBottomSheet(
        context: context,
        showDragHandle: true,
        constraints: const BoxConstraints(maxHeight: 440),
        // 弹层内容监听 controller:模型列表/当前模型变化时弹层自身刷新,
        // 不依赖底层聊天页的 setState(弹层是独立路由,收不到)
        builder: (ctx) => ListenableBuilder(
          listenable: c,
          builder: (_, __) => SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
              child: _modelSheetBody(ctx),
            ),
          ),
        ),
      );
    } finally {
      LayerGuard.end('modelSheet');
    }
  }

  Widget _modelSheetBody(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final sel = c.curModel ?? c.pendingModel;
    final selName =
        c.models.where((m) => m['id'] == sel).map((m) => m['name']).followedBy([
          sel ?? '',
        ]).first ??
        '';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.auto_awesome, size: 15, color: cs.primary),
            const SizedBox(width: 6),
            const Text(
              '切换模型',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
            ),
            const Spacer(),
            Flexible(
              child: Text(
                [
                  selName,
                  if (c.modelCw[sel] != null) fmtTok(c.modelCw[sel]!),
                ].join(' · '),
                textAlign: TextAlign.right,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: cs.tertiary),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Flexible(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final m in c.models)
                      _modelChip(context, m, m['id'] == sel),
                  ],
                ),
                if (c.thinkLevels.length > 1) ...[
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Icon(Icons.psychology_alt, size: 15, color: cs.secondary),
                      const SizedBox(width: 6),
                      const Text(
                        '思考等级',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const Spacer(),
                      Flexible(
                        child: Text(
                          '当前: ${thinkZh[c.curThink ?? c.pendingThink] ?? c.curThink ?? c.pendingThink ?? 'medium'}',
                          textAlign: TextAlign.right,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final lv in c.thinkLevels)
                        _thinkChip(
                          context,
                          lv,
                          lv == (c.curThink ?? c.pendingThink) ||
                              (c.curThink == null &&
                                  c.pendingThink == null &&
                                  lv == 'medium'),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (c.pendingImages.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(2, 2, 2, 4),
                child: SizedBox(
                  height: 66,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: c.pendingImages.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 10),
                    itemBuilder: (bc, i) {
                      final img = c.pendingImages[i];
                      return Stack(
                        clipBehavior: Clip.none,
                        children: [
                          GestureDetector(
                            onTap: () => showImageViewer(
                              bc,
                              Image.memory(img.thumb, fit: BoxFit.contain),
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(T.rInner),
                              child: Image.memory(
                                img.thumb,
                                width: 66,
                                height: 66,
                                fit: BoxFit.cover,
                                gaplessPlayback: true,
                                // 解码到显示尺寸:原图 2048px 直接解码是内存浪费
                                cacheWidth:
                                    (66 * MediaQuery.devicePixelRatioOf(bc))
                                        .round(),
                              ),
                            ),
                          ),
                          Positioned(
                            top: -7,
                            right: -7,
                            child: GestureDetector(
                              onTap: () => c.removePendingImage(i),
                              child: Container(
                                padding: const EdgeInsets.all(3),
                                decoration: BoxDecoration(
                                  color: cs.surfaceContainerHighest,
                                  shape: BoxShape.circle,
                                  border: Border.all(color: cs.outlineVariant),
                                ),
                                child: Icon(
                                  Icons.close,
                                  size: 12,
                                  color: cs.onSurface,
                                ),
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            Container(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              decoration: BoxDecoration(
                color: cs.surfaceContainerLow.withValues(alpha: 0.94),
                borderRadius: BorderRadius.circular(T.rSheet),
                border: Border.all(color: cs.outlineVariant),
                boxShadow: [
                  BoxShadow(
                    color: cs.shadow.withValues(alpha: 0.18),
                    blurRadius: 18,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 顶部工作区与环境信息;输入区/操作区收进同一张卡片
                  Row(
                    children: [
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              // 工作区 chip:点击切到同目录的历史会话
                              Tooltip(
                                message: c.temp ? '/tmp' : c.settings.cwd,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    color: cs.surfaceContainerHigh.withValues(
                                      alpha: 0.55,
                                    ),
                                    borderRadius: BorderRadius.circular(
                                      T.rChip,
                                    ),
                                    border: Border.all(
                                      color: cs.outlineVariant,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        c.temp
                                            ? Icons.bolt
                                            : Icons.folder_open_outlined,
                                        size: 15,
                                        color: c.temp
                                            ? cs.primary
                                            : cs.tertiary,
                                      ),
                                      const SizedBox(width: 6),
                                      Flexible(
                                        child: Text(
                                          (c.temp ? '/tmp' : c.settings.cwd)
                                                  .split('/')
                                                  .where((s) => s.isNotEmpty)
                                                  .lastOrNull ??
                                              '工作区',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Tooltip(
                                message: '历史会话(切换/恢复)',
                                child: InkWell(
                                  onTap: () => showSessionsSheet(context, c),
                                  borderRadius: BorderRadius.circular(T.rChip),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: cs.surfaceContainerHigh.withValues(
                                        alpha: 0.55,
                                      ),
                                      borderRadius: BorderRadius.circular(
                                        T.rChip,
                                      ),
                                      border: Border.all(
                                        color: cs.outlineVariant,
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.history,
                                          size: 15,
                                          color: cs.onSurfaceVariant,
                                        ),
                                        const SizedBox(width: 6),
                                        Text(
                                          '历史',
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w600,
                                            color: cs.onSurfaceVariant,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (c.sessionId != null) _ctxMeter(context),
                    ],
                  ),
                  // 排队待发:不进消息体,轮到开跑才落进气泡
                  if (c.pendingQ.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: SizedBox(
                        height: 30,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: c.pendingQ.length,
                          separatorBuilder: (_, __) => const SizedBox(width: 8),
                          itemBuilder: (_, i) {
                            final q = c.pendingQ[i].replaceAll('\n', ' ');
                            return GestureDetector(
                              onTap: () => c.unqueue(i), // 点按撤回,文本放回输入框
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                ),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: cs.surfaceContainerHighest,
                                  borderRadius: BorderRadius.circular(T.rChip),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.hourglass_top,
                                      size: 13,
                                      color: cs.onSurfaceVariant,
                                    ),
                                    const SizedBox(width: 5),
                                    ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        maxWidth: 170,
                                      ),
                                      child: Text(
                                        q.length > 24
                                            ? '排队${i + 1}: ${q.substring(0, 24)}…'
                                            : '排队${i + 1}: $q',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: cs.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 4),
                                    Icon(
                                      Icons.close,
                                      size: 13,
                                      color: cs.onSurfaceVariant,
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                  TextField(
                    controller: c.input,
                    minLines: 1,
                    maxLines: 5,
                    textInputAction: TextInputAction.send, // maxLines>1 默认是换行,永不触发 onSubmitted
                    onSubmitted: (_) => c.send(),
                    decoration: InputDecoration(
                      hintText: c.sessionId == null ? '连接服务器后开始对话…' : '输入消息',
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      filled: false,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 13,
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      if (c.thinkLevels.length > 1 && c.curThink != null) ...[
                        _thinkChipInline(context, cs),
                        const SizedBox(width: 6),
                      ],
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(T.rChip),
                            onTap: () => _modelSheet(context),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: cs.surfaceContainerHigh.withValues(
                                  alpha: 0.55,
                                ),
                                borderRadius: BorderRadius.circular(T.rChip),
                                border: Border.all(
                                  color: cs.outlineVariant,
                                  width: 0.8,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.auto_awesome,
                                    size: 15,
                                    color: cs.primary,
                                  ),
                                  const SizedBox(width: 5),
                                  Flexible(
                                    child: Text(
                                      (c.sessionId != null ||
                                                      c.pendingModel != null
                                                  ? (c.curModel ??
                                                        c.pendingModel)
                                                  : null)
                                              ?.split('/')
                                              .last ??
                                          '模型',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                  Icon(
                                    Icons.keyboard_arrow_down,
                                    size: 17,
                                    color: cs.onSurfaceVariant,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '添加图片',
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          Icons.attach_file,
                          color: cs.onSurfaceVariant,
                          size: 22,
                        ),
                        onPressed: () => _attach(context),
                      ),
                      const SizedBox(width: 4),
                      RadialSendButton(c),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 上下文占用:used/window + 迷你进度条
  Widget _ctxMeter(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final used = c.ctxUsed();
    if (used == null) return const SizedBox.shrink();
    final win = c.modelCw[c.curModel];
    final ratio = (win != null && win > 0)
        ? (used / win).clamp(0.0, 1.0)
        : null;
    final col = ratio == null
        ? cs.onSurfaceVariant
        : ratio > 0.9
        ? cs.error
        : ratio > 0.7
        ? T.warn
        : cs.onSurfaceVariant;
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: () => _ctxSheet(context),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              win != null ? '${fmtTok(used)}/${fmtTok(win)}' : fmtTok(used),
              style: TextStyle(
                fontSize: 10.5,
                color: col,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            if (ratio != null) ...[
              const SizedBox(width: 5),
              SizedBox(
                width: 38,
                height: 3,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(
                    value: ratio,
                    minHeight: 3,
                    backgroundColor: cs.surfaceContainerHighest,
                    valueColor: AlwaysStoppedAnimation(col),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 输入栏旁的思考等级胶囊(点击开模型底部弹层)
  Widget _thinkChipInline(BuildContext context, ColorScheme cs) {
    return InkWell(
      borderRadius: BorderRadius.circular(T.rChip),
      onTap: () => _modelSheet(context),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: cs.surfaceContainerLow,
          borderRadius: BorderRadius.circular(T.rChip),
          border: Border.all(color: cs.outlineVariant, width: 0.8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.psychology_alt, size: 14, color: cs.secondary),
            const SizedBox(width: 3),
            Text(
              '思:${thinkZh[c.curThink] ?? c.curThink}',
              style: TextStyle(
                fontSize: 12,
                color: cs.onSurface,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _modelChip(BuildContext context, Map<String, String> m, bool on) {
    final cs = Theme.of(context).colorScheme;
    final cw = c.modelCw[m['id']]; // 与底部 token 用量同源同格式(fmtTok)
    return InkWell(
      borderRadius: BorderRadius.circular(T.rChip),
      onTap: () {
        Navigator.pop(context); // 选完即收弹层,切换在后台生效
        c.pickModel(m['id']!);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: on ? cs.primary.withValues(alpha: 0.14) : cs.surfaceContainer,
          borderRadius: BorderRadius.circular(T.rChip),
          border: Border.all(
            color: on ? cs.primary : cs.outlineVariant,
            width: on ? 1.2 : 0.5,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              m['name']!.isEmpty ? m['id']! : m['name']!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                color: on ? cs.tertiary : cs.onSurface,
                fontWeight: on ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
            if (m['provider']!.isNotEmpty || cw != null) ...[
              const SizedBox(width: 6),
              Text(
                [
                  if (m['provider']!.isNotEmpty) m['provider']!,
                  if (cw != null) fmtTok(cw),
                ].join(' · '),
                style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _thinkChip(BuildContext context, String level, bool on) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(T.rChip),
      onTap: () {
        Navigator.pop(context);
        c.pickThink(level);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: on
              ? cs.secondary.withValues(alpha: 0.16)
              : cs.surfaceContainer,
          borderRadius: BorderRadius.circular(T.rChip),
          border: Border.all(
            color: on ? cs.secondary : cs.outlineVariant,
            width: on ? 1.2 : 0.5,
          ),
        ),
        child: Text(
          thinkZh[level] ?? level,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12.5,
            color: on ? T.accentPurpleLight : cs.onSurface,
            fontWeight: on ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }
}
