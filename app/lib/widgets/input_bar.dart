import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../chat_controller.dart';
import '../models.dart';
import '../tokens.dart';
import 'ask_card.dart';
import 'attach_button.dart';
import '../util.dart';
import 'image_viewer.dart';
import 'quotes.dart';
import 'radial_send_button.dart';
import 'skill_panel.dart';
import 'script_button.dart';
import 'workspace_tree_sheet.dart';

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
        child: ConstrainedBox(
          // 拇指热区:胶囊不管内容多矮,点击区保底 44dp(input-polish 定值)
          constraints: const BoxConstraints(minHeight: 44),
          child: Center(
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
                  if (trailing != null) ...[
                    const SizedBox(width: 2),
                    trailing!,
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
    return tooltip == null ? w : Tooltip(message: tooltip, child: w);
  }
}

/// 输入卡顶部路径条:当前工作区(目录)常驻可见,点按打开工作区/历史树。
/// 完整路径折 ~ 、过长保留末两段(末段最有信息量),右侧「切换 ▾」提示可点。
class _PathBar extends StatelessWidget {
  final ChatController c;
  final bool ctxTop; // 右上角用量小数字存在时,路径行让出顶部空间
  const _PathBar(this.c, {this.ctxTop = false});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final cwd = c.openCwd ?? (c.temp ? ChatController.tempCwd : c.settings.cwd);
    final temp = c.temp && c.openCwd == null;
    final path = compactPath(shortHome(cwd, c.serverHome));
    final radius = BorderRadius.circular(T.rInner);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: const ValueKey('path-bar'),
        borderRadius: radius,
        onTap: () => showWorkspaceTreeSheet(context, c),
        child: Padding(
          padding: EdgeInsets.fromLTRB(2, ctxTop ? 16 : 0, 2, 10),
          child: Row(
            children: [
              Icon(
                temp ? Icons.bolt_rounded : Icons.folder_rounded,
                size: 13,
                color: cs.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  path,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: T.fsMicro,
                    height: 1.2,
                    fontFamily: 'monospace',
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '切换',
                style: TextStyle(
                  fontSize: T.fsMicro,
                  fontWeight: FontWeight.w600,
                  color: cs.primary,
                ),
              ),
              Icon(Icons.expand_more_rounded, size: 16, color: cs.primary),
            ],
          ),
        ),
      ),
    );
  }
}

class InputBar extends StatelessWidget {
  final ChatController c;
  const InputBar(this.c, {super.key});

  /// 上下文表点击 → 用量明细(本轮 + 累计)
  /// 顶边用量条配色:青→紫正常;70–85% 琥珀;>85% 红
  List<Color> _ctxBarColors(double pct, Palette p) {
    if (pct >= 0.85) return [p.danger, p.danger];
    if (pct >= 0.70) return [p.warn, p.warn];
    return [p.accent, p.violet];
  }

  /// 右上角小数字:低时弱化,过阈值后跟条同色报警
  Widget _ctxPctLabel(BuildContext context, double pct) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final color = pct >= 0.85
        ? p.danger
        : pct >= 0.70
        ? p.warn
        : cs.onSurfaceVariant.withValues(alpha: 0.5);
    return Tooltip(
      message: '上下文用量明细',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _ctxSheet(context),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Text(
            '${(pct * 100).round()}%',
            style: TextStyle(
              fontSize: T.fsMicroDecor,
              height: 1,
              fontFamily: 'monospace',
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ),
      ),
    );
  }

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
    // 当前会话用量:展示在头部右侧,点击展开用量明细(原底部 102k 入口移到这里)
    final used = c.ctxUsed();
    final selWin = sel == null ? null : c.modelCw[sel];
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
              child: Tooltip(
                message: '上下文用量明细',
                child: Material(
                  color: Colors.transparent,
                  borderRadius: BorderRadius.circular(8),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: used == null ? null : () => _ctxSheet(context),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 4,
                      ),
                      child: Text(
                        [
                          selName,
                          if (used != null && selWin != null)
                            '${fmtTok(used)} / ${fmtTok(selWin)}'
                          else if (used != null)
                            fmtTok(used)
                          else if (selWin != null)
                            fmtTok(selWin),
                        ].join(' · '),
                        textAlign: TextAlign.right,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tailStyle.copyWith(color: cs.tertiary),
                      ),
                    ),
                  ),
                ),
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
    // 上下文用量(C 方案):卡片顶边细条 + 右上角小数字,可点开用量明细;
    // 没有快照或当前模型窗口未知时整块隐藏,不占位
    final used = c.ctxUsed();
    final mid = c.pendingModel ?? c.curModel;
    final win = mid == null ? null : c.modelCw[mid];
    final ctxPct = (used != null && win != null && win > 0)
        ? (used / win).clamp(0.0, 1.0)
        : null;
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
            // 待发送文件(非图片)chip 区 + 在途上传进度,紧贴图片缩略图区下方
            PendingFileStrip(c),
            PendingQuoteStrip(c),
            // / skill 联想:输入以 / 开头时出现在输入卡上方,与卡同缘;
            // 显隐由面板自己监听 input/controller 判断,父层不参与
            // 决策卡(ask_user)在技能联想之上:AI 等答案的优先级最高
            AskCard(c),
            SkillSuggestPanel(c),
            Container(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
              // 深色:低一级表面;浅色:纯白卡片,靠阴影浮起
              decoration: BoxDecoration(
                color: cs.brightness == Brightness.dark
                    ? cs.surfaceContainerLow.withValues(alpha: 0.96)
                    : cs.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(T.rCard),
                border: Border.all(color: context.palette.hairline),
                boxShadow: context.palette.shadowLift,
              ),
              // 不套 ClipRRect:顶边用量条端部要方角(input-polish 备注);
              // 条已在内边距内、距圆角弧线尚远,方形不会溢出卡片
              child: Stack(
                children: [
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // 顶部路径条:当前工作区常驻可见,是工作区/历史树的唯一入口(C 方案);
                      // 右上角有用量小数字时让出顶部空间
                      _PathBar(c, ctxTop: ctxPct != null),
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
                              separatorBuilder: (_, __) =>
                                  const SizedBox(width: 8),
                              itemBuilder: (_, i) {
                                // 引用块 / skill 前缀不进标签,只留正文
                                final q = queueLabel(c.pendingQ[i]);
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
                      _TapToFocus(
                        builder: (context, node) => TextField(
                          focusNode: node,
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
                              vertical: 16,
                            ),
                          ),
                        ),
                      ),
                      // 底行高频动作(模型/快捷按钮/图片/发送):热区统一 44dp、6px 间距,
                      // 与文字区之间加发丝线自成一层(input-bottom 原型 A+B 合体);
                      // 历史 + 工作区入口已上移到顶部路径条,模型 chip 不再被挤压
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Container(
                          decoration: BoxDecoration(
                            border: Border(
                              top: BorderSide(color: context.palette.hairline),
                            ),
                          ),
                          padding: const EdgeInsets.only(top: 8),
                          child: Row(
                            children: [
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
                              // 模型 chip 与 + 键之间留 8px 缝隙(chip 文字长时不顶住)
                              const SizedBox(width: 8),
                              // 项目快捷按钮(▷):点开在上方弹出纵向栈菜单(本项目按钮 +
                              // 管理/补齐/刷新),与 + 键、忙时发送键同一套浮动菜单
                              ScriptButton(c),
                              const SizedBox(width: 6),
                              // 附件键(相册 / 拍照 / 文件):淡底胶囊,与模型 chip 同款;
                              // 点开在上方弹出纵向栈动作,与忙时发送键同一套浮动菜单
                              AttachButton(c),
                              const SizedBox(width: 6),
                              RadialSendButton(c),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  // 顶边用量条:宽度 = ctxUsed/modelCw,像电量条,平时无感快满变色
                  if (ctxPct != null)
                    Positioned(
                      key: const ValueKey('ctx-bar'),
                      top: 0,
                      left: 0,
                      right: 0,
                      child: TweenAnimationBuilder<double>(
                        tween: Tween(end: ctxPct),
                        duration: T.durBase,
                        curve: T.curve,
                        builder: (_, v, __) => Align(
                          alignment: Alignment.centerLeft,
                          child: FractionallySizedBox(
                            widthFactor: v,
                            child: Container(
                              height: 2,
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  colors: _ctxBarColors(
                                    ctxPct,
                                    context.palette,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  // 右上角小数字:点按直开用量明细,不再绕模型弹层
                  if (ctxPct != null)
                    Positioned(
                      key: const ValueKey('ctx-pct'),
                      top: 0,
                      right: 6,
                      child: _ctxPctLabel(context, ctxPct),
                    ),
                ],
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

/// 输入框「只在点击时聚焦」:被弹层/对话框/图片预览等路由盖住期间禁止聚焦,
/// 这样路由 pop 时框架的 setFirstFocus 不会把焦点(连带软键盘)还给输入框——
/// Android 上表现成关掉弹层后键盘自己弹出来、页面跟着乱跳。
/// 禁焦/解禁都延到帧末做,避免和路由自己的焦点切换抢。
class _TapToFocus extends StatefulWidget {
  const _TapToFocus({required this.builder});

  final Widget Function(BuildContext context, FocusNode node) builder;

  @override
  State<_TapToFocus> createState() => _TapToFocusState();
}

class _TapToFocusState extends State<_TapToFocus> {
  final _node = FocusNode(debugLabel: 'input');
  var _covered = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final covered = ModalRoute.isCurrentOf(context) == false;
    if (covered == _covered) return;
    _covered = covered;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || covered != _covered) return;
      _node.canRequestFocus = !covered;
    });
  }

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _node);
}
