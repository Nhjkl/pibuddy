import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../chat_controller.dart';
import '../scripts.dart';
import '../util.dart';
import '../tokens.dart';

import 'dialogs.dart';
import 'radial_menu.dart';

part 'script_manage_sheet.dart';
part 'script_manage_parts.dart';
part 'script_outputs_parts.dart';
part 'script_outputs_sheet.dart';
part 'script_param_sheet.dart';
part 'script_run_sheet.dart';
part 'script_run_sheet_parts.dart';
part 'script_sheets.dart';
part 'step_logs.dart';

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
  final _host = RadialMenuHost();

  @override
  void dispose() {
    _host.dispose();
    super.dispose();
  }

  void _open() {
    final c = widget.c;
    final sc = c.scripts;
    _host.open(
      context,
      centerIcon: Icons.close,
      centerTooltip: '关闭菜单',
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
              final api = c.api;
              final run = sc.runningOf(s);
              if (api != null && run != null) sc.stop(api, run.id);
            },
          ),
      ],
      // 跨工作区仍在跑的运行：▷ 已随 anyRunning 转圈（scripts.dart），这里补
      // 停止入口，不然切走工作区后就没法停了
      for (final r in sc.activeRuns)
        if (sc.byId(r.scriptId) == null)
          RadialAction(
            icon: Icons.stop_rounded,
            label: '停止「${r.title}」',
            color: p.danger,
            onTap: () {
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
            showManageSheet(context, c);
          },
        ),
        // AI 忙时禁用(整体变淡、点了无响应)
        RadialAction(
          icon: Icons.auto_awesome_outlined,
          label: '让 AI 补齐缺失的按钮',
          color: cs.primary,
          compact: true,
          key: const ValueKey('menu-让 AI 补齐'),
          onTap: c.busy
              ? null
              : () {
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
          skewMs; // 与浮条/管理页同源钟差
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
        if (sc.disabled) {
          return const SizedBox.shrink(); // 服务端 PIBUDDY_DISABLE_SCRIPTS:整个入口藏起来
        }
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
  return showSheet(
    context,
    builder: (ctx) => ListenableBuilder(
      // c:scripts_changed 重拉/切工作区;sc:运行中每秒刷耗时
      listenable: Listenable.merge([c, c.scripts]),
      builder: (ctx, _) => _ManageSheet(c: c, pageContext: context),
    ),
  );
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
    final ok = await confirmDialog(
      context,
      title: '执行「${s.title}」',
      action: '执行',
      destructive: false,
      barrierColor: T.barrier,
      contentWidget: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(s.confirm),
          // 将用的参数一并亮出来：跑什么心里有数（评审：确认框只显示命令名）
          if (s.params.isNotEmpty) ..._confirmParamRows(context, s, args),
          const SizedBox(height: 8),
          Text(
            s.file,
            style: TextStyle(
              fontSize: T.fsMicro,
              color: context.palette.thinking,
            ),
          ),
        ],
      ),
    );
    if (ok != true) return;
  }
  try {
    await sc.start(api, c.cwdPath, s, args);
  } on ScriptException catch (e) {
    if (!context.mounted) return;
    if (e.runId != null) return showScriptRunSheet(context, c, e.runId!);
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(e.message)));
  }
}

/// 确认框的参数行(name: value,空值显示「(默认)」)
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
  return showSheet<List<String>>(
    context,
    maxH: .7,
    builder: (_) => _ParamSheet(s: s, last: last),
  );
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
  await showSheet(
    context,
    maxH: .72,
    builder: (ctx) => SafeArea(
      // 条目多/视口矮时（桌面 800×600、小屏）限高滚动，防 Column 溢出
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

/// 产物历史面板:服务端跑完落盘的索引(跨重启在),按运行分组、点文件走浏览器下载。
/// 运行卡上的产物 chips 只属于当次运行;这里解决「重启/切走后产物找不到了」。
Future<void> showOutputsSheet(BuildContext context, ChatController c) {
  return showSheet(context, maxH: .78, builder: (_) => _OutputsSheet(c: c));
}

/// 运行卡:状态 + 计时 / 步骤 chip / 日志(reverse 列表自动贴底)/ 产物 / 停止·重连·交给 AI
Future<void> showScriptRunSheet(
  BuildContext context,
  ChatController c,
  String runId,
) {
  return showSheet(
    context,
    maxH: .78,
    builder: (_) => ListenableBuilder(
      listenable: c,
      builder: (_, _) => _RunSheet(c: c, runId: runId),
    ),
  );
}
