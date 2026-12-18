// 决策步骤模型(AskStep / _AskPillState)与折叠条 chips 行的胶囊绘制层(_PhaseRow)
part of 'bubbles.dart';

// ---------------- 决策步骤(ask_user)----------------

/// ask_user 步骤:从 ToolItem 还原问答对。渲染层解析,历史/live 同构——
/// preview = toolPreview 的完整 args JSON(question/options/hint);
/// result = 服务端稳定文案("用户选择了：X" / "用户取消了这次选择…" /
/// "ask_user cancelled…")。解析失败回退普通工具行,不猜状态。
class AskStep {
  final String question;
  final List<String> options;
  final String? hint;
  final String? answer; // 非空=已答;不在 options 里即自定义回答
  final bool cancelled;
  final bool auto; // 倒计时到点按推荐项自动应答(用户没操作),不是用户亲手选的
  final int recommended; // 推荐项索引(preview 的 recommended,越界则 -1 不标)
  const AskStep({
    required this.question,
    this.options = const [],
    this.hint,
    this.answer,
    this.cancelled = false,
    this.auto = false,
    this.recommended = -1,
  });
  bool get pending => !cancelled && answer == null;

  /// Expando 值包装:Expando 存不了 null,解析不成也记一条(坏 preview 每帧不再重试)
  static final _askCache = Expando<_AskBox>();

  /// 非 ask_user 返回 null,调用方回退普通工具行
  static AskStep? of(ToolItem t) {
    if (t.name != 'ask_user') return null;
    // 流式期间每个 delta 都重跑 _timeline,本方法每帧对同一 ToolItem 重入;
    // jsonDecode(preview) 不便宜,按实例身份缓存解析结果(随 ToolItem 回收)
    final box = _askCache[t];
    if (box != null && box.matches(t)) return box.step;
    final step = _parse(t);
    _askCache[t] = _AskBox(t, step);
    return step;
  }

  static AskStep _parse(ToolItem t) {
    var question = t.title.isNotEmpty ? t.title : '决策询问';
    var options = const <String>[];
    String? hint;
    var recommended = -1;
    if (t.preview.isNotEmpty) {
      try {
        final v = jsonDecode(t.preview);
        if (v is Map) {
          final q = v['question'];
          if (q is String && q.isNotEmpty) question = q;
          final o = v['options'];
          if (o is List) {
            options = o
                .map((e) => e.toString())
                .where((e) => e.isNotEmpty)
                .toList();
          }
          final h = v['hint'];
          if (h is String && h.isNotEmpty) hint = h;
          final rec = v['recommended'];
          if (rec is int && rec >= 0) recommended = rec;
        }
      } catch (_) {} // 预览非 JSON:退回普通工具行展示
    }
    if (t.running) {
      return AskStep(
        question: question,
        options: options,
        hint: hint,
        recommended: recommended < options.length ? recommended : -1,
      );
    }
    const picked = '用户选择了：';
    const autoPicked = '用户未操作，已按推荐自动选择：';
    const gaveUp = '用户取消了这次选择';
    final r = t.result.trim();
    final isAuto = r.startsWith(autoPicked);
    final prefix = isAuto ? autoPicked : picked;
    if (r.startsWith(gaveUp) || r.startsWith('ask_user cancelled')) {
      return AskStep(
        question: question,
        options: options,
        hint: hint,
        cancelled: true,
      );
    }
    if (r.startsWith(picked) || isAuto) {
      var answer = r.substring(prefix.length).trim();
      if (isAuto) {
        // 自动应答文案=选项 + 一句给模型的说明:只取选项本体(优先对回 options,否则截到句号)
        final hit = options.where((o) => answer.startsWith(o)).firstOrNull;
        answer = hit ?? answer.split('。').first.trim();
      }
      return AskStep(
        question: question,
        options: options,
        hint: hint,
        answer: answer,
        auto: isAuto,
      );
    }
    if (r.isNotEmpty) {
      // 未知文案(服务端格式未来变化):整段当答案展示
      return AskStep(
        question: question,
        options: options,
        hint: hint,
        answer: r,
      );
    }
    // 无结果且未在跑(历史截断等):按未答收场
    return AskStep(
      question: question,
      options: options,
      hint: hint,
      cancelled: true,
    );
  }
}

/// 解析缓存值:ToolItem 原地复用、字段被后续事件改写(preview 首次即定,
/// title 补名、running/result 收尾翻转),记下解析时的输入做校验,
/// 任一变化即重解析——缓存只对输入未变的调用生效
class _AskBox {
  final String preview, title, result;
  final bool running;
  final AskStep? step; // null = 「解析结果为空」也缓存(Expando 直存不了 null)
  _AskBox(ToolItem t, this.step)
    : preview = t.preview,
      title = t.title,
      running = t.running,
      result = t.result;
  bool matches(ToolItem t) =>
      preview == t.preview &&
      title == t.title &&
      running == t.running &&
      result == t.result;
}

/// 决策步骤选项胶囊态:挂起=线框原色(推荐项线框高亮无勾);已答未选/取消=灰化;选中=浅底+勾
enum _AskPillState { normal, recommended, accent, muted }

/// 折叠条 chips 行 + 胶囊绘制层(agent loop 可视化)。子项横排(间距 2、交叉轴居中),
/// 活动子项背后画一枚半透明胶囊:阶段前进(请求→思考→工具→回复)时在 chip 间滑动;
/// 下一轮回到 ☁ 时(回绕,活动下标往回跳)原位淡出、到 ☁ 再淡入并带一圈亮度脉冲 =
/// "新一轮开始了",不滑回去;run 收敛(无活动)原位淡出。全部只在 paint 层做,子项布局
/// 与条高不变;减少动画时直接跳位。自带 Ticker,过渡结束即停,静止时零开销。
class _PhaseRow extends StatefulWidget {
  final int active; // 活动 chip 下标,-1 = 无(run 已收敛)
  final Color? color; // 胶囊底色,随阶段
  final bool animate;
  // 选中 chip 下标(筛选态,-1 = 无)与类别色:选中底同样由绘制层画
  final int selected;
  final Color? selectedColor;

  /// chips 行外热区(如条高内的纵向余量):布局层把子项整体偏移、size 同步加大,
  /// 让整条高度内点到哪个 chip 区域就命中哪个 chip,不留死区;胶囊矩形按
  /// 子项 offset 量出,自动跟随,不受影响
  final EdgeInsets padding;
  final List<Widget> children;
  const _PhaseRow({
    required this.active,
    required this.color,
    required this.animate,
    this.selected = -1,
    this.selectedColor,
    this.padding = EdgeInsets.zero,
    required this.children,
  });

  @override
  State<_PhaseRow> createState() => _PhaseRowState();
}

class _PhaseRowState extends State<_PhaseRow>
    with SingleTickerProviderStateMixin {
  @override
  Widget build(BuildContext context) => _PhaseRowRender(
    vsync: this,
    active: widget.active,
    color: widget.color,
    animate: widget.animate,
    selected: widget.selected,
    selectedColor: widget.selectedColor,
    padding: widget.padding,
    children: widget.children,
  );
}

class _PhaseRowRender extends MultiChildRenderObjectWidget {
  final TickerProvider vsync;
  final int active;
  final Color? color;
  final bool animate;
  final int selected;
  final Color? selectedColor;
  final EdgeInsets padding;
  const _PhaseRowRender({
    required this.vsync,
    required this.active,
    required this.color,
    required this.animate,
    this.selected = -1,
    this.selectedColor,
    this.padding = EdgeInsets.zero,
    required super.children,
  });

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderPhaseRow(vsync)
        ..active = active
        ..color = color
        ..animate = animate
        ..selected = selected
        ..selectedColor = selectedColor
        ..padding = padding;

  @override
  void updateRenderObject(BuildContext context, _RenderPhaseRow renderObject) {
    renderObject
      ..active = active
      ..color = color
      ..animate = animate
      ..selected = selected
      ..selectedColor = selectedColor
      ..padding = padding;
  }
}

class _PhaseParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderPhaseRow extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _PhaseParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _PhaseParentData> {
  _RenderPhaseRow(TickerProvider vsync) {
    _ticker = vsync.createTicker(_tick);
  }

  static const _gap = 2.0; // chip 间距(与原 Row 内 SizedBox 一致)
  static const _vPad = 7.0; // 胶囊上下各多出 7(chip 面 v8 内,留 1 不出血)
  static const _radius = 7.0;
  static const _idle = 0, _slide = 1, _fadeOut = 2, _fadeIn = 3;
  static const _durations = [
    Duration.zero,
    T.durBase, // 滑动
    T.durFast, // 淡出
    Duration(milliseconds: 180), // 淡入
  ];

  late final Ticker _ticker;
  int _active = -1;
  bool _activeChanged = false;
  Color? _color;
  bool _animate = true;
  int _selected = -1;
  Color? _selectedColor;
  EdgeInsets _padding = EdgeInsets.zero;

  int get active => _active;
  set active(int v) {
    if (v == _active) return;
    _active = v;
    _activeChanged = true;
    markNeedsLayout(); // 目标矩形在 layout 里按活动子项量出来
  }

  Color? get color => _color;
  set color(Color? v) {
    if (v == _color) return;
    _color = v;
    markNeedsPaint();
  }

  bool get animate => _animate;
  set animate(bool v) {
    if (v == _animate) return;
    _animate = v;
    markNeedsLayout();
  }

  // 选中态只画不占布局(矩形按子项 offset 在绘制时量出),markNeedsPaint 够了
  int get selected => _selected;
  set selected(int v) {
    if (v == _selected) return;
    _selected = v;
    markNeedsPaint();
  }

  Color? get selectedColor => _selectedColor;
  set selectedColor(Color? v) {
    if (v == _selectedColor) return;
    _selectedColor = v;
    markNeedsPaint();
  }

  EdgeInsets get padding => _padding;
  set padding(EdgeInsets v) {
    if (v == _padding) return;
    _padding = v;
    markNeedsLayout();
  }

  // 胶囊绘制状态
  Rect? _cap; // 正在画的胶囊(本盒坐标)
  Rect? _from; // 滑动起点
  Rect? _goal; // 当前活动子项背后的目标矩形(null = 无活动)
  int _activeAtCap = -1; // 胶囊当下停在下标(判回绕用)
  double _alpha = 0;
  int _stage = _idle;
  bool _wrap = false; // 淡出后是否要跳到目标再淡入

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _PhaseParentData) {
      child.parentData = _PhaseParentData();
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  // 测试探针(私有类,测试里按 runtimeType 找到后用 dynamic 读)
  Rect? get debugCap => _cap;
  Rect? get debugSelected => _selectedRect();
  double get debugAlpha => _alpha;
  bool get debugTickerActive => _ticker.isActive;

  // 选中胶囊矩形(本盒坐标):与运行胶囊 goal 同一公式(子项外扩 横1/竖7),
  // 无选中(越界/无色)返回 null。选中底与运行胶囊同一几何 ⇒ 条高与 chips
  // 宽度不变、选中/切换不抖布局
  Rect? _selectedRect() {
    if (_selected < 0 || _selected >= childCount || _selectedColor == null) {
      return null;
    }
    // _selected < childCount 已保证 firstChild 与前 _selected 个兄弟都存在
    RenderBox c = firstChild!;
    for (var i = 0; i < _selected; i++) {
      c = childAfter(c)!;
    }
    final cd = c.parentData as _PhaseParentData;
    return Rect.fromLTWH(
      cd.offset.dx - 1,
      cd.offset.dy - _vPad,
      c.size.width + 2,
      c.size.height + 2 * _vPad,
    );
  }

  @override
  double computeMinIntrinsicWidth(double height) =>
      _sumIntrinsicWidth((c) => c.getMinIntrinsicWidth(height)) +
      _padding.horizontal;
  @override
  double computeMaxIntrinsicWidth(double height) =>
      _sumIntrinsicWidth((c) => c.getMaxIntrinsicWidth(height)) +
      _padding.horizontal;
  @override
  double computeMinIntrinsicHeight(double width) =>
      _maxIntrinsicHeight((c) => c.getMinIntrinsicHeight(width)) +
      _padding.vertical;
  @override
  double computeMaxIntrinsicHeight(double width) =>
      _maxIntrinsicHeight((c) => c.getMaxIntrinsicHeight(width)) +
      _padding.vertical;
  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      defaultComputeDistanceToFirstActualBaseline(baseline);

  double _sumIntrinsicWidth(double Function(RenderBox) f) {
    var w = 0.0, n = 0;
    var c = firstChild;
    while (c != null) {
      w += f(c);
      n++;
      c = childAfter(c);
    }
    return w + _gap * math.max(0, n - 1);
  }

  double _maxIntrinsicHeight(double Function(RenderBox) f) {
    var h = 0.0;
    var c = firstChild;
    while (c != null) {
      h = math.max(h, f(c));
      c = childAfter(c);
    }
    return h;
  }

  @override
  void performLayout() {
    var w = 0.0, h = 0.0;
    RenderBox? c = firstChild;
    RenderBox? activeChild;
    var idx = 0;
    while (c != null) {
      c.layout(const BoxConstraints(), parentUsesSize: true);
      w += c.size.width;
      h = math.max(h, c.size.height);
      if (idx == _active) activeChild = c;
      c = childAfter(c);
      idx++;
    }
    size = constraints.constrain(
      Size(
        w + _gap * math.max(0, childCount - 1) + _padding.horizontal,
        h + _padding.vertical,
      ),
    );
    // 横排 + 交叉轴居中,整体偏移进热区(胶囊矩形按 cd.offset 量,自动跟随)
    var x = _padding.left;
    c = firstChild;
    while (c != null) {
      final cd = c.parentData as _PhaseParentData;
      cd.offset = Offset(x, _padding.top + (h - c.size.height) / 2);
      x += c.size.width + _gap;
      c = childAfter(c);
    }
    Rect? goal;
    if (activeChild != null) {
      final ac = activeChild;
      final cd = ac.parentData as _PhaseParentData;
      goal = Rect.fromLTWH(
        cd.offset.dx - 1,
        cd.offset.dy - _vPad,
        ac.size.width + 2,
        ac.size.height + 2 * _vPad,
      );
    }
    if (goal != _goal || _activeChanged) {
      final changed = _activeChanged;
      _activeChanged = false;
      _goal = goal;
      _retarget(changed);
    }
  }

  void _retarget(bool activeChanged) {
    if (!_animate) {
      _ticker.stop();
      _stage = _idle;
      _cap = _goal;
      _alpha = _goal != null ? 1 : 0;
      _activeAtCap = _active;
      markNeedsPaint();
      return;
    }
    final goal = _goal;
    if (goal == null) {
      if (_cap != null && _alpha > 0.001) {
        _wrap = false;
        _begin(_fadeOut);
      } else {
        _cap = null;
        _alpha = 0;
        _settle();
      }
    } else if (_cap == null || _alpha < 0.02) {
      // 首次出现(条刚建/快照恢复到中途):落位后淡入
      _cap = goal;
      _begin(_fadeIn);
    } else if (activeChanged && _active < _activeAtCap) {
      // 回绕(下一轮回到 ☁):原位淡出 → 跳到目标 → 淡入带脉冲
      _wrap = true;
      _begin(_fadeOut);
    } else {
      // 前进或目标矩形微移(计数变宽):滑动
      _from = _cap;
      _begin(_slide);
    }
    markNeedsPaint();
  }

  void _begin(int stage) {
    _stage = stage;
    // stop 会把计时归零:过渡中途改目标就从头走新的一段(原位淡出/滑动被打断时自然)
    _ticker.stop();
    _ticker.start();
  }

  void _settle() {
    _stage = _idle;
    _activeAtCap = _active;
    _ticker.stop();
  }

  void _tick(Duration elapsed) {
    final d = _durations[_stage];
    final t = (elapsed.inMicroseconds / d.inMicroseconds).clamp(0.0, 1.0);
    switch (_stage) {
      case _slide:
        _cap = Rect.lerp(_from, _goal, T.curve.transform(t));
        _alpha = math.min(1.0, _alpha + t);
      case _fadeOut:
        _alpha = 1 - t;
      case _fadeIn:
        _alpha = t;
    }
    if (t >= 1) {
      switch (_stage) {
        case _slide:
          _cap = _goal;
          _alpha = 1;
          _settle();
        case _fadeOut:
          if (_wrap && _goal != null) {
            _cap = _goal;
            _alpha = 0;
            _wrap = false;
            _begin(_fadeIn);
          } else {
            _cap = null;
            _alpha = 0;
            _settle();
          }
        case _fadeIn:
          _alpha = 1;
          _settle();
      }
    }
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    // 选中胶囊(筛选态)先画:同 chip 又跑又选中时运行胶囊在上层盖住它
    final sel = _selectedRect();
    final selColor = _selectedColor;
    if (sel != null && selColor != null) {
      final sr = RRect.fromRectAndRadius(
        sel.shift(offset),
        const Radius.circular(_radius),
      );
      context.canvas.drawRRect(
        sr,
        Paint()..color = selColor.withValues(alpha: 0.24),
      );
      // 1px 描边内收 0.5:整体落在矩形内,不溢出选中区
      context.canvas.drawRRect(
        sr.deflate(0.5),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = selColor.withValues(alpha: 0.6),
      );
    }
    final cap = _cap;
    final color = _color;
    if (cap != null && color != null && _alpha > 0.001) {
      final r = RRect.fromRectAndRadius(
        cap.shift(offset),
        const Radius.circular(_radius),
      );
      context.canvas.drawRRect(
        r,
        Paint()..color = color.withValues(alpha: color.a * _alpha),
      );
      // 淡入时的亮度脉冲:一圈逐渐扩散消失的描边(arrive 光环)
      if (_stage == _fadeIn) {
        final k = 1 - _alpha;
        context.canvas.drawRRect(
          r.inflate(1.5 + 3 * k),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = color.withValues(alpha: color.a * 0.9 * k),
        );
      }
    }
    defaultPaint(context, offset);
  }

  // 热区 = 整行高度且 chip 间无死区:盒内任意点命中水平距离最近的 chip
  // (矩形内距离 0),position 夹进该 chip 矩形后转发,上下 padding 与 chip
  // 间隙都不留死区;胶囊矩形按子项 offset 量出,不受命中逻辑影响。
  // chevron 区与右侧时长区在盒外,仍走外层条的开合
  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    RenderBox? nearest;
    _PhaseParentData? nearestData;
    var best = double.infinity;
    var c = firstChild;
    while (c != null) {
      final cd = c.parentData as _PhaseParentData;
      final rect = cd.offset & c.size;
      final dx = position.dx < rect.left
          ? rect.left - position.dx
          : position.dx > rect.right
          ? position.dx - rect.right
          : 0.0;
      // 同距取先者(<):点到 chip 正中间隙时命中靠左的 chip
      if (dx < best) {
        best = dx;
        nearest = c;
        nearestData = cd;
      }
      c = childAfter(c);
    }
    if (nearest == null || nearestData == null) return false;
    final child = nearest;
    final rect = nearestData.offset & child.size;
    // 右/下边界往内收 1 个精度误差:child.hitTest 的 contains 是半开区间,
    // 恰好落在右/下缘的夹紧点会被排除,又穿透回外层
    final clamped = Offset(
      math.max(
        rect.left,
        math.min(position.dx, rect.right - precisionErrorTolerance),
      ),
      math.max(
        rect.top,
        math.min(position.dy, rect.bottom - precisionErrorTolerance),
      ),
    );
    return result.addWithPaintOffset(
      offset: nearestData.offset,
      position: clamped,
      hitTest: (r, p) => child.hitTest(r, position: p),
    );
  }
}
