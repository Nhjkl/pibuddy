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

part 'input_bottom_row.dart';
part 'input_card.dart';
part 'input_ctx_meter.dart';
part 'input_field.dart';
part 'input_pending_images.dart';
part 'input_queue_strip.dart';
part 'input_skill_tag.dart';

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
          builder: (_, _) => SafeArea(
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
            // 待发送图缩略图:输入卡上方横排滑看,与卡同缘
            if (c.pendingImages.isNotEmpty) _PendingImages(c),
            // 待发送文件(非图片)chip 区 + 在途上传进度,紧贴图片缩略图区下方
            PendingFileStrip(c),
            PendingQuoteStrip(c),
            // / skill 联想:输入以 / 开头时出现在输入卡上方,与卡同缘;
            // 显隐由面板自己监听 input/controller 判断,父层不参与
            // 决策卡(ask_user)在技能联想之上:AI 等答案的优先级最高
            AskCard(c),
            SkillSuggestPanel(c),
            _InputCard(
              c,
              ctxPct: ctxPct,
              modelLabel: '$modelName$thinkTag',
              onModelTap: () => _modelSheet(context),
              onCtxTap: () => _ctxSheet(context),
            ),
          ],
        ),
      ),
    );
  }

  // 弹层选择 chip 公共外壳:透明 Material + 点击收弹层并应用
  Widget _pickChip(
    BuildContext context, {
    required VoidCallback onPick,
    required Widget child,
  }) {
    final r = BorderRadius.circular(T.rChip);
    return Material(
      color: Colors.transparent,
      borderRadius: r,
      child: InkWell(
        borderRadius: r,
        onTap: () {
          Navigator.pop(context); // 选完即收弹层,切换在后台生效
          onPick();
        },
        child: child,
      ),
    );
  }

  Widget _modelChip(BuildContext context, Map<String, String> m, bool on) {
    final cs = Theme.of(context).colorScheme;
    final cw = c.modelCw[m['id']]; // 与底部 token 用量同源同格式(fmtTok)
    return _pickChip(
      context,
      onPick: () => c.pickModel(m['id']!),
      child: AnimatedContainer(
        duration: T.durFast,
        curve: T.curve,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: on
              ? cs.primary.withValues(alpha: 0.14)
              : context.palette.fillSubtle,
          borderRadius: BorderRadius.circular(T.rChip),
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
                color: on ? cs.onSurface : cs.onSurface.withValues(alpha: 0.85),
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
    );
  }

  Widget _thinkChip(BuildContext context, String level, bool on) {
    final cs = Theme.of(context).colorScheme;
    return _pickChip(
      context,
      onPick: () => c.pickThink(level),
      child: AnimatedContainer(
        duration: T.durFast,
        curve: T.curve,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: on
              ? cs.secondary.withValues(alpha: 0.18)
              : context.palette.fillSubtle,
          borderRadius: BorderRadius.circular(T.rChip),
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
