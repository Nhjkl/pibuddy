// 子代理详情页:任务原文卡 / 结果卡 / 过程时间轴;底栏插话输入栏(steer,在
// 工具边界注入子代理上下文)常驻,结束后转只读——子会话已 dispose 无落盘。
// 在跑时 2s 轮询详情接口;并行运行时切换 chips 挂在底栏输入栏下方。过程时间轴
// 与主聊天共用同一套骨架(timeline_skeleton.dart:面板/节点/竖线):工具行点开看
// 命令与结果,思考/回复点开看正文
import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../chat_controller.dart';
import '../models.dart';
import '../tokens.dart';
import '../util.dart';
import 'memo_markdown.dart';
import 'radial_menu.dart';
import 'timeline_skeleton.dart';

part 'child_detail_input.dart';

class ChildDetailPage extends StatefulWidget {
  final ChatController c;
  final ToolItem tool;
  const ChildDetailPage({super.key, required this.c, required this.tool});

  @override
  State<ChildDetailPage> createState() => _ChildDetailPageState();
}

class _ChildDetailPageState extends State<ChildDetailPage> {
  int _sel = 0; // 并行时选中的运行下标
  Map<String, dynamic>? _snap; // 服务端 runSnapshot / 历史记录
  bool _fetching = false;
  int _failStreak = 0; // 连续拉取失败计数,到 5 停轮询(服务重启/会话被删后别空打到 pop)
  Timer? _poll;
  final Set<int> _open = {}; // 轨线里展开的长文本行
  // 已默认展开过的插话回答行,键 "runId:索引":手动收起后轮询快照不再强开;
  // 带 runId 避免并行页签同索引行互相吞(切换页签只清 _open,不清这里)
  final Set<String> _steerSeen = {};
  // 插话输入:初始与请求结束后都回到「进度?」(点发送=再问进度,打字=替换)
  final TextEditingController _steerCtrl = TextEditingController(text: '进度?');
  bool _sending = false; // 插话请求在途:发送键禁用(并行 run 切换 chips 不禁)
  int _steerGen = 0; // 插话发送成功 ++:发送前已发出、尚未回来的轮询快照据此作废(见 _fetch)

  ToolItem get _tool => widget.tool;
  ChatController get _c => widget.c;
  ChildRun get _run => _tool.children[_sel.clamp(0, _tool.children.length - 1)];

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  @override
  void dispose() {
    _poll?.cancel();
    _steerCtrl.dispose();
    super.dispose();
  }

  Future<void> _fetch() async {
    final sid = _c.sessionId;
    if (sid == null || _tool.children.isEmpty || _fetching) return;
    _fetching = true;
    final want = _run.runId;
    final gen = _steerGen;
    var requeued = false; // gen 过期分支:已把 _fetching 交给重拉请求,finally 里别再清
    try {
      final snap = await _c.api!.childDetail(sid, want);
      // 请求在途时可能已切到别的并行 run(_pick),旧响应不得覆盖新页签
      if (!mounted || _run.runId != want) return;
      // 在途期间发送过插话(_steerGen 已 ++):这份快照不含乐观 user 行,整体
      // 覆盖 _snap 会闪掉该行——丢弃并立即重拉(同一 run 的 events 只增不减)
      if (gen != _steerGen) {
        requeued = true;
        _fetching = false;
        _fetch();
        return;
      }
      _failStreak = 0;
      // 插话的回答行默认展开一次:首见索引记入 _steerSeen 并展开(在
      // setState 前收集,用户手动收起后靠 _steerSeen 挡回轮询快照)
      final runId = (snap['runId'] ?? '') as String;
      final evts = (snap['events'] ?? const []) as List;
      final steerFirstSeen = <int>{};
      for (var i = 0; i < evts.length; i++) {
        final ev = evts[i];
        if (ev is Map && ev['steer'] == true && _steerSeen.add('$runId:$i')) {
          steerFirstSeen.add(i);
        }
      }
      setState(() {
        _snap = snap;
        _open.addAll(steerFirstSeen);
      });
      if ((snap['status'] ?? '') == 'running') {
        _poll ??= Timer.periodic(const Duration(seconds: 2), (_) => _fetch());
      } else {
        _poll?.cancel();
        _poll = null;
      }
    } catch (_) {
      // 详情拉不到就退回工具行已有状态(服务端重启/历史会话都可能出现),不弹错
      if (++_failStreak >= 5) {
        _poll?.cancel();
        _poll = null;
      }
    } finally {
      // 只让当前 run 的请求清标志:切页签(_pick)后旧请求在途时,新请求仍需
      // 保持 _fetching=true,旧请求的收尾不得把它盖掉;gen 过期分支同理已交接
      if (want == _run.runId && !requeued) _fetching = false;
    }
  }

  Future<void> _abort() async {
    final sid = _c.sessionId;
    if (sid == null || _tool.children.isEmpty) return;
    try {
      await _c.api!.abortChild(sid, _run.runId);
    } catch (_) {} // 中止尽力而为:失败靠下一轮 _fetch 对齐真实状态
    _fetch();
  }

  /// 发送插话(输入框文本或 chip 固定文本):成功即乐观追加 user 行,并按响应
  /// queued 立即更新 pending(服务端发送瞬间已落轨迹,下轮轮询不会闪掉);
  /// 409 = 子代理已结束
  Future<void> _sendSteer(String raw) async {
    final text = raw.trim();
    if (text.isEmpty || _sending) return;
    if (text.length > 2000) {
      toast(context, '插话太长，最多 2000 字', error: true, small: true);
      return;
    }
    final sid = _c.sessionId;
    if (sid == null) return;
    // await 期间可能已切并行 run,回包只作用于发起时的页签
    final want = _run.runId;
    setState(() => _sending = true);
    try {
      final r = await _c.api!.steerChild(sid, want, text);
      if (!mounted || _run.runId != want) return;
      // 作废发送前已发出、尚未回来的轮询快照(见 _fetch 的 gen 校验)
      _steerGen++;
      setState(() {
        final snap = _snap;
        if (snap != null) {
          snap['events'] = [
            ...((snap['events'] ?? const []) as List),
            {'kind': 'user', 'text': text},
          ];
          // 服务端 queued 即当前待送达数;响应缺该字段时按旧值 +1 兜底
          snap['pending'] =
              (r['queued'] as num?)?.toInt() ??
              ((snap['pending'] ?? 0) as num).toInt() + 1;
        }
        _resetSteerText();
      });
      _fetch();
    } on ApiException catch (e) {
      if (!mounted || _run.runId != want) return;
      toast(
        context,
        e.status == 409 ? '子代理已结束，无法插话' : '插话发送失败',
        error: true,
        small: true,
      );
      _resetSteerText();
      // 409 = 子代理刚结束:立刻拉一次详情,让状态翻成已完成、输入栏转只读
      if (e.status == 409) _fetch();
    } catch (_) {
      // 网络层等非 HTTP 异常:与 ApiException 分支同样提示并重置输入
      if (!mounted || _run.runId != want) return;
      toast(context, '插话发送失败', error: true, small: true);
      _resetSteerText();
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  /// 插话请求结束(成功/失败都算;切页签后晚到的回包不算)把输入框重置为
  /// 「进度?」并全选:点发送 = 再问一次进度,直接打字 = 替换全选文本
  void _resetSteerText() {
    _steerCtrl.text = '进度?';
    _steerCtrl.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _steerCtrl.text.length,
    );
  }

  void _pick(int i) {
    if (i == _sel) return;
    setState(() {
      _sel = i;
      _snap = null;
      _open.clear();
    });
    // 放行一次新请求:旧请求无法取消,但其响应会被 _fetch 里的 want 校验丢弃
    _fetching = false;
    _fetch();
  }

  String _statusLabel(String s) => switch (s) {
    'running' => '运行中',
    'completed' => '已完成',
    'failed' => '失败',
    _ => '已中止',
  };

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final status = (_snap?['status'] ?? _run.status) as String;
    final statusColor = switch (status) {
      'running' => cs.primary,
      'completed' => p.success,
      'failed' => cs.error,
      _ => cs.onSurfaceVariant,
    };
    final events = ((_snap?['events'] ?? const []) as List)
        .whereType<Map<String, dynamic>>()
        .toList();
    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.groups, size: 18, color: p.violet),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                _run.agent,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: T.fsBody),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              _statusLabel(status),
              style: TextStyle(
                fontSize: T.fsMicro,
                fontWeight: FontWeight.w600,
                color: statusColor,
              ),
            ),
          ],
        ),
        actions: [
          if (status == 'running')
            Semantics(
              label: '中止子代理',
              button: true,
              // Transform.scale 只缩视觉、不缩 44×44 热区;按钮缩进 toolbar 高度内,上下留白
              child: Transform.scale(
                scale: 0.8,
                child: BrandDotButton(
                  icon: Icons.stop_rounded,
                  tooltip: '中止子代理',
                  color: cs.error,
                  iconColor: cs.onError,
                  onTap: () {
                    Haptics.alert();
                    _abort();
                  },
                ),
              ),
            ),
        ],
      ),
      // 底栏常驻:并行切换 chips 在上 + 输入栏(结束后只读)在下;SafeArea 包整列,
      // 底部安全区落在输入栏下而不是输入栏与 chips 之间
      bottomNavigationBar: SafeArea(
        top: false,
        child: Container(
          color: cs.surfaceContainerLow,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_tool.children.length > 1) _chips(cs, p),
              ChildSteerBar(
                running: status == 'running',
                pending: ((_snap?['pending'] ?? 0) as num).toInt(),
                sending: _sending,
                controller: _steerCtrl,
                onSend: _sendSteer,
              ),
            ],
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 32),
        children: [
          _taskCard(cs),
          _resultSection(status, cs),
          _processSection(events, status, cs, p),
        ],
      ),
    );
  }

  /// 分支标识:live run 记录优先;历史/重连后 run 是重建对象不带 worktree,
  /// 回退详情快照 _snap(服务端 findHistoricalRun/runSnapshot 都带 worktree);
  /// 快照里非 String/为空视为无,整体仍空则分支行不渲染(保持既有行为)
  String get _branchLabel {
    final b = _run.worktree?['branch'];
    if (b != null && b.isNotEmpty) return b;
    final wt = _snap?['worktree'];
    if (wt is Map) {
      final sb = wt['branch'];
      if (sb is String && sb.isNotEmpty) return sb;
    }
    return '';
  }

  /// 任务原文卡(引用卡样式;只读)。worktree 派工的 run 在 header 行下加分支标识
  Widget _taskCard(ColorScheme cs) {
    final branch = _branchLabel;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '任务',
            style: TextStyle(
              fontSize: T.fsMicro,
              fontWeight: FontWeight.w600,
              color: cs.onSurfaceVariant,
            ),
          ),
          // worktree 派工的 run:分支标识行(同 header 行样式,分支过长截断)
          if (branch.isNotEmpty) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                Icon(
                  Icons.call_split_rounded,
                  size: 13,
                  color: cs.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    branch,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: T.fsMicro,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 4),
          SelectableText(
            _run.task,
            style: TextStyle(
              fontSize: T.fsLabel,
              height: 1.45,
              color: cs.onSurface,
            ),
          ),
        ],
      ),
    );
  }

  /// 并行运行的切换 chips(仅并行时挂在底栏输入栏下方,同输入栏背景)
  Widget _chips(ColorScheme cs, Palette p) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (var i = 0; i < _tool.children.length; i++) _runChip(i, cs, p),
        ],
      ),
    );
  }

  /// 「结果」区:在跑占位(转圈)/ markdown 结果卡 / 没有产出文本
  Widget _resultSection(String status, ColorScheme cs) {
    final result = (_snap?['result'] ?? '') as String;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader('结果'),
        if (result.isEmpty && status == 'running')
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 8),
                Text(
                  '运行中…',
                  style: TextStyle(
                    fontSize: T.fsLabel,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          )
        else if (result.isNotEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(10),
            ),
            child: MemoMarkdown(
              data: result,
              // 底样走 mdSheet:链接/列表/引用/代码块与主聊天同源,主题色显式
              // 落在 span 上,切主题动画期间不烘中间态色;h1/h2 维持本页层级,
              // h3 用 fromTheme 默认(与本区原有层级一致)
              sheet: mdSheet(context, cs, fontSize: T.fsRead, codeSize: 12)
                  .copyWith(
                    h1: TextStyle(
                      fontSize: T.fsBody,
                      height: 1.4,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurface,
                    ),
                    h2: TextStyle(
                      fontSize: T.fsBody,
                      height: 1.4,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurface,
                    ),
                  ),
              // 结果区是裸 markdown 渲染(无 pre 代码块组件);轮询期间 data
              // 不变时由 MemoMarkdown 复用同一 MarkdownBody,不再每 2s 重解析
              builders: const {},
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              '没有产出文本',
              style: TextStyle(fontSize: T.fsLabel, color: cs.onSurfaceVariant),
            ),
          ),
      ],
    );
  }

  /// 「过程」区:header 计数 = 实际渲染行数(未知 kind 不占行不计);
  /// 非 running 且一行都渲染不出时整区(含 header)不显示
  Widget _processSection(
    List<Map<String, dynamic>> events,
    String status,
    ColorScheme cs,
    Palette p,
  ) {
    // 先收集实际渲染的行:header 计数与整区显隐都以它为准。
    // 时间轴里最后 pending 条 user 行还没送达(交付按顺序,最早的先送达)
    final pending = ((_snap?['pending'] ?? 0) as num).toInt();
    final waitingSteers = <int>{};
    for (
      var i = events.length - 1;
      i >= 0 && waitingSteers.length < pending;
      i--
    ) {
      if ((events[i]['kind'] ?? '') == 'user') waitingSteers.add(i);
    }
    // 行三元组 = (来源标识, 节点, 内容):轮询重建时事件列表只追加,
    // 按来源标识给行加 key,列表位置上的内容换了 State 才跟着重建
    // (不按 key 会按下标复用,新内容被塞进旧行的 CodeBlockView/RemoteImage)
    final rows = <(Object, Widget, Widget)>[];
    for (var i = 0; i < events.length; i++) {
      final row = _eventRow(events[i], i, cs, p, waitingSteers);
      if (row != null) rows.add((('evt', i), row.$1, row.$2));
    }
    final running = status == 'running';
    if (!running && rows.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader('过程 · ${rows.length}'),
        if (running && rows.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              '等待事件…',
              style: TextStyle(fontSize: T.fsLabel, color: cs.onSurfaceVariant),
            ),
          )
        else
          _processTimeline(rows, running, cs, p),
      ],
    );
  }

  Widget _runChip(int i, ColorScheme cs, Palette p) {
    final r = _tool.children[i];
    final selected = i == _sel;
    final color = switch (r.status) {
      'running' => cs.primary,
      'completed' => p.success,
      'failed' => cs.error,
      _ => cs.onSurfaceVariant,
    };
    return InkWell(
      borderRadius: BorderRadius.circular(T.rPill),
      onTap: () => _pick(i),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected
              ? p.violet.withValues(alpha: 0.16)
              : cs.surfaceContainerHighest.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(T.rPill),
          border: Border.all(color: selected ? p.violet : Colors.transparent),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.groups, size: 13, color: color),
            const SizedBox(width: 4),
            Text(
              '${r.agent} · ${_statusLabel(r.status)}',
              style: TextStyle(
                fontSize: T.fsMicro,
                fontWeight: FontWeight.w500,
                color: selected ? cs.onSurface : cs.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionHeader(String text) {
    return Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 4),
      child: Text(
        text,
        style: TextStyle(
          fontSize: T.fsMicro,
          fontWeight: FontWeight.w600,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  /// 过程时间轴面板:行已由 _processSection 按可渲染事件收集,运行中末尾
  /// 追加"在跑"行。与主聊天同款骨架(tlPanel/tlRow,见 timeline_skeleton.dart)
  Widget _processTimeline(
    List<(Object, Widget, Widget)> rows,
    bool running,
    ColorScheme cs,
    Palette p,
  ) {
    if (running) {
      final rr = _runningRow(cs, p);
      rows.add(('running', rr.$1, rr.$2));
    }
    return tlPanel(
      context,
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (ri, r) in rows.indexed)
            KeyedSubtree(
              key: ValueKey(r.$1),
              child: tlRow(context, r.$2, r.$3, last: ri == rows.length - 1),
            ),
        ],
      ),
    );
  }

  /// 事件 → (节点, 内容);未知 kind 返回 null 跳过不占行
  (Widget, Widget)? _eventRow(
    Map<String, dynamic> e,
    int i,
    ColorScheme cs,
    Palette p,
    Set<int> waitingSteers,
  ) {
    return switch ((e['kind'] ?? '') as String) {
      'tool' => _toolRow(e, i, cs, p),
      'reply' =>
        e['steer'] == true ? _steerAnswerRow(e, i, cs) : _replyRow(e, i, cs),
      'think' => _thinkRow(e, i, cs, p),
      'user' => _userSteerRow(e, cs, waiting: waitingSteers.contains(i)),
      _ => null,
    };
  }

  /// 插话行:淡底圆角容器全文展示(不折叠);最后 pending 条(还没被子代理
  /// 读到)行尾带「等送达」,交付后由下轮轮询摘掉。文本卡与主聊天时间轴共用(steerCard)
  (Widget, Widget) _userSteerRow(
    Map<String, dynamic> e,
    ColorScheme cs, {
    required bool waiting,
  }) {
    final text = (e['text'] ?? '') as String;
    return (
      tlNode(Icons.front_hand_outlined, cs.primary),
      steerCard(context, text, waiting: waiting),
    );
  }

  /// 工具行:头 = label · title(带 ≥1s 耗时/失败叉),点开看命令(preview)与结果;
  /// 旧历史事件没有 preview/result 时不可展开(无箭头不可点)
  (Widget, Widget) _toolRow(
    Map<String, dynamic> e,
    int i,
    ColorScheme cs,
    Palette p,
  ) {
    final label = prettyTool((e['name'] ?? '') as String);
    final title = ((e['title'] ?? '') as String).trim();
    final cmd = (e['preview'] ?? '') as String;
    final res = (e['result'] ?? '') as String;
    final err = e['isError'] == true;
    final dur = (e['durMs'] as num?)?.toInt();
    final expandable = cmd.isNotEmpty || res.isNotEmpty;
    final openNow = expandable && _open.contains(i);
    return (
      tlNode(toolIcon(label), err ? cs.error : p.warn),
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          tlToolHead(
            context,
            text: title.isNotEmpty && title != label
                ? '$label · $title'
                : label,
            isError: err,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // 耗时只显示 ≥1s 的:短工具满屏 0s 是噪音,长命令的秒数有信息量
                if (dur != null && dur >= 1000) ...[
                  Text(
                    fmtDur(dur),
                    style: TextStyle(
                      fontSize: T.fsMicro,
                      height: 1.2,
                      fontWeight: FontWeight.w500,
                      color: cs.onSurfaceVariant,
                      fontFeatures: T.tabular,
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                err
                    ? Icon(Icons.close, size: 15, color: cs.error)
                    : Icon(Icons.check, size: 14, color: p.success),
              ],
            ),
            open: openNow,
            onTap: expandable
                ? () => setState(() => openNow ? _open.remove(i) : _open.add(i))
                : null,
            chevron: expandable,
          ),
          if (openNow) ...[
            if (cmd.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: tlCmdBlock(label, cmd),
              ),
            if (res.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: tlResultBlock(context, label, res, isError: err),
              ),
          ],
        ],
      ),
    );
  }

  /// 回复行:点开“回复 · N字”看 markdown 正文(与主聊天回复行同款)
  (Widget, Widget) _replyRow(Map<String, dynamic> e, int i, ColorScheme cs) {
    final text = (e['text'] ?? '') as String;
    final openNow = _open.contains(i);
    return (
      tlNode(Icons.chat_bubble_outline, cs.onSurfaceVariant),
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          foldBar(
            context,
            label: '回复 · ${fmtTok(text.length)}字',
            open: openNow,
            color: cs.tertiary,
            onToggle: () =>
                setState(() => openNow ? _open.remove(i) : _open.add(i)),
          ),
          if (openNow) _replyBody(text, cs),
        ],
      ),
    );
  }

  /// 回复正文(展开态):淡底 markdown 内滚,长按复制(对齐主聊天回复正文);
  /// 插话的回答行同款共用
  Widget _replyBody(String text, ColorScheme cs) => GestureDetector(
    onLongPress: () => copyText(context, text),
    child: foldBody(
      color: cs.tertiary.withValues(alpha: 0.10),
      child: MemoMarkdown(
        data: text,
        sheet: tlSheet(context, cs),
        onTapLink: (href) => openLink(context, href),
      ),
    ),
  );

  /// 插话的回答行:节点图标与插话行同款(front_hand);轮询快照首见时默认
  /// 展开一次(见 _fetch),手动收起不再强开。行头 = 「插话的回答」+ 首句
  /// 预览(首个换行前的文字,超 40 字截断),正文与普通回复行同款
  (Widget, Widget) _steerAnswerRow(
    Map<String, dynamic> e,
    int i,
    ColorScheme cs,
  ) {
    final text = (e['text'] ?? '') as String;
    final firstLine = text.split('\n').first;
    final preview = clip(firstLine, 40);
    final openNow = _open.contains(i);
    return (
      tlNode(Icons.front_hand_outlined, cs.primary),
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(T.rTiny),
            onTap: () =>
                setState(() => openNow ? _open.remove(i) : _open.add(i)),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  Text(
                    '插话的回答',
                    style: TextStyle(
                      fontSize: T.fsLabel,
                      height: 1.3,
                      color: cs.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      preview,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: T.fsLabel,
                        height: 1.3,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Icon(
                    openNow ? Icons.expand_less : Icons.expand_more,
                    size: 15,
                    color: cs.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
          if (openNow) _replyBody(text, cs),
        ],
      ),
    );
  }

  /// 思考行:点开“思考 · N字”看全文(纯文本,同主聊天思考行)
  (Widget, Widget) _thinkRow(
    Map<String, dynamic> e,
    int i,
    ColorScheme cs,
    Palette p,
  ) {
    final text = (e['text'] ?? '') as String;
    final openNow = _open.contains(i);
    return (
      tlNode(Icons.psychology_alt, p.thinking),
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          foldBar(
            context,
            label: '思考 · ${fmtTok(text.length)}字',
            open: openNow,
            color: p.thinking,
            onToggle: () =>
                setState(() => openNow ? _open.remove(i) : _open.add(i)),
          ),
          if (openNow)
            foldBody(
              color: p.thinkingBg,
              child: SelectableText(
                text,
                style: TextStyle(
                  fontSize: T.fsLabel,
                  height: T.lhRead,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 在跑行(仅运行中,末行):curTool 非空 → 正在跑的工具行(转圈,不可展开);
  /// 空(等接口/思考中)→ “运行中…”占位
  (Widget, Widget) _runningRow(ColorScheme cs, Palette p) {
    final curTool = (_snap?['curTool'] ?? '') as String;
    final curTitle = (_snap?['curTitle'] ?? '') as String;
    if (curTool.isNotEmpty) {
      final label = prettyTool(curTool);
      return (
        tlNode(toolIcon(label), p.warn),
        tlToolHead(
          context,
          text: curTitle.isNotEmpty && curTitle != label
              ? '$label · $curTitle'
              : label,
          isError: false,
          trailing: const SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          open: false,
          chevron: false,
        ),
      );
    }
    return (
      tlNode(Icons.cloud_outlined, cs.primary),
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text(
          '运行中…',
          style: TextStyle(
            fontSize: T.fsLabel,
            height: 1.3,
            color: cs.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
