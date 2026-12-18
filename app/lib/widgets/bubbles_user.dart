// _TranscriptViewState 气泡构建:用户/错误气泡、日期条、折叠条、时间轴骨架、动作 chip
part of 'bubbles.dart';

// 筛选类别 → 中文名(折叠条 chip 语义标签/选中态与时间轴筛选条共用)
const _filterCatNames = {
  'req': '请求',
  'think': '思考',
  'ask': '询问',
  'tool': '工具',
  'child': '子代理',
  'fail': '失败',
  'img': '图片',
  'steer': '插话',
  'reply': '回复',
};

// 筛选类别色:与折叠条同图标同色,chip 选中态与筛选条类别名一致
Color _filterCatColor(BuildContext context, String cat) {
  final cs = Theme.of(context).colorScheme;
  final p = context.palette;
  return switch (cat) {
    'req' || 'ask' || 'steer' => cs.primary,
    'think' => p.thinking,
    'tool' => p.warn,
    'child' || 'img' => p.violet,
    'fail' => cs.error,
    _ => cs.onSurfaceVariant, // reply
  };
}

extension on _TranscriptViewState {
  /// 跨天日期分隔:细线 + 小字胶囊,不抢视觉重心
  Widget _dateDivider(BuildContext context, String label) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Row(
        children: [
          Expanded(child: Divider(color: context.palette.hairline, height: 1)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Text(
              label,
              style: TextStyle(
                fontSize: T.fsMicro,
                height: 1.3,
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(child: Divider(color: context.palette.hairline, height: 1)),
        ],
      ),
    );
  }

  /// 无边框的可点胶囊底:折叠条 / 单轮 meta 共用,ink 波纹裁在圆角内
  /// 默认内距横 6 竖 8(共用底一起收紧);
  /// 折叠条传竖向 8:带背景的胶囊带自身上下留白,热区随带高变大;
  Widget _chipSurface(
    BuildContext context,
    Widget child, {
    VoidCallback? onTap,
    EdgeInsets padding = const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
  }) {
    final r = BorderRadius.circular(T.rInner);
    return Material(
      color: context.palette.fillSubtle,
      borderRadius: r,
      child: InkWell(
        borderRadius: r,
        onTap: onTap,
        child: Padding(padding: padding, child: child),
      ),
    );
  }

  /// 折叠条:一轮的生命周期 chips ☁请求 → 🧠思考 → ⚧工具×N → 💬回复,耗时右对齐收尾。
  /// 弹跳权单一来源:运行期任何时刻有且只有一个图标变实+皮球弹跳(同尺寸原地替换,
  /// 宽度不变,零抖动);阶段空隙(tool_end 后下个事件未到、报错空档)按住上一个不断档;
  /// run 收敛后全部静止。chips 贴左单行排布,FittedBox 兑底:窄屏不折行,超宽才等比缩小;
  /// 耗时贴右不缩。次数全是"事件到了 +1"的一次性变化,没有随 delta 跳的文字。
  ///
  /// agent loop 的可视化:活动 chip 背后一枚半透明胶囊
  /// 随阶段在 chip 间滑动(请求→思考→工具);下一轮回到 ☁ 时(回绕)原位淡出再淡入 =
  /// "新一轮开始了",不滑回去、不加任何循环图标;任务在跑时尾注耗时是活表(每秒走,
  /// 收敛时冻结)。两件事都只在绘制层/独立 Timer 里做,条高与 chips 宽度不变。
  Widget _runStrip(
    BuildContext context,
    UserMsg? user,
    List<AssistantMsg> turns,
    int? lastTs, {
    bool waiting = false,
    bool live = false, // 当前任务在跑(busy 且是末条用户消息):耗时走活表
    List<(int, UserMsg)> steers = const [], // 轮内插话:条上出 ✋ chip
  }) {
    final cs = Theme.of(context).colorScheme;
    final open = user?.runOpen == true;
    final filter = user?.runFilter;
    // 耗时/chips 构造在 run_sheet.dart(_runTailInfo/_runChips),条与抽屉共用
    // 一套计数;chips 点击仍走 _tapChip(置列表筛选,自动展开)
    final rt = _runTailInfo(context, c, user, turns, lastTs, live: live);
    final rc = _runChips(
      context,
      turns: turns,
      waiting: waiting,
      steers: steers,
      filter: filter,
      dur: rt.dur,
      onTap: (key) => _tapChip(context, user, key),
    );
    // 浮动收起胶囊靠它定位;锚点已在分块处分配(scroll_pin.dart),这里只读
    final k = c.scroll.strips[user]?.key;
    return Align(
      key: k,
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 15),
        child: Semantics(
          label: '${rc.srLabel},点按${open ? '收起' : '展开'}',
          button: true,
          // 不加 explicitChildNodes:chip 的 Semantics(button,label) 与条的
          // label 冲突,本来就各自成节点;加了反而把外层 InkWell 自带的 onTap
          // 拆成无 label 的独立节点,条节点丢 tap 动作(读屏无法开合整条)
          child: _chipSurface(
            context,
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  // chevron/chips 进 FittedBox:超宽时整组等比缩小,
                  // alignment 贴左,不会出现 chevron 比 chips 大一截
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Row(
                      children: [
                        // chevron 自身 vertical:8 只为视觉居中;
                        // 整条 InkWell 带都是热区,点 chevron 上下的空白也是开合整条
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Icon(
                            open ? Icons.expand_less : Icons.expand_more,
                            size: 14,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(width: 2),
                        // chips 行自带胶囊绘制层:活动 chip 背后的高亮在 chip 间滑动,
                        // 回绕到 ☁ 时原位淡出再淡入;减少动画时直接跳位。
                        // 纵向 8 撑出条高,整行都是 chip 热区。
                        // 选中底(chip 筛选态)也由它画:与运行胶囊同一几何,
                        // 条高与 chips 宽度不变,选中/切换不抖布局
                        _PhaseRow(
                          active: rc.activeIdx,
                          color: rc.capColor,
                          selected: rc.chips.indexWhere(
                            (ch) => ch.$1 == filter,
                          ),
                          selectedColor: filter != null
                              ? _filterCatColor(context, filter)
                              : null,
                          animate: !reduceMotion(context),
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          children: [for (final ch in rc.chips) ch.$2],
                        ),
                      ],
                    ),
                  ),
                ),
                // 全屏查看入口(披露符「耗时 ›」):点开底部抽屉看本轮过程(与
                // 原地展开并存)。在 FittedBox 外:窄屏时 chips 先缩、入口不缩;
                // 等待接口的空条(无 turns)不出
                if (user != null && turns.isNotEmpty)
                  _DurEntry(
                    onTap: () => showRunSheet(
                      context,
                      c,
                      user: user,
                      // 抽屉 build 时从 c 现算 turns/steers/live:开着的抽屉
                      // 能看到新落盘的轮次与收敛,不吃点击时刻的旧列表;
                      // 参数遮蔽外层同名块变量,内层全是新鲜值
                      buildTimeline:
                          (
                            ctx, {
                            required turns,
                            required steers,
                            required live,
                            filter,
                            onClearFilter,
                            onShown,
                          }) => _timeline(
                            ctx,
                            turns,
                            // turns 为空只发生在抽屉比锚点活得久(会话已切走):不进答案气泡
                            bubble: live || turns.isEmpty
                                ? null
                                : _answerTurn(turns),
                            user: user,
                            filter: filter,
                            steers: steers,
                            onClearFilter: onClearFilter,
                            onShown: onShown,
                          ),
                    ),
                    tail: rt.tail,
                    dur: rt.dur,
                  )
                // 无入口态(等接口/无 user)尾注独立于 FittedBox:贴右,窄屏时
                // chips 缩、时间不缩
                else if (rt.tail != null) ...[
                  const SizedBox(width: 6),
                  rt.tail!,
                ],
              ],
            ),
            // 条本身仍可点(chevron/空白处):整条展开/收起;竖向 8:胶囊带
            // 自身上下留白,点到哪个 chip 区域就触发哪个 chip,带内其余区域开合整条
            onTap: () {
              if (user == null) return;
              if (user.runOpen) {
                RunAnchor.close(context, c, only: user);
              } else {
                c.toggleRun(user);
                RunAnchor.reveal(context, c, user);
              }
            },
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          ),
        ),
      ),
    );
  }

  /// 点折叠条上的分类 chip:切换筛选(走 setRunFilter,自动展开)。
  /// 折叠态点 chip:把条滚到视口顶部下方给筛选结果腾地方(tap 帧内同步量几何);
  /// 已展开时切筛选:面板高度被锁定、条钉死,不滚
  void _tapChip(BuildContext context, UserMsg? user, String key) {
    if (user == null) return;
    final wasOpen = user.runOpen;
    // 已展开时先量当前面板真实高再切筛选:panelH 只在帧后量测,用户没滚过
    // 就是旧值,锁高会错;折叠态不量(setRunFilter 也不会锁)
    if (wasOpen) RunAnchor.measurePanel(c, user);
    c.setRunFilter(user, key);
    if (!wasOpen) RunAnchor.reveal(context, c, user);
  }

  Widget _userBubble(BuildContext context, UserMsg m) {
    final cs = Theme.of(context).colorScheme;
    final u = _parseUser(m);
    final quotes = u.quotes;
    final skillName = u.skillName;
    final skillFull = u.skillFull;
    final imgs = u.imgs;
    final files = u.files;
    final rest = u.text;
    final ts = fmtTs(m.ts);
    final tag = m.failed
        ? '发送失败'
        : m.steered
        ? (m.echoed ? '已插入当前轮' : '插话·待送达(等工具跑完)') // 回显到达即已交付
        : null;
    final meta = tag == null ? ts : '$tag${ts.isEmpty ? '' : ' · $ts'}';
    return Align(
      alignment: Alignment.centerRight,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            margin: const EdgeInsets.symmetric(vertical: 4),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            constraints: BoxConstraints(maxWidth: bubbleMax(context)),
            decoration: BoxDecoration(
              color: context.palette.bubble,
              borderRadius: userRadius,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < imgs.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: RemoteImage(
                      c.api,
                      imgs[i],
                      key: ValueKey(imgs[i]),
                      onTap: () =>
                          _openGallery(context, c, _fileImage(c, imgs[i], i)),
                    ),
                  ),
                for (final p in files)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FileCard(c, p, key: ValueKey(p)),
                    ),
                  ),
                if (skillName != null && skillFull != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: EdgeInsets.only(bottom: rest.isEmpty ? 0 : 6),
                      child: _SkillChip(name: skillName, full: skillFull),
                    ),
                  ),
                for (var i = 0; i < quotes.length; i++)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: EdgeInsets.only(
                        bottom: i == quotes.length - 1 && rest.isEmpty ? 0 : 6,
                      ),
                      child: QuoteCard(quotes[i]),
                    ),
                  ),
                if (rest.isNotEmpty)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: _UserFoldText(
                      rest,
                      const TextStyle(
                        color: T.textOnGradient,
                        fontSize: T.fsRead,
                        height: 1.45,
                      ),
                      onEditResend: () => c.restoreToInput(m.text),
                    ),
                  ),
              ],
            ),
          ),
          if (meta.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 8, top: 2, bottom: 2),
              child: Text(
                meta,
                style: m.failed
                    ? _micro(
                        cs,
                      ).copyWith(color: cs.error, fontWeight: FontWeight.w600)
                    : _micro(cs),
              ),
            ),
        ],
      ),
    );
  }

  Widget _errorBubble(BuildContext context, ErrorMsg m) {
    final cs = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        constraints: BoxConstraints(maxWidth: bubbleMax(context)),
        decoration: BoxDecoration(
          color: cs.error.withValues(alpha: 0.12),
          borderRadius: botRadius,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1.5),
              child: Icon(Icons.error_outline, color: cs.error, size: 18),
            ),
            const SizedBox(width: 10),
            Flexible(
              child: SelectableText(
                m.text,
                style: TextStyle(
                  // 浅色 error 原色在淡红底上只有 4.0:1,用加深的 dangerText
                  color: context.palette.dangerText,
                  fontSize: T.fsBody,
                  height: T.lhRead,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------- 中间过程时间轴 ----------------

  /// 展开后的时间轴:每轮依次铺开 [思考行] [工具行×N] [文本行],左侧节点+竖线贯穿。
  /// 整块包在 AnimatedSize 里:行内展开/收起时高度平滑过渡。
  /// bubble:答案气泡正在展示的那轮,非筛选视图不再铺该行(插话的回答行除外:
  /// 标记必须可见,筛选视图保留,对上 💬 计数)。filter 非空时只显示该类别的行:
  /// 行内容头部(状态图标左侧)挂「第 N 轮」胶囊、
  /// 面板顶部出筛选条;user 用于「显示全部」回调。胶囊放行头不占右列:
  /// 工具行展开后代码块不被挤窄
  Widget _timeline(
    BuildContext context,
    List<AssistantMsg> turns, {
    AssistantMsg? bubble,
    UserMsg? user,
    String? filter,
    List<(int, UserMsg)> steers = const [],
    // 抽屉里点「显示全部」只清抽屉自己的筛选;不传时走列表筛选(setRunFilter)
    VoidCallback? onClearFilter,
    // 抽屉标题的行数徽标:同步上报当前筛选下的行数(build 内同步执行)
    ValueChanged<int>? onShown,
  }) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    // 行记录带类别集合:一行可属多类(tool/child/fail/img 重叠),按集合包含判断;
    // skip = 非筛选视图不铺的行(答案气泡正在展示的那轮),筛选视图保留;
    // key = 行来源标识(来源类型 + 轮/条目序号):切换筛选时同一列表位置会
    // 换成另一轮/另一类的行,行内 CodeBlockView/RemoteImage/MemoMarkdown 的
    // State 按下标复用会错配上别的内容的展开态,按 key 钉住,内容换 State 重建
    final rows =
        <
          ({
            Object key,
            Widget node,
            Widget content,
            Set<String> cats,
            int turn,
            bool skip,
          })
        >[];
    // 插话的回答归属:每条插话认领 run 中第一条 index >= at 且有字的轮,
    // 已认领的轮让给下一条插话;被认领轮的文本行改用「插话的回答」样式
    final steerAnswers = <int>{};
    for (final (at, _) in steers) {
      for (var j = at; j < turns.length; j++) {
        if (turns[j].text.isNotEmpty && steerAnswers.add(j)) break;
      }
    }
    for (var ti = 0; ti < turns.length; ti++) {
      final m = turns[ti];
      // 筛选模式每行内容头部挂轮次胶囊:被打散的行还能看出来自哪轮
      final turnTag = filter == null ? null : _turnTag(context, ti);
      // 插话行进 rows(类别 'steer'):铺在它之后第一条轮(at == ti)的过程行
      // 之前,✋ 筛选才筛得出;非筛选视图顺序不变
      for (final (si, (at, sm)) in steers.indexed) {
        if (at != ti) continue;
        final (sn, sc) = _steerRow(context, sm);
        rows.add((
          key: ('steer', si),
          node: sn,
          content: sc,
          cats: const {'steer'},
          turn: ti,
          skip: false,
        ));
      }
      if (m.thinking.isNotEmpty) {
        rows.add((
          key: ('think', ti),
          node: tlNode(Icons.psychology_alt, p.thinking),
          content: _tlThinking(context, m, tag: turnTag),
          cats: {'think'},
          turn: ti,
          skip: false,
        ));
      }
      for (final (tj, t) in m.tools.indexed) {
        final ask = AskStep.of(t);
        if (ask != null) {
          rows.add((
            key: ('tool', ti, tj),
            node: tlNode(Icons.alt_route, t.isError ? cs.error : cs.primary),
            content: _tlAsk(context, t, ask, tag: turnTag),
            cats: {'ask'},
            turn: ti,
            skip: false,
          ));
        } else {
          final label = prettyTool(t.name.isNotEmpty ? t.name : t.id);
          // 类别集合:普通工具恒有 tool;子代理另有 child;失败/图片与子代理叠加
          final cats = <String>{'tool'};
          if (t.children.isNotEmpty) cats.add('child');
          if (t.isError) cats.add('fail');
          if (t.imgs > 0) cats.add('img');
          rows.add((
            key: ('tool', ti, tj),
            node: t.children.isNotEmpty
                ? tlNode(Icons.groups, p.violet)
                : tlNode(toolIcon(label), t.isError ? cs.error : p.warn),
            content: _tlTool(context, t, tag: turnTag),
            cats: cats,
            turn: ti,
            skip: false,
          ));
        }
      }
      // 答案气泡展示轮的文本行始终生成记录、按需标 skip:不生成的话筛选模式里
      // 💬 计数会比可见的回复行多 1(单轮已收敛点 💬 只见空态);
      // 插话的回答行不 skip:标记必须可见
      if (m.text.isNotEmpty) {
        final steerAnswer = steerAnswers.contains(ti);
        rows.add((
          key: ('reply', ti),
          node: steerAnswer
              ? tlNode(Icons.front_hand_outlined, cs.primary)
              : tlNode(Icons.chat_bubble_outline, cs.onSurfaceVariant),
          content: steerAnswer
              ? _tlSteerAnswer(context, m, tag: turnTag)
              : _tlText(context, m, tag: turnTag),
          // 被插话认领的回复行兼属 steer:✋ 筛选时回答行跟插话行一起留下
          cats: steerAnswer ? const {'reply', 'steer'} : const {'reply'},
          turn: ti,
          skip: identical(m, bubble) && !steerAnswer,
        ));
      }
    }
    // 尚无后续轮的插话(at == turns.length):铺在时间轴末尾
    for (final (si, (at, sm)) in steers.indexed) {
      if (at < turns.length) continue;
      final (sn, sc) = _steerRow(context, sm);
      rows.add((
        key: ('steer', si),
        node: sn,
        content: sc,
        cats: const {'steer'},
        turn: turns.length,
        skip: false,
      ));
    }
    // skip 记录只在筛选模式保留:非筛选视图先跳过,视图与不生成该记录时一致
    final kept = filter == null ? rows.where((r) => !r.skip).toList() : rows;
    // 每轮第 1 行是请求(req);空轮(没有任何行)不计。在 skip 跳过之后再算:
    // 非筛选视图与旧行为一致,筛选模式按全部保留记录算
    final firstIdxOfTurn = <int, int>{};
    for (var i = 0; i < kept.length; i++) {
      // 插话行不算轮首:req 筛选锚的是该轮第一条过程行,不是插话
      if (kept[i].cats.contains('steer')) continue;
      firstIdxOfTurn.putIfAbsent(kept[i].turn, () => i);
    }
    // 筛选:只留含该类的行('req' 取每轮第 1 行);没命中也不整个隐藏,
    // 面板里给一句空态说明
    final shown = filter == null
        ? kept
        : [
            for (var i = 0; i < kept.length; i++)
              if (kept[i].cats.contains(filter) ||
                  (filter == 'req' && firstIdxOfTurn[kept[i].turn] == i))
                kept[i],
          ];
    // rows 已按「轮内插话铺在其轮的过程行之前」排好,直接按 shown 输出
    onShown?.call(shown.length);
    // 非筛选视图没内容:整块隐藏;筛选模式仍渲染(筛选条 + 空态),点 chip
    // 展开不能是一块空白、没有「显示全部」的出口
    if (shown.isEmpty && filter == null) return const SizedBox.shrink();
    return Align(
      alignment: Alignment.centerLeft,
      child: tlPanel(
        context,
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (filter != null)
              _filterBar(
                context,
                filter,
                shown.length,
                user,
                onClearFilter: onClearFilter,
              ),
            if (shown.isEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text(
                  '还没有这类内容',
                  style: TextStyle(
                    fontSize: T.fsMicro,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ),
            for (final (ri, r) in shown.indexed)
              KeyedSubtree(
                key: ValueKey(r.key),
                child: tlRow(
                  context,
                  r.node,
                  r.content,
                  last: ri == shown.length - 1,
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 筛选条:「仅显示 <类别名> ×N ……… [显示全部]」,下边细线与行分隔;
  /// 显示全部默认 setRunFilter(user, null)同样帧后滚回条的位置;
  /// 抽屉里传 onClearFilter:只清抽屉自己的筛选,列表不动
  Widget _filterBar(
    BuildContext context,
    String filter,
    int count,
    UserMsg? user, {
    VoidCallback? onClearFilter,
  }) {
    final cs = Theme.of(context).colorScheme;
    final color = _filterCatColor(context, filter);
    final name = _filterCatNames[filter] ?? filter;
    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: context.palette.hairline)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text.rich(
              TextSpan(
                text: '仅显示 ',
                children: [
                  TextSpan(
                    text: '$name ×$count',
                    style: TextStyle(color: color, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
              style: TextStyle(fontSize: T.fsMicro, color: cs.onSurfaceVariant),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 12),
          Material(
            color: Colors.transparent,
            shape: StadiumBorder(side: BorderSide(color: cs.outlineVariant)),
            child: InkWell(
              customBorder: const StadiumBorder(),
              onTap: user == null
                  ? null
                  : onClearFilter ??
                        () {
                          c.setRunFilter(user, null);
                          RunAnchor.reveal(context, c, user);
                        },
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                child: Text(
                  '显示全部',
                  style: TextStyle(
                    fontSize: T.fsMicro,
                    fontWeight: FontWeight.w500,
                    color: cs.onSurface,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 轮次胶囊「第 N 轮」:筛选模式挂在行内容头部(状态图标左侧),中性不抢行内容
  Widget _turnTag(BuildContext context, int turn) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: ShapeDecoration(
        color: context.palette.fillSubtle,
        shape: const StadiumBorder(),
      ),
      child: Text(
        '第 ${turn + 1} 轮',
        style: TextStyle(
          fontSize: T.fsMicro,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
