import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../chat_controller.dart';
import '../scripts.dart';
import '../tokens.dart';

import 'radial_menu.dart';

/// 弹层遮罩：统一 60% 黑（默认 black54 偏浅，压深一层更有模态感；评审 2026-12-08）
const Color kModalBarrier = Color(0x99000000);

/// 底行 + 键左侧的 ▷ 钮(.agents/scripts 项目快捷按钮的唯一入口):
/// 点开在上方弹出纵向栈菜单(与底行 + 键同一套浮动菜单),列出本项目的按钮,
/// 下面跟「管理 / 让 AI 补齐 / 自定义 / 刷新」;空项目也显示,菜单里只有「让 AI 生成」。
/// 有按钮在运行时图标换成转圈,最近一次失败留红点;没连上服务时不显示。
/// 点运行类按钮 → 参数表单 → 确认 → 运行卡(步骤/日志/产物/停止);管理里改/删都交给 AI。
class ScriptButton extends StatefulWidget {
  final ChatController c;
  const ScriptButton(this.c, {super.key});

  @override
  State<ScriptButton> createState() => _ScriptButtonState();
}

class _ScriptButtonState extends State<ScriptButton> {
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
    final c = widget.c;
    final sc = c.scripts;
    _menu = openRadialMenu(
      context: context,
      center: box.localToGlobal(box.size.center(Offset.zero)),
      centerIcon: Icons.close,
      centerTooltip: '关闭菜单',
      onClosed: () => _menu = null,
      listenable: sc, // 菜单活状态:运行耗时/状态/按钮列表变化实时重建
      actionsBuilder: () => _actions(context, c),
    );
  }

  // 菜单项:本项目的按钮(运行中带耗时+停止入口),下面跟管理/AI 项/刷新
  List<RadialAction> _actions(BuildContext context, ChatController c) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final sc = c.scripts;
    final has = sc.scripts.isNotEmpty;
    return [
      for (final s in sc.scripts) ...[
        // 本项目的按钮:运行中带耗时,一眼看出状态
        RadialAction(
          icon: _iconFor(s),
          label: _menuLabel(sc, s, c.serverSkewMs),
          color: s.isOpen ? p.tool : (s.isSend ? p.thinking : p.accent),
          onTap: () {
            _close();
            tapScript(context, c, s);
          },
        ),
        // 运行中的按钮紧跟停止入口,不用进运行卡
        if (sc.runningOf(s) != null)
          RadialAction(
            icon: Icons.stop_rounded,
            label: '停止「${s.title}」',
            color: p.danger,
            onTap: () {
              _close();
              final api = c.api;
              final run = sc.runningOf(s);
              if (api != null && run != null) sc.stop(api, run.id);
            },
          ),
      ],
      // 跨工作区仍在跑的运行：▷ 已随 anyRunning 转圈（scripts.dart），这里补
      // 停止入口，不然切走工作区后就没法停了（PROJECT_MEMORY review #9）
      for (final r in sc.activeRuns)
        if (sc.byId(r.scriptId) == null)
          RadialAction(
            icon: Icons.stop_rounded,
            label: '停止「${r.title}」',
            color: p.danger,
            onTap: () {
              _close();
              final api = c.api;
              if (api != null) sc.stop(api, r.id);
            },
          ),
      if (has) ...[
        // 信息架构:脚本胶囊是主视觉,管理类固定项全部收进栈底图标条(compact)
        RadialAction(
          icon: Icons.tune_rounded,
          label: '管理按钮',
          color: cs.onSurfaceVariant,
          dividedAbove: true,
          compact: true,
          key: const ValueKey('menu-管理按钮'),
          onTap: () {
            _close();
            showManageSheet(context, c);
          },
        ),
        // AI 忙时禁用(整体变淡、点了无响应),不再点了才提示
        RadialAction(
          icon: Icons.auto_awesome_outlined,
          label: '让 AI 补齐缺失的按钮',
          color: cs.primary,
          compact: true,
          key: const ValueKey('menu-让 AI 补齐'),
          onTap: c.busy
              ? null
              : () {
                  _close();
                  _generate(regenerate: true);
                },
        ),
        RadialAction(
          icon: Icons.edit_outlined,
          label: '自定义一个按钮',
          color: cs.onSurfaceVariant,
          compact: true,
          key: const ValueKey('menu-自定义'),
          onTap: () {
            _close();
            _prefill(c, '加一个项目按钮:');
          },
        ),
      ] else
        RadialAction(
          icon: Icons.auto_awesome_outlined,
          label: '让 AI 生成项目按钮',
          color: cs.primary,
          onTap: c.busy
              ? null
              : () {
                  _close();
                  _generate();
                },
        ),
      // 产物历史不依赖当前还有没有按钮:按钮删了,跑出来的产物也该能找到
      RadialAction(
        icon: Icons.inventory_2_outlined,
        label: '产物下载',
        color: cs.onSurfaceVariant,
        compact: true,
        key: const ValueKey('menu-产物下载'),
        onTap: () {
          _close();
          showOutputsSheet(context, c);
        },
      ),
      RadialAction(
        icon: Icons.refresh_rounded,
        label: '刷新',
        color: cs.onSurfaceVariant,
        compact: true,
        key: const ValueKey('menu-刷新'),
        onTap: () {
          _close();
          sc.refresh(c.api, c.cwdPath, force: true);
        },
      ),
    ];
  }

  // 生成/补齐都是把服务端预置提示词当普通消息发进当前会话;AI 忙时提示稍后再点
  void _generate({bool regenerate = false}) {
    final c = widget.c;
    if (c.busy) {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(const SnackBar(content: Text('AI 正在运行,稍后再试')));
      return;
    }
    c.generateScripts(regenerate: regenerate);
  }

  static String _menuLabel(ScriptController sc, PbScript s, int skewMs) {
    final run = sc.runningOf(s) ?? sc.lastRunOf(s);
    if (run == null) return s.title;
    if (run.running) {
      final ms =
          DateTime.now().millisecondsSinceEpoch -
          run.startedAt +
          skewMs; // 与浮条/管理页同源钟差(review #8)
      return '${s.title} · ${fmtMs(ms < 0 ? 0 : ms)}';
    }
    if (run.state == 'aborted') return s.title;
    return run.ok ? s.title : '${s.title} · 上次失败';
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final cs = Theme.of(context).colorScheme;
    if (widget.c.api == null) return const SizedBox.shrink(); // 没连上服务:没有入口
    return ListenableBuilder(
      listenable: widget.c, // 列表/运行态变化经 ChatController 通知
      builder: (context, _) {
        final sc = widget.c.scripts;
        if (sc.disabled) return const SizedBox.shrink(); // 服务端 PIBUDDY_DISABLE_SCRIPTS:整个入口藏起来
        final running = sc.anyRunning;
        final failed = sc.scripts.any((s) {
          final r = sc.lastRunOf(s);
          return r != null && !r.running && !r.ok && r.state != 'aborted';
        });
        final dim = sc.scripts.isEmpty;
        // 转圈也占 26×26 居中:钮内可用空间 44-9×2=26,小于它的内容会贴左上导致不居中
        final Widget glyph = running
            ? SizedBox(
                width: 26,
                height: 26,
                child: Center(
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: p.accent,
                    ),
                  ),
                ),
              )
            : Icon(
                Icons.playlist_play_rounded,
                size: 26,
                color: dim
                    ? cs.onSurfaceVariant.withValues(alpha: .55)
                    : cs.onSurfaceVariant,
              );
        return Material(
          color: p.fillSubtle,
          borderRadius: BorderRadius.circular(T.rChip),
          child: InkWell(
            key: const ValueKey('script-button'),
            onTap: _open,
            borderRadius: BorderRadius.circular(T.rChip),
            child: Semantics(
              // 显式 button + 状态进 label:运行中图标换转圈后,读屏仍按按钮播报(a11y 评审)
              button: true,
              excludeSemantics: true,
              label: running
                  ? '项目快捷按钮,有任务在运行'
                  : dim
                  ? '项目快捷按钮,还没生成,点开让 AI 生成'
                  : '项目快捷按钮',
              child: Tooltip(
                message: dim ? '项目快捷按钮(还没生成,点开让 AI 生成)' : '项目快捷按钮',
                child: ConstrainedBox(
                  // 底行按钮热区统一 44(input-polish 定值),图标比 + 键小一档
                  constraints: const BoxConstraints(
                    minWidth: 44,
                    minHeight: 44,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(9),
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        glyph,
                        if (failed && !running)
                          Positioned(
                            right: -1,
                            top: -1,
                            child: Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                color: p.danger,
                                shape: BoxShape.circle,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

IconData _iconFor(PbScript s) {
  if (s.isOpen) return Icons.open_in_new_rounded;
  if (s.isSend) return Icons.auto_awesome_outlined;
  return s.long ? Icons.bolt_rounded : Icons.play_arrow_rounded;
}

/// 管理页:列出本项目全部按钮,按 @group 分组,≥8 个出搜索框;
/// 运行中实时耗时,跑过的显示上次结果;点卡片进「改 / 删 / 带参数运行」菜单。
Future<void> showManageSheet(BuildContext context, ChatController c) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    barrierColor: kModalBarrier,
    builder: (ctx) => ListenableBuilder(
      // c:scripts_changed 重拉/切工作区;sc:运行中每秒刷耗时
      listenable: Listenable.merge([c, c.scripts]),
      builder: (ctx, _) => _ManageSheet(c: c, pageContext: context),
    ),
  );
}

class _ManageSheet extends StatefulWidget {
  final ChatController c;

  /// 打开管理页时的页面 context:二级菜单必须挂在页面上——
  /// 弹层自己的 context 随 pop 卸载,二级菜单里读 MediaQuery 直接崩
  /// (「带参数运行」「最近一次运行」曾因此必崩,review 2026-12-08 #1)
  final BuildContext pageContext;
  const _ManageSheet({required this.c, required this.pageContext});
  @override
  State<_ManageSheet> createState() => _ManageSheetState();
}

class _ManageSheetState extends State<_ManageSheet> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final sc = widget.c.scripts;
    final all = sc.scripts;
    final q = _q.trim().toLowerCase();
    final list = q.isEmpty
        ? all
        : all
              .where(
                (s) => '${s.title} ${s.desc} ${s.group} ${s.file}'
                    .toLowerCase()
                    .contains(q),
              )
              .toList();
    // 分组:按 @group 首次出现顺序,未分组的归「其它」;整体只有一组时省组头
    final order = <String>[];
    final byGroup = <String, List<PbScript>>{};
    for (final s in list) {
      final g = s.group.isEmpty ? '其它' : s.group;
      if (!byGroup.containsKey(g)) {
        byGroup[g] = [];
        order.add(g);
      }
      byGroup[g]!.add(s);
    }
    final showHeaders =
        order.length > 1 || (order.length == 1 && order.first != '其它');
    // 双列卡宽:屏宽 - 左右 16×2 - 列间 8
    final cardW = (MediaQuery.sizeOf(context).width - 32 - 8) / 2;
    return SafeArea(
      child: ConstrainedBox(
        // 按钮多时限高滚动,不再 Column 溢出
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.72,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '管理按钮',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                        Text(
                          all.isEmpty
                              ? '还没有任何按钮'
                              : '${all.length} 个 · 改 / 删交给 AI',
                          style: TextStyle(
                            fontSize: T.fsMicro,
                            color: p.thinking,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (all.isNotEmpty)
                    IconButton(
                      tooltip: '重新扫描',
                      icon: const Icon(Icons.refresh_rounded, size: 20),
                      onPressed: () => sc.refresh(
                        widget.c.api,
                        widget.c.cwdPath,
                        force: true,
                      ),
                    ),
                ],
              ),
            ),
            if (all.length >= 8)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                child: TextField(
                  onChanged: (v) => setState(() => _q = v),
                  style: const TextStyle(fontSize: T.fsBody),
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: const Icon(Icons.search_rounded, size: 18),
                    hintText: '搜索按钮…',
                    hintStyle: TextStyle(
                      fontSize: T.fsMicro,
                      color: p.thinking,
                    ),
                    filled: true,
                    fillColor: p.codeBg,
                    contentPadding: const EdgeInsets.symmetric(vertical: 10),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(T.rInner),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
            if (all.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
                child: Column(
                  children: [
                    Icon(Icons.widgets_outlined, size: 32, color: p.thinking),
                    const SizedBox(height: 8),
                    Text(
                      '本项目还没有快捷按钮',
                      style: const TextStyle(fontSize: T.fsBody),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.tonalIcon(
                      onPressed: sc.generatePrompt.isEmpty
                          ? null
                          : () {
                              Navigator.pop(context);
                              widget.c.input.text = sc.generatePrompt;
                              widget.c.send();
                            },
                      icon: const Icon(Icons.auto_awesome_rounded, size: 16),
                      label: const Text('让 AI 按规范生成'),
                    ),
                  ],
                ),
              )
            else
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.only(bottom: 8),
                  children: [
                    for (final g in order) ...[
                      if (showHeaders)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
                          child: Text(
                            g,
                            style: TextStyle(
                              fontSize: T.fsMicro,
                              fontWeight: FontWeight.w700,
                              color: p.thinking,
                            ),
                          ),
                        ),
                      // 双列卡片:一屏看得下更多按钮(原型拍板 b);组头下方空 4 再排
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final s in byGroup[g]!) _card(s, cardW),
                          ],
                        ),
                      ),
                    ],
                    if (list.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          '没有匹配「$_q」的按钮',
                          style: TextStyle(
                            fontSize: T.fsMicro,
                            color: p.thinking,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 双列管理卡(原型 manage-sheet b):类型图标+标题 / 标签行 / 底部状态+行内快捷钮。
  /// 点卡体进操作菜单(带参数跑、改、删、最近一次、复制路径),行内钮直达高频动作。
  Widget _card(PbScript s, double w) {
    final p = context.palette;
    final sc = widget.c.scripts;
    final running = sc.runningOf(s);
    final last = sc.lastRunOf(s);
    final iconColor = s.isOpen ? p.tool : (s.isSend ? p.thinking : p.accent);
    void closeThen(void Function(BuildContext page) go) {
      Navigator.pop(context);
      final page = widget.pageContext; // 二级页挂页面 context,弹层即将卸载
      if (!page.mounted) return;
      go(page);
    }

    Widget act(IconData i, String sem, Color c, VoidCallback on) => Semantics(
          button: true,
          label: sem,
          excludeSemantics: true,
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: on,
            child: SizedBox(width: 30, height: 30, child: Icon(i, size: 15, color: c)),
          ),
        );

    return SizedBox(
      width: w,
      child: Material(
        color: p.fillSubtle,
        borderRadius: BorderRadius.circular(T.rCard),
        child: InkWell(
          borderRadius: BorderRadius.circular(T.rCard),
          onTap: () => closeThen((page) => showScriptMenu(page, widget.c, s)),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(_iconFor(s), size: 16, color: iconColor),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        s.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: T.fsLabel,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(spacing: 4, runSpacing: 4, children: _tags(s)),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(child: _status(running, last)),
                    act(
                      Icons.play_arrow_rounded,
                      '运行 ${s.title}',
                      iconColor,
                      () => closeThen((page) => tapScript(page, widget.c, s)),
                    ),
                    act(
                      Icons.edit_outlined,
                      '修改按钮 ${s.title}',
                      p.tool,
                      () => closeThen(
                        (_) => _prefill(
                          widget.c,
                          '请修改项目快捷按钮「${s.title}」(脚本 ${s.file}):',
                        ),
                      ),
                    ),
                    act(
                      Icons.delete_outline_rounded,
                      '删除按钮 ${s.title}',
                      p.danger,
                      () => closeThen(
                        (_) => _prefill(
                          widget.c,
                          '请删除项目快捷按钮「${s.title}」及脚本文件 ${s.file}。',
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 标签行:类型 / 需确认(信息性,用 fsMicro 警示色)/ 参数数 / 产物数
  List<Widget> _tags(PbScript s) {
    final p = context.palette;
    Widget tag(String t, {Color? c, Color? bc, bool info = false}) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: bc ?? p.hairline),
          ),
          child: Text(
            t,
            style: TextStyle(
              fontSize: info ? T.fsMicro : T.fsMicroDecor,
              color: c ?? p.microInk,
            ),
          ),
        );
    return [
      tag(s.isRun ? '运行' : s.isSend ? '发送' : '打开'),
      if (s.confirm.isNotEmpty)
        tag('需确认', c: p.warn, bc: p.warn.withValues(alpha: .4), info: true),
      if (s.params.isNotEmpty) tag('${s.params.length} 参数'),
      if (s.outputs.isNotEmpty) tag('产物 ${s.outputs.length}'),
    ];
  }

  /// 卡底状态:运行中小圆点(拍板:不描边不耗时)/ 上次结果+相对时间 / —
  Widget _status(ScriptRun? running, ScriptRun? last) {
    final p = context.palette;
    if (running != null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: p.accent, shape: BoxShape.circle),
          ),
          const SizedBox(width: 5),
          Text(
            '运行中',
            style: TextStyle(fontSize: T.fsMicro, color: p.accent),
          ),
        ],
      );
    }
    if (last != null) {
      final ok = last.ok;
      final icon = ok
          ? Icons.check_rounded
          : last.state == 'aborted'
              ? Icons.stop_circle_outlined
              : Icons.error_outline_rounded;
      final c = ok ? p.success : (last.state == 'aborted' ? p.thinking : p.danger);
      final t = last.endedAt > 0 ? last.endedAt : last.startedAt;
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: c),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              _ago(t, widget.c.serverSkewMs),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: T.fsMicro, color: c),
            ),
          ),
        ],
      );
    }
    return Text('—', style: TextStyle(fontSize: T.fsMicro, color: p.microInk));
  }
}

/// 点按钮的唯一入口:运行中 → 看运行卡;需参数 → 表单;需确认 → 对话框;然后启动。
/// 启动后不自动开运行卡:顶部浮条接管进度,结束有回执,聊天不被打断。
/// [forceForm] 强制弹参数表单(管理页「带参数运行」用,改参数重跑)。
Future<void> tapScript(
  BuildContext context,
  ChatController c,
  PbScript s, {
  bool forceForm = false,
}) async {
  final api = c.api;
  if (api == null) return;
  final sc = c.scripts;
  final running = sc.runningOf(s);
  if (running != null) return showScriptRunSheet(context, c, running.id);

  if (s.isOpen) {
    final uri = Uri.tryParse(s.open);
    if (uri != null) await launchUrl(uri, mode: LaunchMode.externalApplication);
    return;
  }
  if (s.isSend) {
    if (s.prompt.isEmpty) return;
    c.input.text = s.prompt;
    await c.send();
    return;
  }

  // 参数全有默认值(选项/默认)→ 直接用默认跑,不弹表单;要改参数走「带参数运行」
  final skippable = s.params.every(
    (p) => p.choices.isNotEmpty || p.hasDefault,
  ); // [] 空默认也算
  var args = <String>[];
  if (s.params.isNotEmpty && (forceForm || !skippable)) {
    args =
        await showParamSheet(context, s, last: sc.lastParams[s.id]) ??
        <String>[];
    if (args.isEmpty) return;
  } else if (s.params.isNotEmpty) {
    args = [
      for (final p in s.params)
        p.choices.isEmpty
            ? p.defaultValue
            : p.choices.contains(p.defaultValue)
            ? p.defaultValue
            : p.choices.first,
    ];
  }
  if (s.confirm.isNotEmpty) {
    if (!context.mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      barrierColor: kModalBarrier,
      builder: (ctx) => AlertDialog(
        title: Text('执行「${s.title}」'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(s.confirm),
            if (!sc.trusted) ...[
              const SizedBox(height: 8),
              Text(
                '此目录还没加入信任,首次运行请先确认脚本内容。',
                style: TextStyle(
                  fontSize: T.fsLabel,
                  color: ctx.palette.thinking,
                ),
              ),
            ],
            // 将用的参数一并亮出来：跑什么心里有数（评审：确认框只显示命令名）
            if (s.params.isNotEmpty) ..._confirmParamRows(ctx, s, args),
            const SizedBox(height: 8),
            Text(
              s.file,
              style: TextStyle(
                fontSize: T.fsMicro,
                color: ctx.palette.thinking,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('执行'),
          ),
        ],
      ),
    );
    if (ok != true) return;
  } else if (!sc.trusted) {
    // 信任门客户端侧:服务端对未信任目录一律要 confirm(硬门禁),这里把确认提前做到位——
    // 没 @confirm 的按钮也不能点了就跑。「信任此项目」写 trust.json,以后不再问
    if (!context.mounted) return;
    final choice = await showDialog<String>(
      context: context,
      barrierColor: kModalBarrier,
      builder: (ctx) => AlertDialog(
        title: Text('执行「${s.title}」'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('此目录还没加入信任。运行前建议先看一眼脚本内容;信任后这个项目不再弹确认。'),
            if (s.params.isNotEmpty) ..._confirmParamRows(ctx, s, args),
            const SizedBox(height: 8),
            Text(
              s.file,
              style: TextStyle(
                fontSize: T.fsMicro,
                color: ctx.palette.thinking,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'once'),
            child: const Text('仅运行一次'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'trust'),
            child: const Text('信任此项目'),
          ),
        ],
      ),
    );
    if (choice == null) return;
    if (choice == 'trust') {
      try {
        await sc.trustCurrent(api, c.cwdPath);
      } catch (_) {} // 写失败也放行本次:服务端门禁还在,下次再问
    }
  }
  try {
    await sc.start(api, c.cwdPath, s, args, confirmed: true);
  } on ScriptException catch (e) {
    if (!context.mounted) return;
    if (e.runId != null) return showScriptRunSheet(context, c, e.runId!);
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(e.message)));
  }
}

/// 确认框/信任框共用的参数行(name: value,空值显示「(默认)」)
List<Widget> _confirmParamRows(
  BuildContext ctx,
  PbScript s,
  List<String> args,
) => [
  const SizedBox(height: 8),
  for (var i = 0; i < s.params.length; i++)
    Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${s.params[i].name}:',
            style: const TextStyle(
              fontSize: T.fsLabel,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              i < args.length && args[i].trim().isNotEmpty ? args[i] : '(默认)',
              style: TextStyle(
                fontSize: T.fsLabel,
                color: ctx.palette.thinking,
              ),
            ),
          ),
        ],
      ),
    ),
];

/// 参数表单:按声明顺序;choices → 分段选择,否则文本框(helper = 说明 · 默认);
/// [last] 上次填的值,优先于默认值预填
Future<List<String>?> showParamSheet(
  BuildContext context,
  PbScript s, {
  List<String>? last,
}) {
  return showModalBottomSheet<List<String>>(
    context: context,
    showDragHandle: true,
    barrierColor: kModalBarrier,
    isScrollControlled: true,
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * .7,
    ),
    builder: (_) => _ParamSheet(s: s, last: last),
  );
}

class _ParamSheet extends StatefulWidget {
  final PbScript s;
  final List<String>? last;
  const _ParamSheet({required this.s, this.last});
  @override
  State<_ParamSheet> createState() => _ParamSheetState();
}

class _ParamSheetState extends State<_ParamSheet> {
  late List<TextEditingController> _ctl;
  late List<String?> _picked;

  @override
  void initState() {
    super.initState();
    final last = widget.last;
    String lastOf(int i, String fallback) {
      if (last == null || i >= last.length || last[i].trim().isEmpty) return fallback;
      return last[i].trim();
    }

    _ctl = [
      for (var i = 0; i < widget.s.params.length; i++)
        TextEditingController(
          text: widget.s.params[i].choices.isEmpty
              ? lastOf(i, widget.s.params[i].defaultValue)
              : '',
        ),
    ];
    _picked = [
      for (var i = 0; i < widget.s.params.length; i++)
        widget.s.params[i].choices.contains(lastOf(i, ''))
            ? lastOf(i, '')
            : widget.s.params[i].choices.contains(
                widget.s.params[i].defaultValue,
              )
            ? widget.s.params[i].defaultValue
            : null,
    ];
  }

  @override
  void dispose() {
    for (final t in _ctl) {
      t.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final s = widget.s;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        16,
        0,
        16,
        MediaQuery.viewInsetsOf(context).bottom + 16,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(_iconFor(s), size: 16, color: p.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  s.title,
                  style: TextStyle(
                    fontSize: T.fsBody,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          for (var i = 0; i < s.params.length; i++) ...[
            if (i > 0) const SizedBox(height: 12),
            _field(context, s.params[i], i),
          ],
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: () {
              final args = <String>[];
              for (var i = 0; i < s.params.length; i++) {
                final prm = s.params[i];
                args.add(
                  prm.choices.isEmpty
                      ? _ctl[i].text.trim()
                      // 与渲染一致(:624 选中态)和 skippable 同款 fallback:choices 无默认时提交第一项而不是空串(review #2)
                      : (_picked[i] ??
                            (prm.choices.contains(prm.defaultValue)
                                ? prm.defaultValue
                                : prm.choices.first)),
                );
              }
              Navigator.pop(context, args);
            },
            icon: const Icon(Icons.play_arrow_rounded, size: 18),
            label: Text(s.confirm.isNotEmpty ? '下一步' : '运行'),
          ),
        ],
      ),
    );
  }

  Widget _field(BuildContext context, PbParam prm, int i) {
    final p = context.palette;
    final label = '${prm.name}${prm.required ? ' *' : ''}';
    if (prm.choices.isNotEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(fontSize: T.fsLabel, fontWeight: FontWeight.w600),
          ),
          if (prm.desc.isNotEmpty)
            Text(
              prm.desc,
              style: TextStyle(fontSize: T.fsMicro, color: p.thinking),
            ),
          const SizedBox(height: 6),
          SegmentedButton<String>(
            segments: [
              for (final ch in prm.choices)
                ButtonSegment(value: ch, label: Text(ch)),
            ],
            selected: {_picked[i] ?? prm.choices.first},
            showSelectedIcon: false,
            onSelectionChanged: (set) => setState(() => _picked[i] = set.first),
          ),
        ],
      );
    }
    return TextField(
      controller: _ctl[i],
      decoration: InputDecoration(
        labelText: label,
        helperText: [
          prm.desc,
          if (prm.hasDefault)
            '默认:${prm.defaultValue.isEmpty ? '(空)' : prm.defaultValue}',
        ].where((x) => x.isNotEmpty).join(' · '),
        helperMaxLines: 2,
        isDense: true,
      ),
    );
  }
}

void _prefill(ChatController c, String text) {
  c.input.text = text;
  c.input.selection = TextSelection.collapsed(offset: text.length);
}

/// 失败回执的修复提示词(运行卡「交给 AI」/ 结束 toast 共用)
String scriptFailPrompt(ChatController c, ScriptRun r) {
  final script = c.scripts.byId(r.scriptId);
  final lastLine = r.lines.isEmpty ? '' : r.lines.last.line;
  return '按钮「${r.title}」运行失败(${stateLabel(r)}),完整日志在 ${r.logFile}'
      '${script == null ? '' : ',脚本 ${script.file}'},最后一行输出:\n$lastLine\n请分析原因并修复脚本。';
}

/// 失败一键交给 AI:填提示词并发送(chat_screen 结束 toast 也用)
void scriptHandToAi(ChatController c, ScriptRun r) {
  _prefill(c, scriptFailPrompt(c, r));
  c.send();
}

/// 长按按钮:改 / 删 / 看最近日志 / 复制路径(改与删都是把要求交给 AI,脚本由 AI 维护)
Future<void> showScriptMenu(
  BuildContext context,
  ChatController c,
  PbScript s,
) async {
  final p = context.palette;
  final last = c.scripts.runningOf(s) ?? c.scripts.lastRunOf(s);
  await showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    barrierColor: kModalBarrier,
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * .72,
    ),
    builder: (ctx) => SafeArea(
      // 条目多/视口矮时（桌面 800×600、小屏）限高滚动，不再 Column 溢出
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                s.title,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: Text(
                s.file,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: T.fsMicro,
                  fontFamily: 'monospace',
                ),
              ),
            ),
            if (s.isRun && s.params.isNotEmpty && last == null)
              ListTile(
                leading: Icon(Icons.tune_rounded, color: p.accent),
                title: const Text('带参数运行'),
                subtitle: const Text('修改参数后再跑'),
                onTap: () {
                  Navigator.pop(ctx);
                  tapScript(context, c, s, forceForm: true);
                },
              ),
            if (s.isRun)
              ListTile(
                leading: Icon(Icons.edit_outlined, color: p.tool),
                title: const Text('改这个按钮'),
                subtitle: const Text('告诉 AI 要改什么'),
                onTap: () {
                  Navigator.pop(ctx);
                  _prefill(c, '请修改项目快捷按钮「${s.title}」(脚本 ${s.file}):');
                },
              ),
            ListTile(
              leading: Icon(Icons.delete_outline_rounded, color: p.danger),
              title: const Text('删掉这个按钮'),
              onTap: () {
                Navigator.pop(ctx);
                _prefill(c, '请删除项目快捷按钮「${s.title}」及脚本文件 ${s.file}。');
              },
            ),
            if (last != null)
              ListTile(
                leading: Icon(Icons.receipt_long_outlined, color: p.thinking),
                title: Text(last.running ? '查看运行' : '最近一次运行'),
                subtitle: Text(
                  last.running
                      ? '运行中'
                      : '${stateLabel(last)} · ${last.logFile}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  showScriptRunSheet(context, c, last.id);
                },
              ),
            ListTile(
              leading: Icon(Icons.copy_rounded, color: p.thinking),
              title: const Text('复制脚本路径'),
              onTap: () {
                Navigator.pop(ctx);
                Clipboard.setData(ClipboardData(text: s.file));
              },
            ),
          ],
        ),
      ),
    ),
  );
}

String stateLabel(ScriptRun r) {
  switch (r.state) {
    case 'running':
      return '运行中';
    case 'done':
      return '完成';
    case 'failed':
      return '失败${r.code != null ? '(${r.code})' : ''}';
    case 'aborted':
      return '已停止';
    case 'timeout':
      return '超时';
  }
  return r.state;
}

String _fmtMs(int ms) => fmtMs(ms);

String _fmtSize(int n) => n >= 1048576
    ? '${(n / 1048576).toStringAsFixed(1)}M'
    : n >= 1024
    ? '${(n / 1024).toStringAsFixed(0)}K'
    : '${n}B';

String _tailLines(ScriptRun r, int n) =>
    (r.lines.length <= n ? r.lines : r.lines.sublist(r.lines.length - n))
        .map((l) => l.line)
        .join('\n');

String _recStateLabel(String s) {
  switch (s) {
    case 'running':
      return '运行中';
    case 'done':
      return '完成';
    case 'failed':
      return '失败';
    case 'aborted':
      return '已停止';
    case 'timeout':
      return '超时';
    default:
      return s;
  }
}

/// 相对时间;服务端毫秒时间戳,加钟差再算(与浮条/管理页同源,review #8)
String _ago(int serverMs, int skewMs) {
  final d = DateTime.now().millisecondsSinceEpoch + skewMs - serverMs;
  if (d < 60e3) {
    return '刚刚';
  }
  if (d < 3600e3) {
    return '${(d / 60e3).floor()} 分钟前';
  }
  if (d < 86400e3) {
    return '${(d / 3600e3).floor()} 小时前';
  }
  return '${(d / 86400e3).floor()} 天前';
}

/// 产物下载:白名单路由 + token,交给系统浏览器(runtime 卡/产物面板两处共用)
Future<void> _downloadOutput(
  BuildContext context,
  Api? api,
  String cwd,
  RunOutput o,
) async {
  if (api == null) return;
  final u = api.uri('/api/scripts/file', {
    'cwd': cwd,
    'path': o.path,
    'token': api.s.token,
  });
  await launchUrl(u, mode: LaunchMode.externalApplication);
}

/// 产物历史面板:服务端跑完落盘的索引(跨重启在),按运行分组、点文件走浏览器下载。
/// 运行卡上的产物 chips 只属于当次运行;这里解决「重启/切走后产物找不到了」。
Future<void> showOutputsSheet(BuildContext context, ChatController c) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    barrierColor: kModalBarrier,
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * .78,
    ),
    builder: (_) => _OutputsSheet(c: c),
  );
}

class _OutputsSheet extends StatefulWidget {
  final ChatController c;
  const _OutputsSheet({required this.c});
  @override
  State<_OutputsSheet> createState() => _OutputsSheetState();
}

class _OutputsSheetState extends State<_OutputsSheet> {
  late final Future<List<OutputRec>> _future;

  @override
  void initState() {
    super.initState();
    final api = widget.c.api;
    final cwd = widget.c.cwdPath;
    _future = api == null
        ? Future.error(StateError('还没连接服务'))
        : fetchOutputs(api, cwd);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final skew = widget.c.serverSkewMs;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(T.sp4, T.sp2, T.sp4, T.sp4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.only(bottom: T.sp2),
              child: Text(
                '产物下载',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            FutureBuilder<List<OutputRec>>(
              future: _future,
              builder: (ctx, snap) {
                if (snap.connectionState != ConnectionState.done) {
                  return const SizedBox(
                    height: 120,
                    child: Center(child: CircularProgressIndicator()),
                  );
                }
                if (snap.hasError) {
                  return SizedBox(
                    height: 120,
                    child: Center(
                      child: Text(
                        '加载失败,下拉重试或稍后再看',
                        style: TextStyle(
                          color: p.thinking,
                          fontSize: T.fsLabel,
                        ),
                      ),
                    ),
                  );
                }
                final recs = snap.data ?? const <OutputRec>[];
                if (recs.isEmpty) {
                  return SizedBox(
                    height: 120,
                    child: Center(
                      child: Text(
                        '还没有产物记录\n跑带 @output 的按钮后会出现在这里',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: p.thinking,
                          fontSize: T.fsLabel,
                        ),
                      ),
                    ),
                  );
                }
                return Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final rec in recs) ...[
                        Padding(
                          padding: const EdgeInsets.only(
                            top: T.sp2,
                            bottom: T.sp1,
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  rec.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: T.fsLabel,
                                  ),
                                ),
                              ),
                              Text(
                                '${_ago(rec.startedAt, skew)} · ${_recStateLabel(rec.state)}',
                                style: TextStyle(
                                  color: p.thinking,
                                  fontSize: T.fsMicro,
                                ),
                              ),
                            ],
                          ),
                        ),
                        for (final o in rec.outputs)
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              Icons.insert_drive_file_outlined,
                              size: 20,
                              color: o.fresh ? p.success : p.thinking,
                            ),
                            title: Text(
                              '${o.name} · ${_fmtSize(o.size)}',
                              style: const TextStyle(fontSize: T.fsLabel),
                            ),
                            subtitle: o.rel.contains('/')
                                ? Text(
                                    o.rel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: T.fsMicro,
                                      fontFamily: 'monospace',
                                    ),
                                  )
                                : null,
                            trailing: o.exists
                                ? Icon(
                                    Icons.download_rounded,
                                    size: 20,
                                    color: p.accent,
                                  )
                                : Text(
                                    '已不在',
                                    style: TextStyle(
                                      color: p.thinking,
                                      fontSize: T.fsMicro,
                                    ),
                                  ),
                            onTap: o.exists
                                ? () => _downloadOutput(
                                    context,
                                    widget.c.api,
                                    rec.cwd,
                                    o,
                                  )
                                : null,
                          ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// 运行卡:状态 + 计时 / 步骤 chip / 日志(reverse 列表自动贴底)/ 产物 / 停止·重连·交给 AI
Future<void> showScriptRunSheet(
  BuildContext context,
  ChatController c,
  String runId,
) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    barrierColor: kModalBarrier,
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * .78,
    ),
    builder: (_) => ListenableBuilder(
      listenable: c,
      builder: (_, _) => _RunSheet(c: c, runId: runId),
    ),
  );
}

class _RunSheet extends StatefulWidget {
  final ChatController c;
  final String runId;
  const _RunSheet({required this.c, required this.runId});
  @override
  State<_RunSheet> createState() => _RunSheetState();
}

class _RunSheetState extends State<_RunSheet> {
  Timer? _tick;

  ScriptRun? get run => widget.c.scripts[widget.runId];

  // 运行中每秒重建计时;结束停表(幂等,build 里调用)
  void _arm() {
    final running = run?.running == true;
    if (running && _tick == null) {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else if (!running && _tick != null) {
      _tick!.cancel();
      _tick = null;
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final r = run;
    if (r == null) {
      return const SizedBox(height: 120, child: Center(child: Text('运行记录已清理')));
    }
    _arm();
    final running = r.running;
    final elapsed = running
        ? DateTime.now().millisecondsSinceEpoch -
              r.startedAt +
              widget.c.serverSkewMs
        : r.ms;
    final color = running
        ? p.accent
        : r.ok
        ? p.success
        : r.state == 'aborted'
        ? p.thinking
        : p.danger;
    final api = widget.c.api;
    final script = widget.c.scripts.byId(r.scriptId);
    // 状态行:运行中=状态+实时耗时;结束后附步骤/产物数,一眼看到结果概要
    final statusText = running
        ? '${stateLabel(r)} · ${_fmtMs(elapsed < 0 ? 0 : elapsed)}'
        : [
            stateLabel(r),
            _fmtMs(r.ms),
            if (r.steps.isNotEmpty) '${r.steps.length} 步',
            if (r.outputs.isNotEmpty) '${r.outputs.length} 产物',
          ].join(' · ');
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        r.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: T.fsBody,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          if (running) ...[
                            SizedBox(
                              width: 10,
                              height: 10,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.5,
                                color: color,
                              ),
                            ),
                            const SizedBox(width: 6),
                          ],
                          Text(
                            statusText,
                            style: TextStyle(fontSize: T.fsMicro, color: color),
                          ),
                          if (running && r.detached)
                            Text(
                              ' · 连接断开,自动重连中',
                              style: TextStyle(
                                fontSize: T.fsMicroDecor,
                                color: p.thinking,
                              ),
                            ),
                          if (r.dropped > 0)
                            Text(
                              ' · 省略 ${r.dropped} 行',
                              style: TextStyle(
                                fontSize: T.fsMicroDecor,
                                color: p.thinking,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (running && api != null)
                  TextButton.icon(
                    onPressed: () => widget.c.scripts.stop(api, r.id),
                    icon: const Icon(Icons.stop_rounded, size: 16),
                    label: const Text('停止'),
                  )
                else
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('关闭'),
                  ),
              ],
            ),
          ),
          if (r.steps.isNotEmpty)
            SizedBox(
              height: 30,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  for (final st in r.steps)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Chip(
                        label: Text(
                          st,
                          style: TextStyle(fontSize: T.fsMicroDecor),
                        ),
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        backgroundColor: p.fillSubtle,
                        side: BorderSide.none,
                      ),
                    ),
                ],
              ),
            ),
          Expanded(
            child: Container(
              margin: const EdgeInsets.fromLTRB(12, 4, 12, 0),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: p.codeBg,
                borderRadius: BorderRadius.circular(T.rInner),
              ),
              child: r.lines.isEmpty && running
                  ? Center(
                      child: Text(
                        '等待输出…',
                        style: TextStyle(
                          fontSize: T.fsMicro,
                          color: p.thinking,
                        ),
                      ),
                    )
                  : !running
                  ? _StepLogs(r: r) // 结束后按 ## 步骤折叠,默认只展开最后一步
                  : ListView.builder(
                      reverse: true,
                      itemCount: r.lines.length,
                      itemBuilder: (_, i) {
                        final l = r.lines[r.lines.length - 1 - i];
                        return SelectableText(
                          l.line,
                          style: TextStyle(
                            fontSize: T.fsMicro,
                            height: 1.35,
                            fontFamily: 'monospace',
                            color: l.s == 'err' ? p.danger : p.tool,
                          ),
                        );
                      },
                    ),
            ),
          ),
          if (r.outputs.isNotEmpty)
            SizedBox(
              height: 40,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                children: [
                  for (final o in r.outputs) ...[
                    ActionChip(
                      avatar: Icon(
                        Icons.attach_file_rounded,
                        size: 14,
                        color: o.fresh ? p.success : p.thinking,
                      ),
                      label: Text(
                        '${o.name} · ${_fmtSize(o.size)}',
                        style: TextStyle(fontSize: T.fsMicro),
                      ),
                      visualDensity: VisualDensity.compact,
                      onPressed: () =>
                          _downloadOutput(context, widget.c.api, r.cwd, o),
                    ),
                    const SizedBox(width: 6),
                  ],
                ],
              ),
            ),
          if (!running && r.error.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  r.error,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: T.fsMicro, color: p.danger),
                ),
              ),
            ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 2, 8, 4),
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 4,
                children: [
                  if (running && r.detached && api != null)
                    TextButton.icon(
                      onPressed: () => widget.c.scripts.attach(api, r),
                      icon: const Icon(Icons.refresh_rounded, size: 16),
                      label: const Text('重连'),
                    ),
                  if (running && r.long && r.port > 0 && api != null)
                    TextButton.icon(
                      onPressed: kIsWeb
                          ? () => launchUrl(
                              Uri.parse(
                                'http://${Uri.parse(api.s.serverUrl).host}:${r.port}',
                              ),
                            )
                          : null,
                      icon: const Icon(Icons.open_in_browser_rounded, size: 16),
                      label: Text(kIsWeb ? '打开 :${r.port}' : '端口 ${r.port}'),
                    ),
                  if (!running && !r.ok && r.state != 'aborted')
                    TextButton.icon(
                      onPressed: () {
                        Navigator.pop(context);
                        _prefill(widget.c, scriptFailPrompt(widget.c, r));
                        widget.c.send();
                      },
                      icon: const Icon(Icons.auto_awesome_outlined, size: 16),
                      label: const Text('交给 AI'),
                    ),
                  if (!running && r.ok && (script?.then.isNotEmpty ?? false))
                    TextButton.icon(
                      onPressed: () {
                        Navigator.pop(context);
                        widget.c.input.text = script!.then;
                        widget.c.send();
                      },
                      icon: const Icon(
                        Icons.chat_bubble_outline_rounded,
                        size: 16,
                      ),
                      label: const Text('告诉 AI'),
                    ),
                  if (r.logFile.isNotEmpty)
                    TextButton.icon(
                      onPressed: () =>
                          Clipboard.setData(ClipboardData(text: r.logFile)),
                      icon: const Icon(Icons.copy_rounded, size: 16),
                      label: const Text('日志路径'),
                    ),
                  if (r.lines.length > 3)
                    TextButton.icon(
                      onPressed: () => Clipboard.setData(
                        ClipboardData(text: _tailLines(r, 50)),
                      ),
                      icon: const Icon(Icons.plagiarism_outlined, size: 16),
                      label: const Text('复制尾部 50 行'),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // 产物下载:服务端按 @output 白名单放行;web 直接下,Android 走浏览器
}

/// 结束后的日志:按 ## 步骤折叠成段(服务端每行带步骤下标 k),默认只展开最后一段;
/// 行没有步骤标记(k 全 -1)时退化为单段「输出」。初始滚到底部。
class _StepLogs extends StatefulWidget {
  final ScriptRun r;
  const _StepLogs({required this.r});
  @override
  State<_StepLogs> createState() => _StepLogsState();
}

class _StepLogsState extends State<_StepLogs> {
  final _ctl = ScrollController();
  // initState 里一次算死分组与默认展开:原来在 build 里 if(_expanded.isEmpty) 会把用户收起的最后一段又弹回(review #6)
  late final List<int> _order;
  late final Map<int, List<RunLine>> _groups;
  late final Set<int> _expanded;

  @override
  void initState() {
    super.initState();
    _order = <int>[];
    _groups = <int, List<RunLine>>{};
    for (final l in widget.r.lines) {
      if (!_groups.containsKey(l.k)) {
        _groups[l.k] = [];
        _order.add(l.k);
      }
      _groups[l.k]!.add(l);
    }
    _expanded = _order.isEmpty ? <int>{} : {_order.last};
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_ctl.hasClients) _ctl.jumpTo(_ctl.position.maxScrollExtent);
    });
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  TextStyle _lineStyle(RunLine l) {
    final p = context.palette;
    return TextStyle(
      fontSize: T.fsMicro,
      height: 1.35,
      fontFamily: 'monospace',
      color: l.s == 'err' ? p.danger : p.tool,
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final r = widget.r;
    if (r.lines.isEmpty) {
      return Center(
        child: Text(
          '无输出',
          style: TextStyle(fontSize: T.fsMicro, color: p.thinking),
        ),
      );
    }
    // builder 化 + 纯 Text:结束态日志可达 MAX_LINES=2000 行,一次性建全部 SelectableText 低端机明显卡
    // (review #11);复制诉求由「复制尾部 50 行」动作承担
    return ListView.builder(
      controller: _ctl,
      itemCount: _order.length,
      itemBuilder: (context, i) {
        final k = _order[i];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              onTap: () => setState(() {
                _expanded.contains(k) ? _expanded.remove(k) : _expanded.add(k);
              }),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    Icon(
                      _expanded.contains(k)
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      size: 14,
                      color: p.thinking,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        k >= 0 && k < r.steps.length ? r.steps[k] : '输出',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: T.fsMicro,
                          fontWeight: FontWeight.w600,
                          color: p.thinking,
                        ),
                      ),
                    ),
                    Text(
                      '${_groups[k]!.length} 行',
                      style: TextStyle(
                        fontSize: T.fsMicroDecor,
                        color: p.thinking,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (_expanded.contains(k))
              for (final l in _groups[k]!) Text(l.line, style: _lineStyle(l)),
          ],
        );
      },
    );
  }
}
