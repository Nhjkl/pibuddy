import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../chat_controller.dart';
import '../models.dart';
import '../tokens.dart';
import 'ask_card.dart';
import '../util.dart';
import 'image_viewer.dart';
import 'radial_send_button.dart';
import 'skill_panel.dart';
import 'workspace_sheet.dart';

// ---------------- 输入栏 + 模型面板 + 上下文表 ----------------

/// 上报输入区整体高度给 util.inputCardHeight:toast 的底部边距要用它,
/// 否则浮出的提示会被输入卡/候选面板遮住
void _reportCardHeight(BuildContext context) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    final ro = context.findRenderObject();
    if (ro is RenderBox && ro.hasSize) {
      final h = ro.size.height;
      if ((inputCardHeight.value - h).abs() > 0.5) inputCardHeight.value = h;
    }
  });
}

/// 输入卡内的无边框胶囊按钮(工作区 / 历史 / 模型 / 思考等级):
/// 淡底 + ink 反馈,统一字号字重;图标色区分语义,文字色区分层级
class _Chip extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String label;
  final Color labelColor;
  final VoidCallback? onTap;
  final String? tooltip;
  final Widget? trailing;
  final bool dense; // 矮版胶囊(skill tag):内边距/图标收紧,其余 chip 不受影响

  const _Chip({
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.labelColor,
    this.onTap,
    this.tooltip,
    this.trailing,
    this.dense = false,
  });

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(T.rChip);
    final w = Material(
      color: context.palette.fillSubtle,
      borderRadius: r,
      child: InkWell(
        borderRadius: r,
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: 10,
            vertical: dense ? 3.5 : 6,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: dense ? 13 : 15, color: iconColor),
              const SizedBox(width: 6),
              Flexible(
                // 标签变化(切工作区/换模型)时淡入,不生硬跳变
                child: AnimatedSwitcher(
                  duration: T.durBase,
                  switchInCurve: T.curve,
                  switchOutCurve: T.curve,
                  transitionBuilder: (child, anim) =>
                      FadeTransition(opacity: anim, child: child),
                  child: Text(
                    label,
                    key: ValueKey(label),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: T.fsLabel,
                      height: 1.2,
                      fontWeight: FontWeight.w600,
                      color: labelColor,
                    ),
                  ),
                ),
              ),
              if (trailing != null) ...[const SizedBox(width: 2), trailing!],
            ],
          ),
        ),
      ),
    );
    return tooltip == null ? w : Tooltip(message: tooltip, child: w);
  }
}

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
      final muted = TextStyle(
        fontSize: T.fsBody,
        height: 1.4,
        color: cs.onSurfaceVariant,
      );
      final section = TextStyle(
        fontSize: T.fsLabel,
        height: 1.3,
        fontWeight: FontWeight.w600,
        color: cs.primary,
      );
      Widget row(String label, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            SizedBox(width: 96, child: Text(label, style: muted)),
            Expanded(
              child: Text(
                v,
                style: TextStyle(
                  fontSize: T.fsBody,
                  height: 1.4,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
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
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Token 用量',
                  style: TextStyle(
                    fontSize: 15,
                    height: 1.3,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
                if (win != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    '上下文窗口 ${fmtTok(win)} · 已用 ${fmtTok(c.ctxUsed() ?? 0)}',
                    style: TextStyle(
                      fontSize: T.fsLabel,
                      height: 1.4,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                if (last == null)
                  Text('当前模型未报告用量', style: muted)
                else ...[
                  Text('本轮', style: section),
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
                  const SizedBox(height: 10),
                  Text('累计 $turns 轮', style: section),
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
        showDragHandle: true,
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
              const SizedBox(height: T.sp2),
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
        final bytes = await f.readAsBytes();
        final p = await api.upload(f.name, bytes);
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
        constraints: const BoxConstraints(maxHeight: 460),
        // 弹层内容监听 controller:模型列表/当前模型变化时弹层自身刷新,
        // 不依赖底层聊天页的 setState(弹层是独立路由,收不到)
        builder: (ctx) => ListenableBuilder(
          listenable: c,
          builder: (_, __) => SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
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
    final headerStyle = TextStyle(
      fontSize: 15,
      height: 1.3,
      fontWeight: FontWeight.w700,
      color: cs.onSurface,
    );
    final tailStyle = TextStyle(
      fontSize: T.fsMicro,
      height: 1.3,
      color: cs.onSurfaceVariant,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.auto_awesome_outlined, size: 16, color: cs.primary),
            const SizedBox(width: 8),
            Text('切换模型', style: headerStyle),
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
                style: tailStyle.copyWith(color: cs.tertiary),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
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
                  const SizedBox(height: T.sp5),
                  Row(
                    children: [
                      Icon(Icons.psychology_alt, size: 16, color: cs.secondary),
                      const SizedBox(width: 8),
                      Text('思考等级', style: headerStyle),
                      const Spacer(),
                      Flexible(
                        child: Text(
                          '当前: ${thinkZh[c.curThink ?? c.pendingThink] ?? c.curThink ?? c.pendingThink ?? 'medium'}',
                          textAlign: TextAlign.right,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tailStyle,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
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
    final wsDir = c.temp ? ChatController.tempCwd : c.settings.cwd;
    final ws = wsDir.split('/').where((s) => s.isNotEmpty).lastOrNull ?? '工作区';
    final modelName =
        (c.sessionId != null || c.pendingModel != null
                ? (c.curModel ?? c.pendingModel)
                : null)
            ?.split('/')
            .last ??
        '模型';
    // 思考等级合并进模型 chip:少一整行,底部操作区只留一行
    final thinkTag = (c.thinkLevels.length > 1 && c.curThink != null)
        ? ' · 思:${thinkZh[c.curThink] ?? c.curThink}'
        : '';
    _reportCardHeight(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (c.pendingImages.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(2, 2, 2, 6),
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
                              borderRadius: BorderRadius.circular(T.rCard),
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
                                        BoxShadow(
                                          color: Color(0x66000000),
                                          blurRadius: 6,
                                        ),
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
              ),
            // / skill 联想:输入以 / 开头时出现在输入卡上方,与卡同缘;
            // 显隐由面板自己监听 input/controller 判断,父层不参与
            // 决策卡(ask_user)在技能联想之上:AI 等答案的优先级最高
            AskCard(c),
            SkillSuggestPanel(c),
            Container(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              // 深色:低一级表面;浅色:纯白卡片,靠阴影浮起
              decoration: BoxDecoration(
                color: cs.brightness == Brightness.dark
                    ? cs.surfaceContainerLow.withValues(alpha: 0.96)
                    : cs.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(T.rSheet),
                border: Border.all(color: context.palette.hairline),
                boxShadow: context.palette.shadowLift,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 已选 skill tag:发送时拼 /skill:name;✕ 只卸技能,参数文本原样保留
                  AnimatedSwitcher(
                    duration: T.durBase,
                    switchInCurve: T.curve,
                    switchOutCurve: T.curve,
                    transitionBuilder: (child, anim) => FadeTransition(
                      opacity: anim,
                      child: ScaleTransition(
                        scale: Tween(begin: 0.96, end: 1.0).animate(anim),
                        child: child,
                      ),
                    ),
                    child: c.selectedSkill == null
                        ? const SizedBox(
                            key: ValueKey('noTag'),
                            width: double.infinity,
                          )
                        : Padding(
                            key: ValueKey('tag-${c.selectedSkill!.name}'),
                            padding: const EdgeInsets.only(top: 8),
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: _Chip(
                                icon: Icons.bolt_outlined,
                                iconColor: cs.primary,
                                label: c.selectedSkill!.name,
                                labelColor: cs.onSurface,
                                tooltip: '发送时将展开为完整指令',
                                onTap: () {},
                                dense: true,
                                trailing: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () => c.clearSelectedSkill(),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 4,
                                      vertical: 6,
                                    ), // 热区≥26px
                                    child: Icon(
                                      Icons.close,
                                      size: 14,
                                      color: cs.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                  ),
                  // 排队待发:不进消息体,轮到开跑才落进气泡
                  if (c.pendingQ.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: SizedBox(
                        height: 40,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: c.pendingQ.length,
                          separatorBuilder: (_, __) => const SizedBox(width: 8),
                          itemBuilder: (_, i) {
                            final q = c.pendingQ[i].replaceAll('\n', ' ');
                            final r = BorderRadius.circular(T.rChip);
                            return Material(
                              color: context.palette.fillHover,
                              borderRadius: r,
                              child: InkWell(
                                borderRadius: r,
                                onTap: () => c.unqueue(i), // 点按撤回,文本放回输入框
                                child: SizedBox(
                                  height: 40,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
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
                                              fontSize: T.fsMicro,
                                              height: 1.2,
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
                    // 手机软键盘:回车即换行(不要“发送”键把回车抢走);
                    // web/桌面有物理键盘,回车发送、Shift+Enter 换行
                    textInputAction: kIsWeb
                        ? TextInputAction.send
                        : TextInputAction.newline,
                    onSubmitted: kIsWeb ? (_) => c.send() : null,
                    style: TextStyle(
                      fontSize: T.fsRead,
                      height: 1.45,
                      color: cs.onSurface,
                    ),
                    decoration: InputDecoration(
                      // web/桌面有物理键盘,提示换行快捷键;手机软键盘用回车即可换行;
                      // 选了 skill 后提示变参数位(skill 本身就是内容,可空发送)
                      hintText: c.api == null
                          ? '连接服务器后开始对话…'
                          : c.selectedSkill != null
                          ? '给 ${c.selectedSkill!.name} 的参数(可空)'
                          : kIsWeb
                          ? '输入消息,/ 调用技能,Shift+Enter 换行'
                          : '输入消息,/ 调用技能',
                      hintStyle: TextStyle(
                        color: cs.onSurfaceVariant.withValues(alpha: 0.7),
                      ),
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      filled: false,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 14,
                      ),
                    ),
                  ),
                  LayoutBuilder(
                    builder: (context, box) {
                      // 窄屏(小手机/大字号):省进度条,保证模型芯片有可视宽度
                      final narrow = box.maxWidth < 340;
                      return Row(
                        children: [
                          // 工作区 chip:点击切换工作区/临时会话;
                          // 包 Flexible 窄屏时可收缩,不把模型芯片挤没
                          Flexible(
                            child: _Chip(
                              icon: c.temp
                                  ? Icons.bolt_outlined
                                  : Icons.folder_open_outlined,
                              iconColor: c.temp
                                  ? cs.primary
                                  : cs.onSurfaceVariant,
                              label: ws,
                              labelColor: cs.onSurface,
                              dense: true,
                              tooltip: c.temp
                                  ? '临时会话(点击切换工作区)'
                                  : '${c.settings.cwd}(点击切换)',
                              onTap: () => showWorkspaceSheet(context, c),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: _Chip(
                                icon: Icons.auto_awesome_outlined,
                                iconColor: cs.primary,
                                label: '$modelName$thinkTag',
                                labelColor: cs.onSurface,
                                tooltip: '切换模型 / 思考等级',
                                onTap: () => _modelSheet(context),
                                trailing: Icon(
                                  Icons.keyboard_arrow_down_rounded,
                                  size: 18,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                          if (c.sessionId != null) ...[
                            const SizedBox(width: 4),
                            _ctxMeter(context, compact: narrow),
                          ],
                          IconButton(
                            tooltip: '添加图片',
                            visualDensity: VisualDensity.compact,
                            constraints: const BoxConstraints(
                              minWidth: 44,
                              minHeight: 44,
                            ),
                            icon: const Icon(Icons.image_outlined, size: 22),
                            onPressed: () => _attach(context),
                          ),
                          const SizedBox(width: 4),
                          RadialSendButton(c),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 上下文占用:used/window + 迷你进度条;
  /// compact(窄屏)时只留数字,进度条省出来给模型芯片
  Widget _ctxMeter(BuildContext context, {bool compact = false}) {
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
        ? context.palette.warn
        : cs.onSurfaceVariant;
    final r = BorderRadius.circular(8);
    return Material(
      color: Colors.transparent,
      borderRadius: r,
      child: InkWell(
        borderRadius: r,
        onTap: () => _ctxSheet(context),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                win != null ? '${fmtTok(used)}/${fmtTok(win)}' : fmtTok(used),
                style: TextStyle(
                  fontSize: T.fsMicro,
                  height: 1.2,
                  color: col,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              if (ratio != null && !compact) ...[
                const SizedBox(width: 6),
                SizedBox(
                  width: 40,
                  height: 3,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: LinearProgressIndicator(
                      value: ratio,
                      minHeight: 3,
                      backgroundColor: context.palette.stroke,
                      valueColor: AlwaysStoppedAnimation(col),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _modelChip(BuildContext context, Map<String, String> m, bool on) {
    final cs = Theme.of(context).colorScheme;
    final cw = c.modelCw[m['id']]; // 与底部 token 用量同源同格式(fmtTok)
    final r = BorderRadius.circular(T.rChip);
    return Material(
      color: Colors.transparent,
      borderRadius: r,
      child: InkWell(
        borderRadius: r,
        onTap: () {
          Navigator.pop(context); // 选完即收弹层,切换在后台生效
          c.pickModel(m['id']!);
        },
        child: AnimatedContainer(
          duration: T.durFast,
          curve: T.curve,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: on
                ? cs.primary.withValues(alpha: 0.14)
                : context.palette.fillSubtle,
            borderRadius: r,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 选中态:勾号 + 加粗,不靠描边
              AnimatedSize(
                duration: T.durFast,
                curve: T.curve,
                alignment: Alignment.centerRight,
                child: on
                    ? Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: Icon(Icons.check, size: 14, color: cs.primary),
                      )
                    : const SizedBox(width: 0, height: 14),
              ),
              Text(
                m['name']!.isEmpty ? m['id']! : m['name']!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.2,
                  color: on
                      ? cs.onSurface
                      : cs.onSurface.withValues(alpha: 0.85),
                  fontWeight: on ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
              if (m['provider']!.isNotEmpty || cw != null) ...[
                const SizedBox(width: 6),
                Text(
                  [
                    if (m['provider']!.isNotEmpty) m['provider']!,
                    if (cw != null) fmtTok(cw),
                  ].join(' · '),
                  style: TextStyle(
                    fontSize: T.fsMicro,
                    height: 1.2,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _thinkChip(BuildContext context, String level, bool on) {
    final cs = Theme.of(context).colorScheme;
    final r = BorderRadius.circular(T.rChip);
    return Material(
      color: Colors.transparent,
      borderRadius: r,
      child: InkWell(
        borderRadius: r,
        onTap: () {
          Navigator.pop(context);
          c.pickThink(level);
        },
        child: AnimatedContainer(
          duration: T.durFast,
          curve: T.curve,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: on
                ? cs.secondary.withValues(alpha: 0.18)
                : context.palette.fillSubtle,
            borderRadius: r,
          ),
          child: Text(
            thinkZh[level] ?? level,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: T.fsLabel,
              height: 1.2,
              color: on ? context.palette.accentPurpleLight : cs.onSurface,
              fontWeight: on ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}
