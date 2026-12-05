import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:url_launcher/url_launcher.dart';

import '../chat_controller.dart';
import '../models.dart';
import '../tokens.dart';
import '../util.dart';
import 'code_block.dart';
import 'typing.dart';
import 'remote_image.dart';

// ---------------- 消息气泡区 ----------------

/// 气泡圆角语法:靠"尾巴"的一角收小,左右各一侧;其余三角同一半径
const _botRadius = BorderRadius.only(
  topLeft: Radius.circular(T.rBubble),
  topRight: Radius.circular(T.rBubble),
  bottomLeft: Radius.circular(6),
  bottomRight: Radius.circular(T.rBubble),
);
const _userRadius = BorderRadius.only(
  topLeft: Radius.circular(T.rBubble),
  topRight: Radius.circular(T.rBubble),
  bottomLeft: Radius.circular(T.rBubble),
  bottomRight: Radius.circular(6),
);

/// 时间戳 / 计数等辅助小字
TextStyle _micro(ColorScheme cs, {double alpha = 0.75}) => TextStyle(
  fontSize: T.fsMicro,
  height: 1.2,
  color: cs.onSurfaceVariant.withValues(alpha: alpha),
);

void openLink(BuildContext context, String? href) async {
  if (href == null) return;
  final u = Uri.tryParse(href);
  if (u == null || !u.hasScheme || !await canLaunchUrl(u)) {
    if (context.mounted)
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('无法打开链接: $href')));
    return;
  }
  await launchUrl(u, mode: LaunchMode.externalApplication);
}

void copyText(BuildContext context, String text) {
  Clipboard.setData(ClipboardData(text: text));
  ScaffoldMessenger.of(context).hideCurrentSnackBar();
  ScaffoldMessenger.of(context).showSnackBar(
    const SnackBar(content: Text('已复制'), duration: Duration(milliseconds: 900)),
  );
}

/// 长按答案气泡:复制全文 / 重新生成(拿它之前最近一条用户消息重发)
void assistantActions(BuildContext context, ChatController c, AssistantMsg m) {
  // 找到这条答案之前的最近一条用户消息,作为“重新生成”的提问
  final idx = c.items.indexOf(m);
  UserMsg? q;
  for (var i = idx - 1; i >= 0; i--) {
    if (c.items[i] is UserMsg) {
      q = c.items[i] as UserMsg;
      break;
    }
  }
  showModalBottomSheet(
    context: context,
    showDragHandle: true,
    builder: (bctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.copy_outlined),
            title: const Text('复制全文'),
            subtitle: const Text('保留 Markdown 源码,可粘贴到编辑器'),
            onTap: () {
              Navigator.pop(bctx);
              copyText(context, m.text);
            },
          ),
          ListTile(
            leading: const Icon(Icons.refresh_rounded),
            title: const Text('重新生成'),
            subtitle: Text(
              q == null
                  ? '找不到对应的提问'
                  : c.busy
                  ? '任务进行中,先终止再重试'
                  : '用同一条提问再问一次: “${q.text.length > 24 ? '${q.text.substring(0, 24)}…' : q.text}”',
            ),
            enabled: q != null && !c.busy,
            onTap: q == null || c.busy
                ? null
                : () {
                    Navigator.pop(bctx);
                    c.input.text = q!.text;
                    c.send();
                  },
          ),
          const SizedBox(height: T.sp2),
        ],
      ),
    ),
  );
}

/// 长按用户气泡:复制 / 编辑重发
void userActions(BuildContext context, ChatController c, UserMsg m) {
  showModalBottomSheet(
    context: context,
    showDragHandle: true,
    builder: (bctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.copy_outlined),
            title: const Text('复制内容'),
            onTap: () {
              Navigator.pop(bctx);
              copyText(bctx, m.text);
            },
          ),
          ListTile(
            leading: const Icon(Icons.edit_outlined),
            title: const Text('编辑重发(放回输入框)'),
            onTap: () {
              Navigator.pop(bctx);
              c.input.text = m.text;
            },
          ),
          const SizedBox(height: T.sp2),
        ],
      ),
    ),
  );
}

// 独立成行的绝对路径且以图片扩展名结尾 → 视为上传图片,气泡内回显
final _imgPathRe = RegExp(
  r'^/\S+\.(?:jpe?g|png|gif|webp|bmp)$',
  caseSensitive: false,
);
final _wsRe = RegExp(r'\s+');

/// 工具名 → 专属图标:折叠条/时间轴统一,识别不了的回退通用工具图标
IconData toolIcon(String n) {
  final s = n.toLowerCase();
  if (s.contains('bash') ||
      s.contains('shell') ||
      s.contains('terminal') ||
      s.contains('exec'))
    return Icons.terminal;
  if (s.contains('web') ||
      s.contains('browser') ||
      s.contains('http') ||
      s.contains('url'))
    return Icons.public;
  if (s.contains('figma') || s.contains('design')) return Icons.design_services;
  if (s.contains('screenshot') ||
      s.contains('image') ||
      s.contains('photo') ||
      s.contains('vision'))
    return Icons.image_outlined;
  if (s.contains('delegate') || s.contains('agent')) return Icons.groups;
  if (s.contains('edit') || s.contains('patch') || s.contains('modify'))
    return Icons.edit_outlined;
  if (s.contains('write') || s.contains('save') || s.contains('create'))
    return Icons.save_outlined;
  if (s.contains('compress')) return Icons.compress;
  if (s.contains('read') || s.contains('view') || s.contains('cat'))
    return Icons.description_outlined;
  if (s.contains('grep') || s.contains('search') || s == 'rg') {
    return Icons.search;
  }
  if (s == 'fd' ||
      s.contains('find') ||
      s.contains('glob') ||
      s.contains('folder'))
    return Icons.folder_open;
  return Icons.build_circle_outlined;
}

/// 消息列表:按"用户消息开一轮,收敛后的过程折叠成条,答案气泡展开"分组渲染
class TranscriptView extends StatefulWidget {
  final ChatController c;
  final ScrollController? scroll;
  /// 贴底开关与用户拖动标记(ChatScreen 传入):拖动中或已放弃贴底时,
  /// 打字机增长不再程序化拉底,否则慢速拖动会被逐帧吞掉。
  final bool stick;
  final bool userDragging;
  const TranscriptView(
    this.c, {
    super.key,
    this.scroll,
    this.stick = true,
    this.userDragging = false,
  });

  @override
  State<TranscriptView> createState() => _TranscriptViewState();
}

/// 自订阅 controller:流式增量只重建本列表,不再连带整页
/// (ChatScreen 已改结构签名门控,每条通知不再全页 setState)。
class _TranscriptViewState extends State<TranscriptView> {
  @override
  void initState() {
    super.initState();
    widget.c.addListener(_onData);
  }

  @override
  void didUpdateWidget(covariant TranscriptView old) {
    super.didUpdateWidget(old);
    if (!identical(old.c, widget.c)) {
      old.c.removeListener(_onData);
      widget.c.addListener(_onData);
    }
  }

  @override
  void dispose() {
    widget.c.removeListener(_onData);
    super.dispose();
  }

  void _onData() => setState(() {});

  /// 原 StatelessWidget 的字段访问兼容:类内大量方法直接用 `c`/`stick` 等裸名
  ChatController get c => widget.c;
  bool get stick => widget.stick;
  bool get userDragging => widget.userDragging;
  ScrollController? get scroll => widget.scroll;

  @override
  Widget build(BuildContext context) {
    final blocks = _blocks();
    // 结构收缩(切会话/删轮次)→ 缓存全部作废,防止旧 key 撞新对象
    if (blocks.length < _lastBlocks) _wCache.clear();
    _lastBlocks = blocks.length;
    return ListView.builder(
      controller: widget.scroll,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      addAutomaticKeepAlives: false, // 静态块离屏即卸载:滚动/流式期间只物化视口内的块
      itemCount: blocks.length,
      // 块级 key:块顺序增删/合并态切换时只重排 diff,不整列表重建;
      // child 指纹未变时返回同一实例,Flutter 短路整棵子树(增量物化,
      // 流式期间只有尾块真正重建)。代价:块内构建期烘入的 palette/字号
      // 在主题运行时变化时不会重烘(本项目 palette 固定,可接受)
      itemBuilder: (context, i) => KeyedSubtree(
        key: blocks[i].key,
        child: _buildBlockCached(context, blocks[i]),
      ),
    );
  }

  final Map<Key, MapEntry<int, Widget>> _wCache = {};
  int _lastBlocks = 0;

  /// 指纹命中 → 返回上次物化的同一 widget 实例(子树短路);
  /// 未命中才真构建并入库。缓存规模兜底:超界(久远陈旧条目)整体清空重建。
  Widget _buildBlockCached(BuildContext context, _Block b) {
    final fp = b.fingerprint;
    final hit = _wCache[b.key];
    if (hit != null && hit.key == fp) return hit.value;
    final w = _buildBlock(context, b);
    if (_wCache.length > _lastBlocks * 2 + 64) _wCache.clear();
    _wCache[b.key] = MapEntry(fp, w);
    return w;
  }

  /// 打字机逐字增长时列表也会长高,但 controller 没有通知,ChatScreen 不会自动贴底;
  /// 这里在每帧增长后补一次:仍然贴底状态(距底 <60,与 ChatScreen 的 stick 阈值一致)才追平。
  void _stickToBottom() {
    if (!widget.stick || widget.userDragging) return;
    final s = widget.scroll;
    if (s == null || !s.hasClients) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!s.hasClients) return;
      final max = s.position.maxScrollExtent;
      final gap = max - s.offset;
      if (gap > 0 && gap < 60) s.jumpTo(max);
    });
  }

  /// 分块描述:轻量对象(只存消息引用与合并标志),每条通知重建它很便宜;
  /// widget 在 itemBuilder 里按需物化,屏外的几百条历史不再跟着每条 SSE 重建
  List<_Block>? _cachedBlocks;
  int _blocksSig = -1;

  List<_Block> _blocks() {
    final out = <_Block>[];
    final c = widget.c;
    final items = c.items;
    // 块结构只由消息序列/开合态/busy 等决定,与文本内容无关。
    // 先算廉价结构签名(O(N) 纯整数混合,~0.1ms@2000条),未变则直接复用
    // 上次的块列表——流式出字时块对象不变,仅尾块指纹变,增量物化接管
    var sig = Object.hash(items.length, identityHashCode(items.isEmpty ? null : items.first), c.busy, c.connected, c.temp, c.settings.compact);
    for (final it in items) {
      sig = (sig ^ identityHashCode(it)) * 0x9E3779B1 & 0x7FFFFFFF;
      if (it is UserMsg) {
        sig = (sig ^ ((it.runOpen ? 2 : 0) | (it.failed ? 4 : 0) | (it.steered ? 8 : 0))) * 0x9E3779B1 & 0x7FFFFFFF;
      } else if (it is AssistantMsg) {
        sig = (sig ^ ((it.streaming ? 16 : 0) | (it.stopNote.length << 5) | (it.tools.length << 10))) * 0x9E3779B1 & 0x7FFFFFFF;
      }
    }
    if (sig == _blocksSig && _cachedBlocks != null) return _cachedBlocks!;
    final compact = c.settings.compact; // 简洁模式:不渲染折叠条与中间过程时间轴
    var run = <AssistantMsg>[];
    UserMsg? curUser;
    UserMsg? lastUser; // 末尾的用户消息:它这一轮就是"当前任务"
    for (final it in items) {
      if (it is UserMsg) lastUser = it;
    }
    String? lastDay; // 上一条用户消息所在日的标签,用于跨天插入分隔
    void flush() {
      // 等接口 = 当前任务在跑,但没有进行中的轮次(没有轮/末轮已结束)且没工具在跑:
      // message_end 之后到下一段思考之前,模型在等 API
      final toolRunning = run.any((a) => a.tools.any((t) => t.running));
      final waiting =
          c.busy &&
          identical(curUser, lastUser) &&
          (run.isEmpty || !run.last.streaming) &&
          !toolRunning;
      if (run.isEmpty) {
        // 初始等接口:详细模式出折叠条(☁ 呼吸),简洁模式出呼吸点卡,
        // 两种模式都从头就有"在工作中"的归属
        if (waiting) {
          if (compact) {
            out.add(const _DotsBlock());
          } else {
            out.add(_StripBlock(curUser, const [], null, waiting: true));
          }
        }
        return;
      }
      // 规则只有一条:全部轮次(含正在跑的末轮)都归折叠条,谁在工作谁的图标呼吸——
      // 末轮不再单独出 meta 胶囊(生灭会带着整页跳);气泡只负责答案。
      // 想看过程点折叠条开时间轴,收起即消失
      final live = run.last.streaming;
      final hasMeta = run.any(
        (a) => a.thinking.isNotEmpty || a.tools.isNotEmpty || a.thinkOpen,
      );
      if ((hasMeta || waiting) && !compact) {
        out.add(_StripBlock(curUser, run, run.last.ts, waiting: waiting));
        if (curUser?.runOpen == true) {
          // 已收敛时末轮文本由答案气泡展示,时间轴里跳过;live 中则不跳
          out.add(_TimelineBlock(curUser, run, skipText: !live));
        }
        out.add(_TurnBlock(run.last));
      } else {
        out.add(_TurnBlock(run.last));
        // 简洁模式轮间空档(等接口/等下一轮):末轮答案下继续呼吸点,
        // "在工作中"的信号不中断
        if (compact && waiting) out.add(const _DotsBlock());
      }
      run = [];
    }

    for (final it in c.items) {
      if (it is UserMsg) {
        flush();
        curUser = it;
        // 时间分隔:与上一条用户消息不在同一天 → 插一条日期胶囊(今天/昨天/x月x日)
        final label = _dayLabel(it.ts);
        if (label != null && label != lastDay) {
          out.add(_DateBlock(label, it.ts!));
          lastDay = label;
        }
        out.add(_UserBlock(it));
      } else if (it is AssistantMsg) {
        run.add(it);
      } else if (it is ErrorMsg) {
        out.add(_ErrorBlock(it));
      }
    }
    flush();
    _blocksSig = sig;
    _cachedBlocks = out;
    return out;
  }

  Widget _buildBlock(BuildContext context, _Block b) {
    if (b is _UserBlock) return _userBubble(context, b.m);
    if (b is _ErrorBlock) return _errorBubble(context, b.m);
    if (b is _StripBlock)
      return _runStrip(
        context,
        b.user,
        b.turns,
        b.lastTs,
        waiting: b.waiting,
      );
    if (b is _TimelineBlock)
      return _timeline(context, b.turns, skipLastText: b.skipText);
    if (b is _TurnBlock) return _assistantTurn(context, b.m);
    if (b is _DotsBlock) return _compactDotsBubble(context);
    if (b is _DateBlock) return _dateDivider(context, b.label);
    throw StateError('unknown block: $b');
  }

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
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: child,
        ),
      ),
    );
  }

  /// 折叠条:一轮的生命周期 chips ☁请求 → 🧠思考 → ⚧工具×N → 💬回复,耗时右对齐收尾。
  /// 谁在工作谁的图标变实+皮球弹跳(同尺寸原地替换,宽度不变,零抖动);
  /// chips 贴左单行排布,FittedBox 兑底:窄屏不折行,超宽才等比缩小;耗时贴右不缩。
  /// 次数全是"事件到了 +1"的一次性变化,没有随 delta 跳的文字。
  Widget _runStrip(
    BuildContext context,
    UserMsg? user,
    List<AssistantMsg> turns,
    int? lastTs, {
    bool waiting = false,
  }) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final open = user?.runOpen == true;
    final liveTurn = turns.isNotEmpty && turns.last.streaming ? turns.last : null;
    final thinking = liveTurn?.thinkOpen == true;
    final tools = turns.expand((a) => a.tools).toList();
    final asks = tools.where((t) => t.name == 'ask_user').toList();
    final plain = tools.where((t) => t.name != 'ask_user').toList();
    final toolRunning = plain.any((t) => t.running);
    final askRunning = asks.any((t) => t.running);
    final replying = liveTurn != null &&
        !thinking &&
        !toolRunning &&
        !askRunning &&
        liveTurn.text.isNotEmpty;
    // 请求数 = 已开始的轮数(一轮 = 一次 API 调用),正在等接口再 +1
    final requests = turns.length + (waiting ? 1 : 0);
    final segs = turns.fold<int>(0, (s, a) => s + a.thinkSegs);
    final replies = turns.where((a) => a.text.isNotEmpty).length;
    // 工具不分类:bash/读写/搜索/MCP 全算一个 ⚧,条上只看"调了几次、有没有在跑"
    final fails = tools.where((t) => t.isError).length;
    final dur = (user?.ts != null && lastTs != null && lastTs > user!.ts!)
        ? fmtDur(lastTs - user.ts!)
        : null;
    // 尾部:仅耗时,贴右;还没结束(lastTs 未到)时不显示
    final tail = dur;
    // 生命周期 chips(☁→🧠→曦→✕→💬),单行排布
    final chips = <Widget>[
      if (requests > 0)
        _actChip(
          cs,
          Icons.cloud_outlined,
          cs.primary,
          requests,
          running: waiting,
        ),
      if (segs > 0)
        _actChip(
          cs,
          Icons.psychology_alt,
          p.thinking,
          segs,
          running: thinking,
        ),
      // 决策分岔独立 chip:与普通工具分开计数,挂起中由它呼吸(等回答也是"在工作")
      if (asks.isNotEmpty)
        _actChip(
          cs,
          Icons.alt_route,
          cs.primary,
          asks.length,
          running: askRunning,
        ),
      if (plain.isNotEmpty)
        _actChip(
          cs,
          Icons.build_outlined,
          p.tool,
          plain.length,
          running: toolRunning,
        ),
      if (fails > 0) _actChip(cs, Icons.cancel_outlined, cs.error, fails, strong: true),
      if (replies > 0)
        _actChip(
          cs,
          Icons.chat_bubble_outline,
          cs.tertiary,
          replies,
          running: replying,
        ),
    ];
    final k = user != null
        ? (c.strips[user] ??= RunStripAnchor()).key
        : null; // 浮动收起胶囊靠它定位
    return Align(
      key: k,
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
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
                      const SizedBox(width: 6),
                      for (var i = 0; i < chips.length; i++) ...[
                        if (i > 0) const SizedBox(width: 7),
                        chips[i],
                      ],
                    ],
                  ),
                ),
              ),
              // 尾注(耗时)独立于 FittedBox:贴右,窄屏时 chips 缩、时间不缩
              if (tail != null) ...[
                const SizedBox(width: 6),
                Text(
                  tail,
                  style: TextStyle(
                    fontSize: T.fsMicro,
                    height: 1.2,
                    fontWeight: FontWeight.w500,
                    color: cs.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ],
          ),
          onTap: () => user != null ? c.toggleRun(user) : null,
        ),
      ),
    );
  }

  /// 单个动作 chip:图标 + 计数(次数>1 才显示 ×N,失败恒显);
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
          const SizedBox(width: 2),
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

  Widget _userBubble(BuildContext context, UserMsg m) {
    final cs = Theme.of(context).colorScheme;
    final imgs = <String>[];
    final restWords = <String>[];
    for (final w in m.text.split(_wsRe)) {
      (_imgPathRe.hasMatch(w) ? imgs : restWords).add(w);
    }
    final rest = restWords.join(' ').trim();
    final ts = fmtTs(m.ts);
    final tag = m.failed ? '发送失败' : (m.steered ? '已插入当前轮' : null);
    final meta = tag == null ? ts : '$tag${ts.isEmpty ? '' : ' · $ts'}';
    return Align(
      alignment: Alignment.centerRight,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          GestureDetector(
            onLongPress: () => userActions(context, c, m),
            child: Container(
              margin: const EdgeInsets.symmetric(vertical: 4),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              constraints: BoxConstraints(
                maxWidth: MediaQuery.of(context).size.width - 24,
              ),
              decoration: BoxDecoration(
                gradient: T.bubbleGradient,
                borderRadius: _userRadius,
                boxShadow: context.palette.shadowBrand,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final p in imgs)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: RemoteImage(c.api, p, key: ValueKey(p)),
                    ),
                  if (rest.isNotEmpty)
                    SelectableText(
                      rest,
                      style: const TextStyle(
                        color: T.textOnGradient,
                        fontSize: T.fsRead,
                        height: 1.45,
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (meta.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 8, top: 2, bottom: 2),
              child: Text(meta, style: m.failed ? _micro(cs).copyWith(color: cs.error, fontWeight: FontWeight.w600) : _micro(cs)),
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
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width - 24,
        ),
        decoration: BoxDecoration(
          color: cs.error.withValues(alpha: 0.12),
          borderRadius: _botRadius,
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
                  color: cs.error,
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

  /// 答案气泡的 markdown 样式(每次 build 重建 sheet 很便宜;markdown 解析由 _MemoMarkdown 挡)
  MarkdownStyleSheet _answerSheet(BuildContext context, ColorScheme cs) {
    final p = context.palette;
    return MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
      p: const TextStyle(fontSize: T.fsRead, height: T.lhRead),
      a: TextStyle(
        color: cs.primary,
        decoration: TextDecoration.underline,
        decorationColor: cs.primary.withValues(alpha: 0.5),
      ),
      code: TextStyle(
        fontSize: 13,
        height: 1.4,
        color: cs.primary,
        backgroundColor: cs.onSurface.withValues(alpha: 0.08),
      ),
      codeblockPadding: const EdgeInsets.symmetric(
        horizontal: 14,
        vertical: 12,
      ),
      codeblockDecoration: BoxDecoration(
        color: p.codeBg,
        borderRadius: BorderRadius.circular(T.rCode),
      ),
      blockquoteDecoration: BoxDecoration(
        border: Border(left: BorderSide(color: p.stroke, width: 3)),
      ),
      listBullet: const TextStyle(fontSize: T.fsRead, height: T.lhRead),
      tableHead: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
      tableBody: const TextStyle(fontSize: 13, height: 1.4),
    );
  }

  /// 中间轮文本的 markdown 样式
  MarkdownStyleSheet _tlSheet(BuildContext context, ColorScheme cs) {
    final p = context.palette;
    return MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
      p: const TextStyle(fontSize: T.fsLabel, height: T.lhRead),
      a: TextStyle(
        color: cs.primary,
        decoration: TextDecoration.underline,
        decorationColor: cs.primary.withValues(alpha: 0.5),
      ),
      code: TextStyle(
        fontSize: 12,
        height: 1.4,
        color: cs.primary,
        backgroundColor: cs.onSurface.withValues(alpha: 0.08),
      ),
      codeblockPadding: const EdgeInsets.symmetric(
        horizontal: 12,
        vertical: 10,
      ),
      codeblockDecoration: BoxDecoration(
        color: p.codeBg,
        borderRadius: BorderRadius.circular(T.rCode),
      ),
      blockquoteDecoration: BoxDecoration(
        border: Border(left: BorderSide(color: p.stroke, width: 3)),
      ),
      listBullet: const TextStyle(fontSize: T.fsLabel, height: T.lhRead),
    );
  }

  /// 简洁模式空档占位:与答案气泡同款卡片,内装呼吸三点
  Widget _compactDotsBubble(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width - 24,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: cs.brightness == Brightness.dark
              ? cs.surfaceContainerHigh
              : cs.surfaceContainerLowest,
          borderRadius: _botRadius,
          boxShadow: cs.brightness == Brightness.dark
              ? null
              : const [
                  BoxShadow(
                    color: Color(0x14000000),
                    blurRadius: 16,
                    offset: Offset(0, 4),
                  ),
                ],
        ),
        child: const _CompactDots(),
      ),
    );
  }

  /// One assistant turn:只有答案气泡——过程(思考/工具)全部归折叠条,这里不再出胶囊
  Widget _assistantTurn(BuildContext context, AssistantMsg m) {
    final cs = Theme.of(context).colorScheme;
    final compact = c.settings.compact;
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width - 24,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 详细模式:还没字不冒空卡(活动由折叠条/时间轴负责);
            // 简洁模式:没字也要出卡装呼吸点
            if (m.text.isNotEmpty ||
                (!m.streaming && m.stopNote.isNotEmpty) ||
                (m.streaming && compact))
              GestureDetector(
                behavior: HitTestBehavior.opaque, // 整卡可长按,不止文字上
                onLongPress: () =>
                    m.text.isNotEmpty ? assistantActions(context, c, m) : null,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  decoration: BoxDecoration(
                    // 深色:高一级表面;浅色:纯白卡片浮在冷灰底上
                    color: cs.brightness == Brightness.dark
                        ? cs.surfaceContainerHigh
                        : cs.surfaceContainerLowest,
                    borderRadius: _botRadius,
                    // 浅色下白卡与冷灰底接近,靠一层很淡的投影分层;深色靠表面色阶
                    boxShadow: cs.brightness == Brightness.dark
                        ? null
                        : const [
                            BoxShadow(
                              color: Color(0x14000000),
                              blurRadius: 16,
                              offset: Offset(0, 4),
                            ),
                          ],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (m.text.isNotEmpty)
                        Typewriter(
                          text: m.text,
                          streaming: m.streaming,
                          onGrow: _stickToBottom,
                          builder: (shown) => _MemoMarkdown(
                            data: shown,
                            sheet: _answerSheet(context, cs),
                            onTapLink: (href) => openLink(context, href),
                          ),
                        ),
                      // 流式占位:尚未出字 → 三点呼吸(与简洁模式同一套);
                      // 已出字 → 文末跟随呼吸光标,读起来像"正在打字"
                      if (m.text.isEmpty && m.streaming) const _CompactDots(),
                      if (m.text.isNotEmpty && m.streaming)
                        const Padding(
                          padding: EdgeInsets.only(top: 6),
                          child: _Caret(),
                        ),
                      if (m.stopNote.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(top: 1.5),
                                child: Icon(
                                  Icons.info_outline,
                                  size: 14,
                                  color: context.palette.warn,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  m.stopNote,
                                  style: TextStyle(
                                    fontSize: T.fsLabel,
                                    height: 1.4,
                                    fontWeight: FontWeight.w500,
                                    color: context.palette.warn,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (!m.streaming && m.ts != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: Text(fmtTs(m.ts), style: _micro(cs)),
                          ),
                        ),
                    ],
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
            _tlNode(toolIcon(label), t.isError ? cs.error : p.tool),
            _tlTool(context, t),
          ));
        }
      }
      final isLast = ti == turns.length - 1;
      if (m.text.isNotEmpty && !(isLast && skipLastText))
        rows.add((
          _tlNode(Icons.chat_bubble_outline, cs.tertiary),
          _tlText(context, m),
        ));
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 6),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width - 24,
        ),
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

  /// 思考行:标题可点开全文
  Widget _tlThinking(BuildContext context, AssistantMsg m) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => c.toggleMeta(m),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  m.streaming
                      ? '思考中…'
                      : '思考${m.thinkSegs > 1 ? ' ×${m.thinkSegs}段' : ''} · ${fmtNum(m.thinking.length)}字',
                  style: TextStyle(
                    fontSize: T.fsLabel,
                    height: 1.3,
                    color: p.thinking,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Icon(
                  m.metaOpen ? Icons.expand_less : Icons.expand_more,
                  size: 15,
                  color: cs.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
        if (m.metaOpen)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(top: 6),
            padding: const EdgeInsets.all(12),
            constraints: const BoxConstraints(maxHeight: 260),
            decoration: BoxDecoration(
              color: p.thinkingBg,
              borderRadius: BorderRadius.circular(T.rInner),
            ),
            child: SingleChildScrollView(
              child: SelectableText(
                m.thinking,
                style: TextStyle(
                  fontSize: T.fsLabel,
                  height: T.lhRead,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// 工具行:标签只用工具名(bash/read),展开才看完整命令+结果
  Widget _tlTool(BuildContext context, ToolItem t) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final label = prettyTool(t.name.isNotEmpty ? t.name : t.id);
    // preview 是完整参数(优先),title 是单行标题;都没有则无命令区
    final cmd = t.preview.isNotEmpty ? t.preview : t.title;
    Widget trailing;
    if (t.running) {
      trailing = const SizedBox(
        width: 14,
        height: 14,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    } else if (t.isError) {
      trailing = Icon(Icons.close, size: 15, color: cs.error);
    } else {
      trailing = Icon(Icons.check, size: 14, color: p.success);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => c.toggleTool(t),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: T.fsLabel,
                      height: 1.3,
                      fontWeight: FontWeight.w500,
                      color: t.isError ? cs.error : cs.onSurface,
                    ),
                  ),
                ),
                trailing,
                const SizedBox(width: 4),
                Icon(
                  t.open ? Icons.expand_less : Icons.expand_more,
                  size: 15,
                  color: cs.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
        if (t.open) ...[
          // 工具结果图:缩略图懒加载(64MiB 缓存),点开全屏;字节走 /api/toolimg 不随 messages 传输
          if (t.imgs > 0)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (var i = 0; i < t.imgs; i++)
                    RemoteImage(
                      c.api,
                      '${c.sessionId}/${t.id}/$i',
                      toolImg: true,
                      key: ValueKey('${t.id}/$i'),
                    ),
                ],
              ),
            ),
          // preview 是完整命令/参数(不裁剪),title 只是单行标签;多行脚本也能完整展示
          if (cmd.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: CodeBlockView(
                cmd,
                title: '$label · 命令',
                fontSize: 12,
                inlineLines: 3, // 普通展示省略(3行/200字),全屏看完整命令
                inlineChars: 200,
              ),
            ),
          if (t.result.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: CodeBlockView(
                t.result,
                title: '$label · 结果',
                fontSize: 12,
                inlineLines: 8, // 普通展示省略(8行/500字),全屏看完整结果
                inlineChars: 500,
                color: t.isError ? cs.error : null,
              ),
            ),
        ],
      ],
    );
  }

  /// 决策步骤行:问题 + 选项胶囊(选中高亮)/ 自定义回答 / 取消灰态;挂起中转圈。
  /// 问答对本身就短,全部平铺,不做行内折叠,也不响应 toggleTool。
  Widget _tlAsk(BuildContext context, ToolItem t, AskStep a) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final dim = cs.onSurfaceVariant;
    Widget status;
    if (t.running) {
      status = const SizedBox(
        width: 14,
        height: 14,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    } else if (a.cancelled) {
      status = Text(
        '已取消',
        style: TextStyle(fontSize: T.fsMicro, height: 1.3, color: dim),
      );
    } else {
      status = Icon(Icons.check, size: 14, color: p.success);
    }
    // 自动应答:状态位换成「自动」小标,提醒这不是用户亲手选的
    if (!t.running && a.auto && !a.cancelled) {
      status = Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        decoration: BoxDecoration(
          color: p.thinkingBg,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: p.thinking),
        ),
        child: Text(
          '自动',
          style: TextStyle(
            fontSize: T.fsMicro,
            height: 1.2,
            fontWeight: FontWeight.w600,
            color: cs.onSurface,
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  a.question,
                  style: TextStyle(
                    fontSize: T.fsLabel,
                    height: 1.3,
                    fontWeight: FontWeight.w500,
                    color: cs.onSurface,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              status,
            ],
          ),
        ),
        if (a.hint != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 3),
            child: Text(
              a.hint!,
              style: TextStyle(fontSize: T.fsMicro, height: 1.3, color: dim),
            ),
          ),
        if (a.options.isNotEmpty || a.answer != null)
          Padding(
            padding: const EdgeInsets.only(top: 3, bottom: 4),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                // 挂起=线框原色(推荐项高亮);已答未选/取消=灰化;选中=浅底+勾
                for (final o in a.options)
                  _askPill(
                    context,
                    o,
                    state: a.pending
                        ? (a.options.indexOf(o) == a.recommended
                            ? _AskPillState.recommended
                            : _AskPillState.normal)
                        : a.answer == o
                            ? _AskPillState.accent
                            : _AskPillState.muted,
                  ),
                if (a.answer != null && !a.options.contains(a.answer))
                  _askPill(context, a.answer!, state: _AskPillState.accent),
              ],
            ),
          ),
      ],
    );
  }

  /// 选项小胶囊:accent=浅底+勾(选中/自定义答案);recommended=线框高亮(挂起中的推荐项,
  /// 没勾,免得像已选);normal=线框;muted=灰化
  Widget _askPill(BuildContext context, String label,
      {required _AskPillState state}) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final accent = state == _AskPillState.accent;
    final rec = state == _AskPillState.recommended;
    final muted = state == _AskPillState.muted;
    final strong = accent || rec;
    return Container(
      // 最小高而非定高:长选项(最多 40 字)换行也不会溢出
      constraints: const BoxConstraints(minHeight: 26),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: accent ? p.thinkingBg : null,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: strong ? p.thinking : p.hairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (accent) ...[
            Icon(Icons.check, size: 12, color: p.thinking),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              softWrap: true,
              style: TextStyle(
                fontSize: T.fsMicro,
                height: 1.2,
                fontWeight: strong ? FontWeight.w600 : FontWeight.w400,
                color: muted ? cs.onSurfaceVariant : cs.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 文本轮:可点开“回复 · N字”标签(与思考行同样式),展开后 markdown 渲染,长按复制
  Widget _tlText(BuildContext context, AssistantMsg m) {
    final cs = Theme.of(context).colorScheme;
    return GestureDetector(
      onLongPress: () => copyText(context, m.text),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => c.toggleText(m),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    m.streaming ? '回复中…' : '回复 · ${fmtNum(m.text.length)}字',
                    style: TextStyle(
                      fontSize: T.fsLabel,
                      height: 1.3,
                      color: cs.tertiary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Icon(
                    m.textOpen ? Icons.expand_less : Icons.expand_more,
                    size: 15,
                    color: cs.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
          if (m.textOpen)
            // 与思考行同款气泡:淡色底+圆角包裹,超高内滚
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(top: 6),
              padding: const EdgeInsets.all(12),
              constraints: const BoxConstraints(maxHeight: 260),
              decoration: BoxDecoration(
                color: cs.tertiary.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(T.rInner),
              ),
              child: SingleChildScrollView(
                child: _MemoMarkdown(
                  data: m.text,
                  sheet: _tlSheet(context, cs),
                  onTapLink: (href) => openLink(context, href),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 已完成轮次的 markdown 缓存:内容不变时复用同一 MarkdownBody 实例。
/// 父级每条 SSE 通知都重建,但返回同一实例时 Flutter 按“相同 widget 短路”直接跳过
/// 整个子树,不再重复解析 markdown;流式中的轮次 data 每次都变,缓存自然失效重建。
/// 注意:按 data + 主题亮度判新旧——切换深浅外观时样式表换掉,需要重建一次。
class _MemoMarkdown extends StatefulWidget {
  final String data;
  final MarkdownStyleSheet sheet;
  final void Function(String? href)? onTapLink;
  const _MemoMarkdown({
    required this.data,
    required this.sheet,
    this.onTapLink,
  });

  @override
  State<_MemoMarkdown> createState() => _MemoMarkdownState();
}

class _MemoMarkdownState extends State<_MemoMarkdown> {
  String? _data;
  Brightness? _brightness;
  Widget? _cached;

  @override
  Widget build(BuildContext context) {
    final b = Theme.of(context).brightness;
    if (_cached == null || widget.data != _data || b != _brightness) {
      _data = widget.data;
      _brightness = b;
      _cached = MarkdownBody(
        data: widget.data,
        // selectable 会抢占长按弹系统选择菜单;这里关掉,交给外层气泡的长按操作菜单
        // (复制全文 / 重新生成)。需要选词复制的场景用菜单里的“复制全文”。
        selectable: false,
        onTapLink: (_, href, __) => widget.onTapLink?.call(href),
        builders: {'pre': CodeBlockBuilder()},
        styleSheet: widget.sheet,
      );
    }
    return _cached!;
  }
}

/// 流式出字中的文末光标:细竖条呼吸(900ms),提示"正在写到这里"
class _Caret extends StatefulWidget {
  const _Caret();

  @override
  State<_Caret> createState() => _CaretState();
}

class _CaretState extends State<_Caret> with SingleTickerProviderStateMixin {
  late final AnimationController _ac = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _ac.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: _ac,
      builder: (_, _) {
        final t = Curves.easeInOut.transform(_ac.value);
        return Opacity(
          opacity: 0.25 + 0.75 * t,
          child: Container(
            width: 3,
            height: 18,
            margin: const EdgeInsets.only(left: 1),
            decoration: BoxDecoration(
              color: cs.primary,
              borderRadius: BorderRadius.circular(2),
              boxShadow: [
                BoxShadow(
                  color: cs.primary.withValues(alpha: 0.45 * t),
                  blurRadius: 6,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

// ---------------- 分块描述(ListView.builder 用) ----------------

abstract class _Block {
  const _Block();

  Key get key;

  /// 内容指纹:决定 widget 实例缓存能否复用(见 _TranscriptViewState._wCache)。
  /// 字符串用 identityHashCode(控制器一律重新赋值不原地改,拼接即换实例)。
  int get fingerprint;
}

int _assistantFp(AssistantMsg a) => Object.hash(
      identityHashCode(a.text),
      identityHashCode(a.thinking),
      a.thinkSegs,
      a.thinkOpen,
      a.streaming,
      identityHashCode(a.stopNote),
      a.metaOpen,
      a.textOpen,
      a.ts,
      identityHashCode(a.usage),
      a.tools.fold(a.tools.length, (acc, t) => Object.hash(acc, identityHashCode(t.title), identityHashCode(t.preview), identityHashCode(t.result), t.running, t.isError, t.open)),
    );

int _userFp(UserMsg u) => Object.hash(
      identityHashCode(u.text),
      u.runOpen,
      u.failed,
      u.steered,
      u.ts,
    );

/// 折叠条/时间轴摘要视角的轮指纹:不含 text——流式出字只改文本,
/// 折叠条只画图标/计数/状态,不该跟着重建
int _stripTurnFp(AssistantMsg a) => Object.hash(
      identityHashCode(a.thinking),
      a.thinkSegs,
      a.thinkOpen,
      a.streaming,
      identityHashCode(a.stopNote),
      a.metaOpen,
      a.ts,
      identityHashCode(a.usage),
      a.tools.fold(a.tools.length, (acc, t) => Object.hash(acc, identityHashCode(t.title), identityHashCode(t.preview), identityHashCode(t.result), t.running, t.isError, t.open)),
    );

class _UserBlock extends _Block {
  final UserMsg m;
  const _UserBlock(this.m);
  @override
  Key get key => ObjectKey(m);
  @override
  int get fingerprint => _userFp(m);
}

class _ErrorBlock extends _Block {
  final ErrorMsg m;
  const _ErrorBlock(this.m);
  @override
  Key get key => ObjectKey(m);
  @override
  int get fingerprint => identityHashCode(m.text);
}

/// 跨天日期分隔块:key 用日期标签,同一天只出现一次
class _DateBlock extends _Block {
  final String label;
  final int ts;
  const _DateBlock(this.label, this.ts);
  @override
  Key get key => ValueKey('day#$label');
  @override
  int get fingerprint => 0;
}

/// 用户消息时间戳 → 日期标签(今天/昨天/x月x日/xxxx年x月x日);无时间戳返回 null
String? _dayLabel(int? ts) {
  if (ts == null) return null;
  final d = DateTime.fromMillisecondsSinceEpoch(ts);
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(d.year, d.month, d.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return '今天';
  if (diff == 1) return '昨天';
  if (d.year == now.year) return '${d.month}月${d.day}日';
  return '${d.year}年${d.month}月${d.day}日';
}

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

  /// 非 ask_user 返回 null,调用方回退普通工具行
  static AskStep? of(ToolItem t) {
    if (t.name != 'ask_user') return null;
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
      } catch (_) {}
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

/// 决策步骤选项胶囊态:挂起=线框原色(推荐项线框高亮无勾);已答未选/取消=灰化;选中=浅底+勾
enum _AskPillState { normal, recommended, accent, muted }

/// 折叠条(某轮用户消息的全部中间过程摘要)
class _StripBlock extends _Block {
  final UserMsg? user; // 锚点/开合态载体
  final List<AssistantMsg> turns; // 含末轮(末轮文本由气泡展示);初始等接口时为空
  final int? lastTs;
  final bool waiting; // 正在等接口(☁ 呼吸,请求数 +1)
  const _StripBlock(this.user, this.turns, this.lastTs, {this.waiting = false});
  // key 只锚 user:带 lastTs 会在流式期间每个新 turn 换 key,
  // 整条连动画状态一起重建,_Breath 弹跳从头重置看起来像闪烁
  @override
  Key get key => ValueKey('strip#${user?.hashCode}');
  @override
  int get fingerprint => Object.hash(
        identityHashCode(user),
        user?.runOpen,
        waiting,
        lastTs,
        turns.fold(turns.length, (acc, a) => Object.hash(acc, _stripTurnFp(a))),
      );
}

/// 展开的中间过程时间轴(仅在 runOpen 时存在)
class _TimelineBlock extends _Block {
  final UserMsg? user;
  final List<AssistantMsg> turns;
  final bool skipText; // 末轮文本行是否跳过(答案气泡已展示时 true)
  const _TimelineBlock(this.user, this.turns, {this.skipText = false});
  @override
  Key get key => ValueKey('tl#${user?.hashCode}');
  @override
  int get fingerprint => Object.hash(
        identityHashCode(user),
        user?.runOpen,
        skipText,
        turns.fold(turns.length, (acc, a) => Object.hash(acc, _assistantFp(a))),
      );
}

/// 一轮 assistant:答案气泡(过程在折叠条里)
class _TurnBlock extends _Block {
  final AssistantMsg m;
  const _TurnBlock(this.m);
  @override
  Key get key => ObjectKey(m);
  @override
  int get fingerprint => _assistantFp(m);
}

/// 简洁模式等接口/轮间空档的呼吸点(详细模式这段由折叠条负责)
class _DotsBlock extends _Block {
  const _DotsBlock();
  @override
  Key get key => const ValueKey('compact-dots');
  @override
  int get fingerprint => 0;
}

/// 简洁模式的"处理中"动画:三点依次明暗呼吸,无文字
class _CompactDots extends StatefulWidget {
  const _CompactDots();

  @override
  State<_CompactDots> createState() => _CompactDotsState();
}

class _CompactDotsState extends State<_CompactDots>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ac = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat();

  @override
  void dispose() {
    _ac.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < 3; i++)
            AnimatedBuilder(
              animation: _ac,
              builder: (_, _) {
                // 三角波呼吸,三点相位错开 0.18
                final t = ((_ac.value - i * 0.18) % 1.0 + 1.0) % 1.0;
                final o = 0.25 + 0.75 * (1 - (2 * t - 1).abs());
                return Opacity(
                  opacity: o,
                  child: Container(
                    width: 7,
                    height: 7,
                    margin: const EdgeInsets.only(right: 5),
                    decoration: BoxDecoration(
                      color: cs.primary,
                      shape: BoxShape.circle,
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}


/// 工作中的图标弹跳:小皮球原地上下蹦,落地压扁、空中拉伸,active=false 时静态图标。
/// 弹跳高度走真抛物线 hop=4t(1-t)(离地快、顶点飘,像受重力),落地瞬间 scaleX 挤宽/
/// scaleY 压扁模拟碰撞。全部 Transform 绘制层,宽度零变化,不引入布局抖动。
/// 独立 StatefulWidget 自驱动 AnimationController,不依赖外部 setState
class _Breath extends StatefulWidget {
  final IconData icon;
  final Color color;
  final bool active;
  const _Breath({required this.icon, required this.color, required this.active});

  @override
  State<_Breath> createState() => _BreathState();
}

class _BreathState extends State<_Breath> with SingleTickerProviderStateMixin {
  late final AnimationController _ctl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 620),
  );

  @override
  void initState() {
    super.initState();
    if (widget.active) _ctl.repeat();
  }

  @override
  void didUpdateWidget(_Breath old) {
    super.didUpdateWidget(old);
    if (widget.active && !_ctl.isAnimating) {
      _ctl.repeat();
    } else if (!widget.active && _ctl.isAnimating) {
      _ctl
        ..stop()
        ..value = 1;
    }
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  // 弹跳几何(13px 图标实测顺眼值):最高升 3.5px,落地压扁 20%、挤宽 18%,
  // 挤压按 (1-hop)^4 收窄——只在触地瞬间一闪,空中完全不变形。
  static const _hopHeight = 3.5;
  static const _squashY = 0.20;
  static const _stretchX = 0.18;

  @override
  Widget build(BuildContext context) {
    final icon = Icon(widget.icon, size: 13, color: widget.color);
    if (!widget.active) return icon;
    // 工作中:轮廓变实心(实心/轮廓的形状差远比亮度差醒目)+ 皮球弹跳。
    // t 每周期 0→1:hop 抛物线 0→1→0,起跳/落地都在周期首尾,repeat() 无缝循环。
    return AnimatedBuilder(
      animation: _ctl,
      builder: (context, child) {
        final t = _ctl.value;
        final hop = 4 * t * (1 - t); // 真抛物线:重力感,离地加速、顶点飘
        final squash = math.pow(1 - hop, 4).toDouble();
        // 不再加 Opacity 脉动:明暗循环读起来是闪烁;跳动+压扁已足够表达工作态
      return Transform.translate(
        offset: Offset(0, -_hopHeight * hop),
        child: Transform(
          alignment: Alignment.bottomCenter, // 压扁锚在地面,像球着地
          transform: Matrix4.diagonal3Values(
            1 + _stretchX * squash,
            1 - _squashY * squash,
            1,
          ),
          child: child,
        ),
      );
      },
      child: Icon(_filledOf(widget.icon), size: 13, color: widget.color),
    );
  }

  /// 轮廓图标 → 实心变体:工作态的“变实”信号
  static IconData _filledOf(IconData i) => switch (i) {
    Icons.cloud_outlined => Icons.cloud,
    Icons.psychology_alt => Icons.psychology,
    Icons.build_outlined => Icons.build,
    Icons.cancel_outlined => Icons.cancel,
    Icons.chat_bubble_outline => Icons.chat_bubble,
    _ => i,
  };
}
