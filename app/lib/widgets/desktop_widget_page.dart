import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../tokens.dart';
import '../util.dart';
import '../widget_sync.dart';
import 'settings_atoms.dart';

// ---------------- 桌面小组件与后台设置页(Android) ----------------

/// 收纳 Android 桌面小组件、后台保活清单与小组件原生诊断,
/// 避免这些平台专属项把设置首页撑成零散卡片。
class DesktopWidgetPage extends StatefulWidget {
  final int initialCount;
  const DesktopWidgetPage({super.key, this.initialCount = 0});

  @override
  State<DesktopWidgetPage> createState() => _DesktopWidgetPageState();
}

class _DesktopWidgetPageState extends State<DesktopWidgetPage> {
  late int _count = widget.initialCount;
  bool _showSteps = false;

  static const _bgSteps = <(String, String)>[
    ('通知权限', '系统设置 → 应用 → PiBuddy → 允许通知（任务完成与决策卡提醒）'),
    ('自启动', '允许自启动，开机后小组件自动拉取最新任务，无需先打开 App'),
    ('后台耗电', '设为「允许后台高耗电」或不限制，息屏后自动刷新才会继续'),
    ('多任务锁定', '在最近任务界面下拉锁定 PiBuddy，避免被系统一键清理'),
  ];

  @override
  void initState() {
    super.initState();
    _reloadCount();
  }

  Future<void> _reloadCount() async {
    final c = await WidgetSync.widgetCount();
    if (mounted && c != _count) setState(() => _count = c);
  }

  Future<void> _addWidget() async {
    final before = await WidgetSync.widgetCount();
    final res = await WidgetSync.requestPin();
    // 稍等系统响应,检查是否已实际落桌(OriginOS 对未上架应用常静默吞掉 requestPin)
    await Future<void>.delayed(const Duration(milliseconds: 500));
    final after = await WidgetSync.widgetCount();
    if (!mounted) return;
    if (after != _count) setState(() => _count = after);
    if (after > before) {
      toast(context, '已添加 PiBuddy 桌面小组件', small: true);
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('添加桌面小组件'),
        content: Text(
          res.requested
              ? '已向桌面发送添加请求。如果桌面没有自动出现（iQOO / OriginOS 会拦截未上架应用的一键加桌），请手动添加：\n\n'
                    '1. 在桌面空白处长按（或双指捏合）→ 点「组件 / 原子组件」\n'
                    '2. 滑到页面最底部 → 点「应用挂件 / 更多组件 / 经典插件」\n'
                    '3. 向下找到「PiBuddy」→ 拖动状态面板到桌面（4×3 显示多条运行，可缩到 4×1）\n\n'
                    '提示：长按桌面上的 PiBuddy 图标，部分系统也会直接出现「微件」入口。'
              : '请从桌面手动添加 PiBuddy 小组件：\n\n'
                    '1. 在桌面空白处长按（或双指捏合）→ 点「组件 / 原子组件」\n'
                    '2. 滑到页面最底部 → 点「应用挂件 / 更多组件 / 经典插件」\n'
                    '3. 找到「PiBuddy」并拖动状态面板到桌面（4×3 显示多条运行，可缩到 4×1）',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  /// 原生小组件没有 adb 可看:后台异常、拉取失败原因都记在原生诊断环形缓冲里,这里取出来展示与复制
  Future<void> _showDiag() async {
    final text = await WidgetSync.diagText();
    if (!mounted) return;
    final empty = text.isEmpty;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('小组件诊断'),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: SelectableText(
              empty ? '暂无诊断记录' : text,
              style: const TextStyle(fontSize: T.fsLabel, height: 1.45),
            ),
          ),
        ),
        actions: [
          if (!empty)
            TextButton(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: text));
                Navigator.pop(ctx);
                toast(context, '已复制小组件诊断日志', small: true);
              },
              child: const Text('复制'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Widget _stepRow(BuildContext context, String title, String desc) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 4, 16, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(width: 42),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: T.fsBody,
                    height: 1.3,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  desc,
                  style: TextStyle(
                    fontSize: T.fsMicro,
                    height: 1.4,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('桌面小组件与后台')),
      body: Container(
        decoration: BoxDecoration(gradient: context.palette.bgGradient),
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
            children: [
              settingsSection(context, '桌面卡片', first: true),
              settingsCard(
                context,
                settingsEntryRow(
                  context,
                  icon: Icons.dashboard_customize_outlined,
                  color: cs.primary,
                  title: _count > 0 ? '再添加一个桌面小组件' : '添加桌面小组件',
                  subtitle: _count > 0
                      ? '支持 4×1–4×3 状态面板：多条运行各占一行，跟随系统深浅色'
                      : '在桌面查看运行态与待决策，点击直达对应会话',
                  trailing: _count > 0
                      ? settingsStatusPill(
                          context,
                          '已添加 $_count 个',
                          color: cs.primary,
                          bg: cs.primary.withValues(alpha: 0.13),
                        )
                      : null,
                  onTap: _addWidget,
                ),
              ),
              settingsCard(
                context,
                Column(
                  children: [
                    settingsEntryRow(
                      context,
                      icon: Icons.notifications_active_outlined,
                      title: '通知与后台保活',
                      subtitle: _showSteps ? '收起清单' : '收不到通知时看这里',
                      trailing: AnimatedRotation(
                        turns: _showSteps ? 0.5 : 0,
                        duration: T.durFast,
                        child: Icon(
                          Icons.expand_more_rounded,
                          size: 20,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      onTap: () => setState(() => _showSteps = !_showSteps),
                    ),
                    if (_showSteps) ...[
                      for (var i = 0; i < _bgSteps.length; i++) ...[
                        settingsHairline(context, indent: 42),
                        _stepRow(context, _bgSteps[i].$1, _bgSteps[i].$2),
                      ],
                      Padding(
                        padding: const EdgeInsets.fromLTRB(42, 0, 16, 12),
                        child: Text(
                          '全部放开后，息屏时卡片约 1～2 分钟自动刷新；亮屏解锁立即刷新。',
                          style: TextStyle(
                            fontSize: T.fsMicro,
                            height: 1.4,
                            color: cs.onSurfaceVariant.withValues(alpha: 0.78),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              settingsSection(context, '排障'),
              settingsCard(
                context,
                settingsEntryRow(
                  context,
                  icon: Icons.bug_report_outlined,
                  title: '小组件诊断',
                  subtitle: '查看并复制刷新失败、后台异常与重连记录',
                  onTap: _showDiag,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
