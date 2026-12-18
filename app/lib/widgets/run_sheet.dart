// 「本轮过程」全屏抽屉(C 形态):折叠条披露符「耗时 ›」的落点,与原地展开形态并存。
// 条与抽屉共用 chips/耗时构造(_runChips/_runTailInfo),计数不漂移;
// 抽屉自持筛选(_filter),列表的 runFilter/runOpen/滚动位置一概不碰
part of 'bubbles.dart';

/// 原地时间轴的绑定入口:_timeline 是 _TranscriptViewState 的扩展方法,抽屉
/// 不依赖扩展接收者,由入口点击处捕获后传入。turns/steers/live 由抽屉 build 时
/// 从控制器现算好再传:抽屉持有的是活数据,不吃打开时刻的旧列表
typedef RunTimelineBuilder = Widget Function(
  BuildContext context, {
  required List<AssistantMsg> turns,
  required List<(int, UserMsg)> steers,
  required bool live,
  String? filter,
  VoidCallback? onClearFilter,
  ValueChanged<int>? onShown,
});

/// 某条用户消息锚定的整轮 run:turns = 它到下一条开新轮的用户消息之间的全部
/// 轮次;steers = 轮内插话 (插入位置, 消息)。与 _buildBlocks 的分组同规则
/// (那里在简洁模式下插话自成一组;抽屉只在详细模式可达,这里不分支)。
/// 抽屉每帧现算:开着的抽屉能看到新落盘的轮次
({List<AssistantMsg> turns, List<(int, UserMsg)> steers}) _runTurnsOf(
  List<ChatItem> items,
  UserMsg user,
) {
  final turns = <AssistantMsg>[];
  final steers = <(int, UserMsg)>[];
  var inRun = false;
  for (final it in items) {
    if (!inRun) {
      if (identical(it, user)) inRun = true;
      continue;
    }
    if (it is AssistantMsg) {
      turns.add(it);
    } else if (it is UserMsg) {
      // 已有轮次时的插话归本轮继续扫;真下一轮/普通消息:run 到此为止
      if (it.steered && turns.isNotEmpty) {
        steers.add((turns.length, it));
      } else {
        break;
      }
    }
  }
  return (turns: turns, steers: steers);
}

/// [user] 是否是转录里末条开新轮的用户消息(轮内插话不算,与 _buildBlocks 的
/// lastUser 预扫同规则):抽屉的 live/尾注活表按它判定
bool _isLastRunUser(List<ChatItem> items, UserMsg user) {
  UserMsg? last;
  var seenTurns = 0;
  for (final it in items) {
    if (it is AssistantMsg) {
      seenTurns++;
    } else if (it is UserMsg && !(it.steered && seenTurns > 0)) {
      last = it;
      seenTurns = 0;
    }
  }
  return identical(last, user);
}

/// 打开「本轮过程」抽屉:88% 屏高(grip 由 showSheet 的拖把承担),列表完全不动。
/// 只锚定 [user] 这条:turns/steers/live 由 build 时现算,开着的抽屉跟随新轮次
Future<void> showRunSheet(
  BuildContext context,
  ChatController c, {
  required UserMsg user,
  required RunTimelineBuilder buildTimeline,
}) {
  return showSheet(
    context,
    maxH: 0.88,
    builder: (_) => _RunSheet(c: c, user: user, buildTimeline: buildTimeline),
  );
}

class _RunSheet extends StatefulWidget {
  const _RunSheet({
    required this.c,
    required this.user,
    required this.buildTimeline,
  });

  final ChatController c;
  final UserMsg user;
  final RunTimelineBuilder buildTimeline;

  @override
  State<_RunSheet> createState() => _RunSheetState();
}

class _RunSheetState extends State<_RunSheet> {
  String? _filter; // 抽屉自己的筛选,初值跟随条上筛选,不影响列表

  @override
  void initState() {
    super.initState();
    _filter = widget.user.runFilter;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: widget.c,
      builder: (context, _) {
        // 每帧从控制器现算:turns/steers 跟着 items 走,live 按 busy 与末条
        // 开新轮的用户消息判定 —— 开着的抽屉能看到新轮次、跑完即停活表
        final (:turns, :steers) = _runTurnsOf(widget.c.items, widget.user);
        final live =
            widget.c.busy && _isLastRunUser(widget.c.items, widget.user);
        final rt = _runTailInfo(
          context,
          widget.c,
          widget.user,
          turns,
          turns.isNotEmpty ? turns.last.ts : null,
          live: live,
        );
        // 与条上等待接口同款:在跑但末轮已收敛 → ☁ 继续呼吸、请求数 +1
        final waiting = live && turns.isNotEmpty && !turns.last.streaming;
        final rc = _runChips(
          context,
          turns: turns,
          waiting: waiting,
          steers: steers,
          filter: _filter,
          dur: rt.dur,
          onTap: (key) => setState(() {
            _filter = _filter == key ? null : key;
          }),
        );
        // 时间轴同步构建:行数徽标零漂移(标题行用同一个 shownN)
        var shownN = 0;
        final tl = widget.buildTimeline(
          context,
          turns: turns,
          steers: steers,
          live: live,
          filter: _filter,
          onClearFilter: () => setState(() => _filter = null),
          onShown: (n) => shownN = n,
        );
        final dimStyle = TextStyle(
          fontSize: T.fsMicro,
          height: 1.2,
          color: cs.onSurfaceVariant,
        );
        return SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.88,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 标题行:「本轮过程 · 用时 · N 行 …… ✕」(原型 .sh)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 2, 4, 8),
                child: Row(
                  children: [
                    Text(
                      '本轮过程',
                      style: TextStyle(
                        fontSize: T.fsLabel,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (rt.tail != null) ...[
                      rt.tail!,
                      const SizedBox(width: 4),
                      Text('·', style: dimStyle),
                      const SizedBox(width: 4),
                    ],
                    Text(
                      '$shownN 行',
                      style: dimStyle.copyWith(
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      icon: Icon(
                        Icons.close,
                        size: 18,
                        color: cs.onSurfaceVariant,
                      ),
                      tooltip: '关闭',
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 32,
                        minHeight: 32,
                      ),
                    ),
                  ],
                ),
              ),
              // chip 行:与条上同一套 chips,但筛选只作用于抽屉自己
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: _PhaseRow(
                    active: rc.activeIdx,
                    color: rc.capColor,
                    selected: rc.chips.indexWhere((ch) => ch.$1 == _filter),
                    selectedColor: _filter != null
                        ? _filterCatColor(context, _filter!)
                        : null,
                    animate: !reduceMotion(context),
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    children: [for (final ch in rc.chips) ch.$2],
                  ),
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(6, 2, 6, 16),
                  child: tl,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 折叠条与全屏抽屉共用的生命周期 chips(☁→🧠→❓→⚒→👥→✕→🖼→✋→💬):
/// 单行排布,顺序即 loop 里的阶段顺序,胶囊按这个顺序走位。每个 chip 包成
/// 可点入口(原型 strip-locate B 拍板):点 chip = 只看该类行,再点同一个清除;
/// chips 行盒内热区全归最近 chip(见 _RenderPhaseRow.hitTestChildren)。
/// [onTap] 由调用方注入:条上走 _tapChip(置列表筛选,自动展开),抽屉里只切
/// 自己的局部筛选。[dur] 耗时文本:读屏摘要「用时…」用
({List<(String, Widget)> chips, int activeIdx, Color? capColor, String srLabel})
_runChips(
  BuildContext context, {
  required List<AssistantMsg> turns,
  required bool waiting, // 等接口:请求数 +1,胶囊按住 ☁
  required List<(int, UserMsg)> steers,
  required String? filter,
  String? dur,
  required void Function(String key) onTap,
}) {
  final cs = Theme.of(context).colorScheme;
  final p = context.palette;
  final liveTurn = turns.isNotEmpty && turns.last.streaming ? turns.last : null;
  final thinking = liveTurn?.thinkOpen == true;
  final tools = turns.expand((a) => a.tools).toList();
  final asks = tools.where((t) => t.name == 'ask_user').toList();
  final childs = tools.where((t) => t.children.isNotEmpty).toList();
  final childRunning = childs.any(
    (t) => t.children.any((r) => r.status == 'running'),
  );
  final plain = tools
      .where((t) => t.name != 'ask_user' && t.children.isEmpty)
      .toList();
  final toolRunning = plain.any((t) => t.running);
  final askRunning = asks.any((t) => t.running);
  final replying =
      liveTurn != null &&
      !thinking &&
      !toolRunning &&
      !askRunning &&
      liveTurn.text.isNotEmpty;
  // 单一弹跳源:任何时刻最多一个 chip 弹跳。事件流两阶段之间有空隙(tool_end 后
  // 下一段思考/delta 还没来、脚本报错后的空档),按住上一个活动不断档(rule A);
  // run 收敛(busy=false)后 breath 为 null,全部静止。
  String? hold;
  if (liveTurn != null) {
    if (liveTurn.tools.isNotEmpty) {
      final last = liveTurn.tools.last;
      hold = last.name == 'ask_user'
          ? 'ask'
          : last.children.isNotEmpty
          ? 'child'
          : 'tool';
    } else if (liveTurn.thinkSegs > 0) {
      hold = 'think';
    } else {
      hold = 'req'; // 刚建轮还没有事件:视为等接口
    }
  }
  final breath = waiting
      ? 'req'
      : thinking
      ? 'think'
      : toolRunning
      ? 'tool'
      : askRunning
      ? 'ask'
      : childRunning
      ? 'child'
      : replying
      ? 'reply'
      : hold;
  // 请求数 = 已开始的轮数(一轮 = 一次 API 调用),正在等接口再 +1
  final requests = turns.length + (waiting ? 1 : 0);
  final segs = turns.fold<int>(0, (s, a) => s + a.thinkSegs);
  final replies = turns.where((a) => a.text.isNotEmpty).length;
  // 工具不分类:bash/读写/搜索/MCP 全算一个 ⚧,条上只看"调了几次、有没有在跑"
  final fails = tools.where((t) => t.isError).length;
  // 轮内结果图总数:折叠条上给 📷 chip,不然用户根本不知道哪轮藏了图
  final imgs = tools.fold<int>(0, (s, t) => s + t.imgs);
  Widget chipTap(String key, int count, Widget inner) {
    final selected = filter == key;
    final name = _filterCatNames[key] ?? key;
    return Semantics(
      button: true,
      label: '$name $count 个,${selected ? '只看这类,再点显示全部' : '点按只看这类'}',
      // 选中底由 _PhaseRow 的选中胶囊画,chip 内容不包底色:与运行胶囊同一
      // 几何(chip 外扩 横1/竖7),chip 外多出一圈边距
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => onTap(key),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: inner,
        ),
      ),
    );
  }

  final chips = <(String, Widget)>[
    if (requests > 0)
      (
        'req',
        chipTap(
          'req',
          requests,
          _actChip(
            cs,
            Icons.cloud_outlined,
            cs.primary,
            requests,
            running: breath == 'req',
            active: filter == 'req',
          ),
        ),
      ),
    if (segs > 0)
      (
        'think',
        chipTap(
          'think',
          segs,
          _actChip(
            cs,
            Icons.psychology_alt,
            p.thinking,
            segs,
            running: breath == 'think',
            active: filter == 'think',
          ),
        ),
      ),
    // 决策分岔独立 chip:与普通工具分开计数,挂起中由它呼吸(等回答也是"在工作")
    if (asks.isNotEmpty)
      (
        'ask',
        chipTap(
          'ask',
          asks.length,
          _actChip(
            cs,
            Icons.alt_route,
            cs.primary,
            asks.length,
            running: breath == 'ask',
            active: filter == 'ask',
          ),
        ),
      ),
    if (plain.isNotEmpty)
      (
        'tool',
        chipTap(
          'tool',
          plain.length,
          _actChip(
            cs,
            Icons.build_outlined,
            p.warn, // 与 ☁ primary 色相拉开(原 p.tool 深色下与 primary 几乎同色)
            plain.length,
            running: breath == 'tool',
            active: filter == 'tool',
          ),
        ),
      ),
    if (childs.isNotEmpty)
      (
        'child',
        chipTap(
          'child',
          childs.length,
          _actChip(
            cs,
            Icons.groups,
            p.violet,
            childs.length,
            running: breath == 'child',
            active: filter == 'child',
          ),
        ),
      ),
    if (fails > 0)
      (
        'fail',
        chipTap(
          'fail',
          fails,
          _actChip(
            cs,
            Icons.cancel_outlined,
            cs.error,
            fails,
            strong: true,
            active: filter == 'fail',
          ),
        ),
      ),
    if (imgs > 0)
      (
        'img',
        chipTap(
          'img',
          imgs,
          _actChip(
            cs,
            Icons.photo_outlined,
            p.violet,
            imgs,
            active: filter == 'img',
          ),
        ),
      ),
    // 轮内插话独立 chip:点了只看插话行与「插话的回答」行。永不呼吸:
    // 插话不是 agent 的工作阶段,胶囊轮不到它
    if (steers.isNotEmpty)
      (
        'steer',
        chipTap(
          'steer',
          steers.length,
          _actChip(
            cs,
            Icons.front_hand_outlined,
            cs.primary,
            steers.length,
            active: filter == 'steer',
          ),
        ),
      ),
    if (replies > 0)
      (
        'reply',
        chipTap(
          'reply',
          replies,
          _actChip(
            cs,
            Icons.chat_bubble_outline,
            cs.onSurfaceVariant, // 已完成态用中性灰,不和链接/选中色撞色
            replies,
            running: breath == 'reply',
            active: filter == 'reply',
          ),
        ),
      ),
  ];
  final activeIdx = chips.indexWhere((c) => c.$1 == breath);
  // 胶囊底色随阶段:请求/询问 primary、思考 thinking、工具 warn、回复中性(原型 PHASE_COLOR)
  final capColor = switch (breath) {
    'req' => cs.primary.withValues(alpha: 0.16),
    'ask' => cs.primary.withValues(alpha: 0.18),
    'think' => p.thinking.withValues(alpha: 0.18),
    'tool' => p.warn.withValues(alpha: 0.16),
    'child' => p.violet.withValues(alpha: 0.16),
    'reply' => cs.onSurface.withValues(alpha: 0.12),
    _ => null,
  };
  // 无障碍:折叠条对读屏不是一串 meaningless "×31 ×20",给一句可读摘要
  final srLabel = [
    '请求×$requests',
    if (segs > 0) '思考×$segs',
    if (asks.isNotEmpty) '询问×${asks.length}',
    if (plain.isNotEmpty) '工具×${plain.length}',
    if (childs.isNotEmpty) '子代理×${childs.length}',
    if (fails > 0) '失败×$fails',
    if (imgs > 0) '图片×$imgs',
    if (steers.isNotEmpty) '插话×${steers.length}',
    if (replies > 0) '回复×$replies',
    if (dur != null) '用时$dur',
    // 有筛选时读屏能听见当前只看哪类
    if (filter != null) '筛选:${_filterCatNames[filter] ?? filter}',
  ].join(' ');
  return (
    chips: chips,
    activeIdx: activeIdx,
    capColor: capColor,
    srLabel: srLabel,
  );
}

/// 折叠条尾注与抽屉标题共用的耗时:终点 = 末轮结束时刻(实时: message_end 到达;
/// 历史: ts + 服务端 durationMs),老快照没有就退回末轮创建时刻([lastTs])。
/// 在跑时尾注换成活表(_RunClock),收敛后才落静态值
({String? dur, Widget? tail}) _runTailInfo(
  BuildContext context,
  ChatController c,
  UserMsg? user,
  List<AssistantMsg> turns,
  int? lastTs, {
  required bool live,
}) {
  final endTs = turns.isNotEmpty ? (turns.last.endTs ?? lastTs) : lastTs;
  final dur = (user?.ts != null && endTs != null && endTs > user!.ts!)
      ? fmtDur(endTs - user.ts!)
      : null;
  final style = TextStyle(
    fontSize: T.fsMicro,
    height: 1.2,
    fontWeight: FontWeight.w500,
    color: Theme.of(context).colorScheme.onSurfaceVariant,
    fontFeatures: const [FontFeature.tabularFigures()],
  );
  final tail = live && user?.ts != null
      ? _RunClock(startTs: user!.ts!, skewMs: c.serverSkewMs, style: style)
      : dur != null
      ? Text(dur, style: style)
      : null;
  return (dur: dur, tail: tail);
}

/// 折叠条右端的「全屏查看本轮过程」披露符:耗时(文本/活时钟)+ chevron 组成
/// 一个可点区域,点开底部抽屉(条左端/抽屉 chip 同款 onSurfaceVariant,与文字
/// 上下居中对齐)。条自身的 InkWell 是原地开合,内层 InkWell 在手势竞技场更内
/// 层自然胜出。热区撑到 chips 行高(32)与 44 宽:文字/箭头都小于热区,内容居
/// 中、视觉尺寸不变,只扩大命中范围;波纹裁在 8 圆角内,贴右的文本组不是圆形
/// 按钮
///
/// 仅在条上组装(tail/dur 由调用方从 _runTailInfo 取),不反向改共用尾注
class _DurEntry extends StatelessWidget {
  const _DurEntry({required this.onTap, this.tail, this.dur});

  final VoidCallback onTap;

  /// 耗时文本/活时钟;空(耗时算不出)时只画箭头,热区不变
  final Widget? tail;

  /// 语义标签里的耗时,与 tail 文本同源
  final String? dur;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final r = BorderRadius.circular(8);
    return Tooltip(
      message: '全屏查看本轮过程',
      child: Semantics(
        button: true,
        label: dur == null ? '本轮过程' : '本轮过程 $dur',
        child: InkWell(
          borderRadius: r,
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 44, minHeight: 32),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 2, 0),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  ?tail,
                  const SizedBox(width: 1),
                  Icon(
                    Icons.chevron_right,
                    size: 16,
                    color: cs.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 单个动作 chip:图标 + 计数(次数>1 才显示 ×N,失败恒显),图标↔计数贴死(隙 0);
/// running 时图标变实(轮廓→填充)+放大脉冲;active(chip 被选中筛选)时
/// 计数变类别色加粗,与外层选中底色呼应
Widget _actChip(
  ColorScheme cs,
  IconData icon,
  Color color,
  int count, {
  bool strong = false,
  bool running = false,
  bool active = false,
}) {
  final showCount = count > 1 || strong;
  return Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      _Breath(icon: icon, color: color, active: running),
      if (showCount) ...[
        Text(
          '×$count',
          style: TextStyle(
            fontSize: T.fsMicro,
            height: 1.2,
            color: strong || active ? color : cs.onSurfaceVariant,
            fontWeight: strong || active ? FontWeight.w600 : FontWeight.w500,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    ],
  );
}
