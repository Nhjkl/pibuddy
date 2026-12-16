// _TranscriptViewState 气泡构建:用户/错误气泡、日期条、折叠条、时间轴骨架、动作 chip
part of 'bubbles.dart';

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
  /// 内距横 6(间距原型 strip-spacing 2026-12-06 拍板;共用底一起收紧,用户已确认)
  Widget _chipSurface(
    BuildContext context,
    Widget child, {
    VoidCallback? onTap,
  }) {
    final r = BorderRadius.circular(T.rInner);
    return Material(
      color: context.palette.fillSubtle,
      borderRadius: r,
      child: InkWell(
        borderRadius: r,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          child: child,
        ),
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
    // 生命周期 chips(☁→🧠→❓→⚒→✕→🖼→💬),单行排布;顺序即 loop 里的阶段顺序,
    // 胶囊按这个顺序走位
    final chips = <(String, Widget)>[
      if (requests > 0)
        (
          'req',
          _actChip(
            cs,
            Icons.cloud_outlined,
            cs.primary,
            requests,
            running: breath == 'req',
          ),
        ),
      if (segs > 0)
        (
          'think',
          _actChip(
            cs,
            Icons.psychology_alt,
            p.thinking,
            segs,
            running: breath == 'think',
          ),
        ),
      // 决策分岔独立 chip:与普通工具分开计数,挂起中由它呼吸(等回答也是"在工作")
      if (asks.isNotEmpty)
        (
          'ask',
          _actChip(
            cs,
            Icons.alt_route,
            cs.primary,
            asks.length,
            running: breath == 'ask',
          ),
        ),
      if (plain.isNotEmpty)
        (
          'tool',
          _actChip(
            cs,
            Icons.build_outlined,
            p.warn, // 与 ☁ primary 色相拉开(原 p.tool 深色下与 primary 几乎同色)
            plain.length,
            running: breath == 'tool',
          ),
        ),
      if (childs.isNotEmpty)
        (
          'child',
          _actChip(
            cs,
            Icons.groups,
            p.violet,
            childs.length,
            running: breath == 'child',
          ),
        ),
      if (fails > 0)
        (
          'fail',
          _actChip(cs, Icons.cancel_outlined, cs.error, fails, strong: true),
        ),
      if (imgs > 0) ('img', _actChip(cs, Icons.photo_outlined, p.violet, imgs)),
      if (replies > 0)
        (
          'reply',
          _actChip(
            cs,
            Icons.chat_bubble_outline,
            cs.onSurfaceVariant, // 已完成态用中性灰,不和链接/选中色撞色
            replies,
            running: breath == 'reply',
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
      if (replies > 0) '回复×$replies',
      if (dur != null) '用时$dur',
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
                        Icon(
                          open ? Icons.expand_less : Icons.expand_more,
                          size: 14,
                          color: cs.onSurfaceVariant,
                        ),
                        const SizedBox(width: 2),
                        // chips 行自带胶囊绘制层:活动 chip 背后的高亮在 chip 间滑动,
                        // 回绕到 ☁ 时原位淡出再淡入;减少动画时直接跳位
                        _PhaseRow(
                          active: activeIdx,
                          color: capColor,
                          animate: !reduceMotion(context),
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
            onTap: () => user != null ? c.toggleRun(user) : null,
          ),
        ),
      ),
    );
  }

  /// 单个动作 chip:图标 + 计数(次数>1 才显示 ×N,失败恒显),图标↔计数贴死(隙 0);
  /// running 时图标变实(轮廓→填充)+放大脉冲
  Widget _actChip(
    ColorScheme cs,
    IconData icon,
    Color color,
    int count, {
    bool strong = false,
    bool running = false,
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
              color: strong ? color : cs.onSurfaceVariant,
              fontWeight: strong ? FontWeight.w600 : FontWeight.w500,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ],
    );
  }

  // 时间轴/气泡卡片的最大宽度:手机全宽,宽屏限 720 避免超长行
  double _bubbleMax(BuildContext context) =>
      math.min(MediaQuery.sizeOf(context).width - 24, 720.0);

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
    final tag = m.failed ? '发送失败' : (m.steered ? '已插入当前轮' : null);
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
  Widget _timeline(
    BuildContext context,
    List<AssistantMsg> turns, {
    bool skipLastText = false,
  }) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final rows = <(Widget, Widget)>[];
    for (var ti = 0; ti < turns.length; ti++) {
      final m = turns[ti];
      if (m.thinking.isNotEmpty) {
        rows.add((
          _tlNode(Icons.psychology_alt, p.thinking),
          _tlThinking(context, m),
        ));
      }
      for (final t in m.tools) {
        final ask = AskStep.of(t);
        if (ask != null) {
          rows.add((
            _tlNode(Icons.alt_route, t.isError ? cs.error : cs.primary),
            _tlAsk(context, t, ask),
          ));
        } else {
          final label = prettyTool(t.name.isNotEmpty ? t.name : t.id);
          rows.add((
            t.children.isNotEmpty
                ? _tlNode(Icons.groups, p.violet)
                : _tlNode(toolIcon(label), t.isError ? cs.error : p.warn),
            _tlTool(context, t),
          ));
        }
      }
      final isLast = ti == turns.length - 1;
      if (m.text.isNotEmpty && !(isLast && skipLastText)) {
        rows.add((
          _tlNode(Icons.chat_bubble_outline, cs.onSurfaceVariant),
          _tlText(context, m),
        ));
      }
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 6),
        constraints: BoxConstraints(maxWidth: _bubbleMax(context)),
        decoration: BoxDecoration(
          color: cs.surfaceContainer,
          borderRadius: BorderRadius.circular(T.rPanel),
        ),
        child: AnimatedSize(
          duration: T.durBase,
          curve: T.curve,
          alignment: Alignment.topCenter,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < rows.length; i++)
                _tlRow(
                  context,
                  rows[i].$1,
                  rows[i].$2,
                  last: i == rows.length - 1,
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 轨道行:左侧节点圆 + 向下竖线(末行无),右侧内容
  Widget _tlRow(
    BuildContext context,
    Widget node,
    Widget content, {
    bool last = false,
  }) {
    // 不用 IntrinsicHeight:内部代码块的横向滚动文本在 intrinsic 查询下会按
    // “换行后”的高度虚报(布局实际是不换行横向滚动),导致行被撑高、底部留白。
    // 改用 Stack:行高完全由内容自然决定,竖线用 Positioned 拉满剩余高度。
    return Stack(
      children: [
        if (!last)
          Positioned(
            left: 10,
            top: 22,
            bottom: 0,
            width: 2,
            child: ColoredBox(color: context.palette.stroke),
          ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            node,
            const SizedBox(width: 12),
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(bottom: last ? 8 : 16),
                child: content,
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// 节点:彩色淡底圆 + 同色图标(不描边,靠色相区分思考/工具/回复)
  Widget _tlNode(IconData icon, Color color) {
    return Container(
      width: 22,
      height: 22,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color.withValues(alpha: 0.14),
      ),
      child: Icon(icon, size: 12, color: color),
    );
  }
}
