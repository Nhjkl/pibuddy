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
  /// 默认内距横 6 竖 8(间距原型 strip-spacing 2026-12-06 拍板;共用底一起收紧,用户已确认);
  /// 折叠条传竖向 0:条高让给 chips 行热区,整条高度内都是 chip 的命中区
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
  /// agent loop 的可视化(2026-12-07 原型 strip-loop 拍板):活动 chip 背后一枚半透明胶囊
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
    final p = context.palette;
    final open = user?.runOpen == true;
    final liveTurn = turns.isNotEmpty && turns.last.streaming
        ? turns.last
        : null;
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
    // 耗时终点 = 末轮结束时刻(实时: message_end 到达;历史: ts + 服务端 durationMs),
    // 老快照没有就退回末轮创建时刻。在跑时尾注换成活表(_RunClock),收敛后才落静态值
    final endTs = turns.isNotEmpty ? (turns.last.endTs ?? lastTs) : lastTs;
    final dur = (user?.ts != null && endTs != null && endTs > user!.ts!)
        ? fmtDur(endTs - user.ts!)
        : null;
    final tailStyle = TextStyle(
      fontSize: T.fsMicro,
      height: 1.2,
      fontWeight: FontWeight.w500,
      color: cs.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final Widget? tail = live && user?.ts != null
        ? _RunClock(
            startTs: user!.ts!,
            skewMs: c.serverSkewMs,
            style: tailStyle,
          )
        : dur != null
        ? Text(dur, style: tailStyle)
        : null;
    // 生命周期 chips(☁→🧠→❓→⚒→👥→✕→🖼→💬),单行排布;顺序即 loop 里的阶段顺序,
    // 胶囊按这个顺序走位。每个 chip 包成可点入口(原型 strip-locate B 拍板):
    // 点 chip = 只看该类行(收着则先展开),再点同一个清除;chips 行盒内热区
    // 全归最近 chip(见 _RenderPhaseRow.hitTestChildren),chevron/耗时区才是整条开合
    final filter = user?.runFilter;
    Widget chipTap(String key, int count, Widget inner) {
      final selected = filter == key;
      final name = _filterCatNames[key] ?? key;
      return Semantics(
        button: true,
        label:
            '$name $count 个,${selected ? '只看这类,再点显示全部' : '点按只看这类'}',
        // 选中底不再包在 chip 内容上(紧贴图标很挤):由 _PhaseRow 的选中胶囊
        // 画,与运行胶囊同一几何(chip 外扩 横1/竖7),chip 外多出一圈边距
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => _tapChip(context, user, key),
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
    // 无障碍:折叠条对读屏不是一串 meaningless “×31 ×20”,给一句可读摘要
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
    final k = user != null
        ? (c.strips[user] ??= RunStripAnchor()).key
        : null; // 浮动收起胶囊靠它定位
    return Align(
      key: k,
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Semantics(
          label: '$srLabel,点按${open ? '收起' : '展开'}',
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
                        // chevron 垫足条高热区(与 chips 行热区一致,不留死区):
                        // 点 chevron 上下的空白也是整条开合,不是 chip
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
                          active: activeIdx,
                          color: capColor,
                          selected: chips.indexWhere((ch) => ch.$1 == filter),
                          selectedColor: filter != null
                              ? _filterCatColor(context, filter)
                              : null,
                          animate: !reduceMotion(context),
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          children: [for (final ch in chips) ch.$2],
                        ),
                      ],
                    ),
                  ),
                ),
                // 尾注(耗时)独立于 FittedBox:贴右,窄屏时 chips 缩、时间不缩
                if (tail != null) ...[const SizedBox(width: 6), tail],
              ],
            ),
            // 条本身仍可点(chevron/空白处):整条展开/收起;竖向 0:
            // 条高让给 chips 行热区,整条高度内点到哪个 chip 区域就触发哪个 chip
            onTap: () => user != null ? c.toggleRun(user) : null,
            padding: const EdgeInsets.symmetric(horizontal: 6),
          ),
        ),
      ),
    );
  }

  /// 点折叠条上的分类 chip:切换筛选(走 setRunFilter,自动展开),
  /// 帧后把条滚到视口顶部下方给筛选结果腾地方(几何必须帧后取)
  void _tapChip(BuildContext context, UserMsg? user, String key) {
    if (user == null) return;
    c.setRunFilter(user, key);
    _revealStrip(context, user);
  }

  /// 筛选切换后:若折叠条顶端已落进视口下部(>40%),帧后把它滚到视口顶下方 12px,
  /// 让新出的筛选结果露出来;已在视口上部则不动。几何必须在 addPostFrameCallback 里取
  /// (回调发生时布局已落地),减少动画时 jumpTo
  void _revealStrip(BuildContext context, UserMsg user) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!context.mounted) return;
      final scrollable = Scrollable.maybeOf(context);
      if (scrollable == null) return;
      final pos = scrollable.position;
      if (!pos.hasContentDimensions || !pos.hasPixels) return;
      final vp = scrollable.context.findRenderObject() as RenderBox?;
      final box = c.strips[user]?.key.currentContext?.findRenderObject()
          as RenderBox?;
      if (vp == null || !vp.attached || !vp.hasSize) return;
      if (box == null || !box.attached || !box.hasSize) return;
      final y =
          box.localToGlobal(Offset.zero).dy - vp.localToGlobal(Offset.zero).dy;
      if (y <= vp.size.height * 0.4) return; // 已在视口上部:不动
      final target = (pos.pixels + y - 12).clamp(0.0, pos.maxScrollExtent);
      if (reduceMotion(context)) {
        pos.jumpTo(target);
      } else {
        pos.animateTo(target, duration: T.durBase, curve: T.curve);
      }
    });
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
        ? (m.echoed ? '已插入当前轮' : '插话·待送达') // 回显到达即已交付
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
            constraints: BoxConstraints(maxWidth: _bubbleMax(context)),
            decoration: BoxDecoration(
              gradient: context.palette.bubbleGradient,
              borderRadius: userRadius,
              boxShadow: context.palette.shadowBrand,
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
        constraints: BoxConstraints(maxWidth: _bubbleMax(context)),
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
  /// 标记必须可见,筛选视图保留,对上 💬 计数)。filter 非空时只显示该类别的行(原型
  /// strip-locate B 拍板):行内容头部(状态图标左侧)挂「第 N 轮」胶囊、
  /// 面板顶部出筛选条;user 用于「显示全部」回调。胶囊放行头不占右列:
  /// 工具行展开后代码块不被挤窄
  Widget _timeline(
    BuildContext context,
    List<AssistantMsg> turns, {
    AssistantMsg? bubble,
    UserMsg? user,
    String? filter,
    List<(int, UserMsg)> steers = const [],
  }) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    // 行记录带类别集合:一行可属多类(tool/child/fail/img 重叠),按集合包含判断;
    // skip = 非筛选视图不铺的行(答案气泡正在展示的那轮),筛选视图保留
    final rows =
        <({Widget node, Widget content, Set<String> cats, int turn, bool skip})>[];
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
      for (final (at, sm) in steers) {
        if (at != ti) continue;
        final (sn, sc) = _steerRow(context, sm);
        rows.add((
          node: sn,
          content: sc,
          cats: const {'steer'},
          turn: ti,
          skip: false,
        ));
      }
      if (m.thinking.isNotEmpty) {
        rows.add((
          node: _tlNode(Icons.psychology_alt, p.thinking),
          content: _tlThinking(context, m, tag: turnTag),
          cats: {'think'},
          turn: ti,
          skip: false,
        ));
      }
      for (final t in m.tools) {
        final ask = AskStep.of(t);
        if (ask != null) {
          rows.add((
            node: _tlNode(Icons.alt_route, t.isError ? cs.error : cs.primary),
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
            node: t.children.isNotEmpty
                ? _tlNode(Icons.groups, p.violet)
                : _tlNode(toolIcon(label), t.isError ? cs.error : p.warn),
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
          node: steerAnswer
              ? _tlNode(Icons.front_hand_outlined, cs.primary)
              : _tlNode(Icons.chat_bubble_outline, cs.onSurfaceVariant),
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
    for (final (at, sm) in steers) {
      if (at < turns.length) continue;
      final (sn, sc) = _steerRow(context, sm);
      rows.add((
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
    final rendered = <(Widget, Widget)>[
      for (final r in shown) (r.node, r.content),
    ];
    // 非筛选视图没内容:整块隐藏;筛选模式仍渲染(筛选条 + 空态),点 chip
    // 展开不能是一块空白、没有「显示全部」的出口
    if (rendered.isEmpty && filter == null) return const SizedBox.shrink();
    return Align(
      alignment: Alignment.centerLeft,
      child: _tlPanel(
        context,
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (filter != null) _filterBar(context, filter, shown.length, user),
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
            for (var i = 0; i < rendered.length; i++)
              _tlRow(
                context,
                rendered[i].$1,
                rendered[i].$2,
                last: i == rendered.length - 1,
              ),
          ],
        ),
      ),
    );
  }

  /// 筛选条:「仅显示 <类别名> ×N ……… [显示全部]」,下边细线与行分隔;
  /// 显示全部走 setRunFilter(user, null),同样帧后滚回条的位置
  Widget _filterBar(
    BuildContext context,
    String filter,
    int count,
    UserMsg? user,
  ) {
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
                    style: TextStyle(
                      color: color,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              style: TextStyle(
                fontSize: T.fsMicro,
                color: cs.onSurfaceVariant,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 12),
          Material(
            color: Colors.transparent,
            shape: StadiumBorder(
              side: BorderSide(color: cs.outlineVariant),
            ),
            child: InkWell(
              customBorder: const StadiumBorder(),
              onTap: user == null
                  ? null
                  : () {
                      c.setRunFilter(user, null);
                      _revealStrip(context, user);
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
