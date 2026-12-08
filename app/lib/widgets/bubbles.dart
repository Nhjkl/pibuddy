import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'; // 折叠条胶囊绘制层(RenderBox 容器 mixin)
import 'package:flutter/scheduler.dart' show Ticker; // 胶囊过渡自驱
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:url_launcher/url_launcher.dart';

import '../chat_controller.dart';
import '../models.dart';
import '../tokens.dart';
import '../util.dart';
import 'attach_button.dart';
import 'code_block.dart';
import 'image_viewer.dart';
import 'quotes.dart';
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

/// 时间戳 / 计数等辅助小字(信息性文字,须达 4.5:1:
/// 浅色不吃透明度 onSurfaceVariant 本身 6.8:1,深色仅轻度弱化)
TextStyle _micro(ColorScheme cs, {double alpha = 0.75}) {
  final base = cs.brightness == Brightness.dark
      ? cs.onSurfaceVariant.withValues(alpha: alpha)
      : cs.onSurfaceVariant;
  return TextStyle(fontSize: T.fsMicro, height: 1.2, color: base);
}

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
  toast(context, '已复制');
}

/// 这条答案之前最近的一条用户消息(「再问一次」的提问)
UserMsg? _questionBefore(ChatController c, AssistantMsg m) {
  final idx = c.items.indexOf(m);
  for (var i = idx - 1; i >= 0; i--) {
    final it = c.items[i];
    if (it is UserMsg) return it;
  }
  return null;
}

// ---------------- 会话图集:点任意一张图,从这张开始左右滑看整个会话的图 ----------------

/// 客户端展开选中的技能注入块(含 name 属性),在用户气泡里折成芯片
final _skillRe = RegExp(
  r'^<skill\b[^>]*name="([^"]+)"[^>]*>[\s\S]*?</skill\s*>',
  caseSensitive: false,
);

/// 服务端上传为防重名给文件加的前缀(`时间戳36进制+6位随机-`),图集小字里去掉
final _uploadPrefixRe = RegExp(r'^[0-9a-z]{14}-');

typedef _ParsedUser = ({
  List<Quote> quotes,
  String? skillName,
  String? skillFull,
  String text,
  List<String> imgs,
  List<String> files,
});

/// 用户消息拆解,气泡渲染与会话图集共用同一套解析:引用块(`> [Quoted text · …]`)
/// 拆两段——带技能标签时引用块排在技能注入块之后,所以先拆裸露在开头的,剥掉技能块
/// 后再拆一次;最后逐行提取附件(`[附件] 路径` / 裸图片路径),正文按行重组
/// (保留用户消息里的换行,不再把多行输入拍平成一行——存量 bug,B3 折叠测试暴露)
_ParsedUser _parseUser(UserMsg m) {
  final quotes = <Quote>[];
  var sq = splitQuotes(m.text);
  quotes.addAll(sq.quotes);
  var body = sq.text.trim();
  // 开头的 <skill name="…">注入块 → 折成芯片,点开才展开源文
  String? skillName;
  String? skillFull;
  final sm = _skillRe.firstMatch(body);
  if (sm != null) {
    skillName = sm.group(1);
    skillFull = sm.group(0);
    body = body.substring(sm.end).trim();
  }
  sq = splitQuotes(body);
  quotes.addAll(sq.quotes);
  final parsed = parseAttachments(sq.text);
  return (
    quotes: quotes,
    skillName: skillName,
    skillFull: skillFull,
    text: parsed.text.replaceAll(RegExp('\n{3,}'), '\n\n').trim(),
    imgs: parsed.attachments.where(isImagePath).toList(),
    files: parsed.attachments.where((p) => !isImagePath(p)).toList(),
  );
}

/// 会话里的全部图片按时间顺序排列:用户上传的(文件名做小字)+ 工具结果图
/// (工具名 · 标题做小字)。每项 key 唯一定位「点的是第几张」:用户图按上传路径
/// (服务端加了防重名前缀,全局唯一)而不是消息下标——消息实例会被服务端回显替换
List<GalleryItem> sessionGallery(ChatController c) {
  final out = <GalleryItem>[];
  for (final it in c.items) {
    if (it is UserMsg) {
      final imgs = _parseUser(it).imgs;
      for (var i = 0; i < imgs.length; i++) {
        out.add(_fileImage(c, imgs[i], i));
      }
    } else if (it is AssistantMsg) {
      for (final t in it.tools) {
        for (var i = 0; i < t.imgs; i++) {
          out.add(_toolImage(c, t, i));
        }
      }
    }
  }
  return out;
}

GalleryItem _fileImage(ChatController c, String path, int imgIdx) {
  final name = path.split('/').last;
  return GalleryItem(
    key: 'u:$path#$imgIdx',
    caption: name.replaceFirst(_uploadPrefixRe, ''),
    load: () => loadImageBytes(c.api, path),
  );
}

GalleryItem _toolImage(ChatController c, ToolItem t, int i) {
  final label = prettyTool(t.name.isNotEmpty ? t.name : t.id);
  return GalleryItem(
    key: 't${t.id}#$i',
    caption: t.title.isEmpty ? label : '$label · ${t.title}',
    load: () =>
        loadImageBytes(c.api, '${c.sessionId}/${t.id}/$i', toolImg: true),
  );
}

/// 点气泡/时间轴里的一张图 → 从它在会话图集里的位置打开看图器;
/// 找不到(比如消息刚被撤销移除)就只看这一张
void _openGallery(BuildContext context, ChatController c, GalleryItem self) {
  final all = sessionGallery(c);
  final i = all.indexWhere((g) => g.key == self.key);
  showGalleryViewer(context, items: i < 0 ? [self] : all, index: i < 0 ? 0 : i);
}

/// 完成的答案卡:套 SelectionArea,长按选词 → 工具条(复制选中 / 引用 / 复制全文 /
/// 再问一次),替代原先整卡长按的操作面板:引用只对「选中的那一段」有意义。
/// 流式中不套(每帧重建 + 不该引用半截答案),直接透传。
class _SelectableAnswer extends StatefulWidget {
  final ChatController c;
  final AssistantMsg m;
  final bool enabled;
  final Widget child;
  const _SelectableAnswer({
    required this.c,
    required this.m,
    required this.enabled,
    required this.child,
  });

  @override
  State<_SelectableAnswer> createState() => _SelectableAnswerState();
}

class _SelectableAnswerState extends State<_SelectableAnswer> {
  // 当前选区;工具条弹出时已就位(选区回调先于 showToolbar)。SelectableRegionState
  // 没有公开的取选区文字接口,只能这样自己记
  String _sel = '';

  void _askAgain(BuildContext ctx) {
    final c = widget.c;
    final q = _questionBefore(c, widget.m);
    if (q == null) {
      toastSmall(ctx, '找不到对应的提问');
      return;
    }
    if (c.busy) {
      toastSmall(ctx, '任务进行中,先终止再重试');
      return;
    }
    c.restoreToInput(q.text);
    c.send();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    final m = widget.m;
    // 工具条建在 Overlay 里,contextMenuBuilder 给的 context 在 QuoteScope 之外;
    // 用自己的 context 取,别用回调那个
    final quote = QuoteScope.maybeOf(context);
    return SelectionArea(
      onSelectionChanged: (s) => _sel = (s?.plainText ?? '').trim(),
      contextMenuBuilder: (ctx, state) {
        void close() {
          state.hideToolbar();
          state.clearSelection();
        }

        return AdaptiveTextSelectionToolbar.buttonItems(
          anchors: state.contextMenuAnchors,
          buttonItems: [
            ContextMenuButtonItem(
              label: '全选',
              onPressed: () => state.selectAll(SelectionChangedCause.toolbar),
            ),
            if (_sel.isNotEmpty)
              ContextMenuButtonItem(
                label: '复制选中',
                onPressed: () {
                  state.copySelection(SelectionChangedCause.toolbar);
                  toastSmall(ctx, '已复制选中');
                },
              ),
            if (_sel.isNotEmpty && quote != null)
              ContextMenuButtonItem(
                label: '引用',
                onPressed: () {
                  final t = _sel;
                  close();
                  if (quote(t, 'assistant')) {
                    toastSmall(ctx, '已加入输入框,发送时附在正文前');
                  }
                },
              ),
            ContextMenuButtonItem(
              label: '复制全文',
              onPressed: () {
                Clipboard.setData(ClipboardData(text: m.text));
                close();
                toastSmall(ctx, '已复制全文');
              },
            ),
            ContextMenuButtonItem(
              label: '再问一次',
              onPressed: () {
                close();
                _askAgain(ctx);
              },
            ),
          ],
        );
      },
      child: widget.child,
    );
  }
}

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
    // 订阅主题:切换深浅外观(含 AnimatedTheme 渐变的每一帧)时本 build 重跑,
    // 配合指纹里的主题分量让所有块重烘 palette(见 _buildBlockCached)
    final theme = Theme.of(context);
    // ThemeData 是结构相等的深对象:hash 一次算好,每块只混入这个 int(2000 条历史
    // 流式期间每帧都要过一遍全部块,逐块深算 hash 会把增量预算吃光)
    final themeHash = theme.hashCode;
    final blocks = _blocks();
    // 结构收缩(切会话/删轮次)→ 缓存全部作废,防止旧 key 撞新对象
    if (blocks.length < _lastBlocks) _wCache.clear();
    _lastBlocks = blocks.length;
    // 选区工具条「引用」入口:整棵列表子树可见,回答/代码块工具条就近取用
    return QuoteScope(
      onQuote: (t, s) => c.addQuote(Quote(t, s)),
      child: ListView.builder(
        controller: widget.scroll,
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        addAutomaticKeepAlives: false, // 静态块离屏即卸载:滚动/流式期间只物化视口内的块
        itemCount: blocks.length,
        // 块级 key:块顺序增删/合并态切换时只重排 diff,不整列表重建;
        // child 指纹未变时返回同一实例,Flutter 短路整棵子树(增量物化,
        // 流式期间只有尾块真正重建)。指纹含亮度分量:切深浅外观时全部
        // 失效重物化,块内烘入的 palette/字号才能跟上主题(bright 引用
        // 同时让本 build 订阅主题变化,缺了它指纹再准也不会触发重建)
        itemBuilder: (context, i) => KeyedSubtree(
          key: blocks[i].key,
          child: _buildBlockCached(context, blocks[i], themeHash),
        ),
      ),
    );
  }

  final Map<Key, MapEntry<int, Widget>> _wCache = {};
  int _lastBlocks = 0;

  /// 指纹命中 → 返回上次物化的同一 widget 实例(子树短路);
  /// 未命中才真构建并入库。缓存规模兜底:超界(久远陈旧条目)整体清空重建。
  ///
  /// 指纹混入整个 ThemeData(结构相等):切外观时所有块失效,重物化时烘入新 palette。
  /// 不能只按亮度判:AnimatedTheme 渐变中途(亮度刚过半翻转那一帧)就会触发重物化,
  /// 把当时的插值色烘进去,之后亮度不再变 → 指纹稳定 → 后续帧全被短路,
  /// 气泡永久停在半深半浅的中间色(真机 60/120fps 必现;主题动画归零则无中间帧)。
  Widget _buildBlockCached(BuildContext context, _Block b, int themeHash) {
    final fp = Object.hash(b.fingerprint, themeHash);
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
    var sig = Object.hash(
      items.length,
      identityHashCode(items.isEmpty ? null : items.first),
      c.busy,
      c.connected,
      c.temp,
      c.settings.compact,
    );
    for (final it in items) {
      sig = (sig ^ identityHashCode(it)) * 0x9E3779B1 & 0x7FFFFFFF;
      if (it is UserMsg) {
        sig =
            (sig ^
                    ((it.runOpen ? 2 : 0) |
                        (it.failed ? 4 : 0) |
                        (it.steered ? 8 : 0))) *
                0x9E3779B1 &
            0x7FFFFFFF;
      } else if (it is AssistantMsg) {
        sig =
            (sig ^
                    ((it.streaming ? 16 : 0) |
                        (it.stopNote.length << 5) |
                        (it.tools.length << 10))) *
                0x9E3779B1 &
            0x7FFFFFFF;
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
            out.add(
              _StripBlock(
                curUser,
                const [],
                null,
                waiting: true,
                live: c.busy && identical(curUser, lastUser),
              ),
            );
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
        out.add(
          _StripBlock(
            curUser,
            run,
            run.last.ts,
            waiting: waiting,
            live: c.busy && identical(curUser, lastUser),
          ),
        );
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
        live: b.live,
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
    final plain = tools.where((t) => t.name != 'ask_user').toList();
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
        hold = last.name == 'ask_user' ? 'ask' : 'tool';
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
        ? _RunClock(startTs: user!.ts!, skewMs: c.serverSkewMs, style: tailStyle)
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
      if (fails > 0)
        (
          'fail',
          _actChip(cs, Icons.cancel_outlined, cs.error, fails, strong: true),
        ),
      if (imgs > 0)
        ('img', _actChip(cs, Icons.photo_outlined, p.violet, imgs)),
      if (replies > 0)
        (
          'reply',
          _actChip(
            cs,
            Icons.chat_bubble_outline,
            cs.onSurfaceVariant, // 已完成态用中性灰,不再和链接/选中色撞色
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
      'reply' => cs.onSurface.withValues(alpha: 0.12),
      _ => null,
    };
    // 无障碍:折叠条对读屏不是一串 meaningless “×31 ×20”,给一句可读摘要
    final srLabel = [
      '请求×$requests',
      if (segs > 0) '思考×$segs',
      if (asks.isNotEmpty) '询问×${asks.length}',
      if (plain.isNotEmpty) '工具×${plain.length}',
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
                if (tail != null) ...[
                  const SizedBox(width: 6),
                  tail,
                ],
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
              gradient: T.bubbleGradient,
              borderRadius: _userRadius,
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
                      onTap: () => _openGallery(
                        context,
                        c,
                        _fileImage(c, imgs[i], i),
                      ),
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

  /// 答案气泡的 markdown 样式(每次 build 重建 sheet 很便宜;markdown 解析由 _MemoMarkdown 挡)
  MarkdownStyleSheet _answerSheet(BuildContext context, ColorScheme cs) {
    final p = context.palette;
    // 主题色全部显式给定,不依赖 fromTheme 的默认色:
    // flutter_markdown 的 Text(richText) 合并 DefaultTextStyle 时,若样式缺失颜色,
    // 切主题动画(AnimatedTheme 300ms 插值)期间会烘出中间态颜色,之后默认样式不再通知,
    // 文字就永久停在中间色(用户可见:切主题后气泡不跟手)。显式色在解析时直接落在 span 上,根治。
    return MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
      p: TextStyle(fontSize: T.fsRead, height: T.lhRead, color: cs.onSurface),
      // 标题层级:MarkdownSheet.fromTheme 的 h1-h6 全是正文样式,没有层级感;逐级补上
      h1: TextStyle(
        fontSize: 22,
        height: 1.3,
        fontWeight: FontWeight.w700,
        color: cs.onSurface,
      ),
      h1Padding: const EdgeInsets.only(top: 20, bottom: 8),
      h2: TextStyle(
        fontSize: 19,
        height: 1.3,
        fontWeight: FontWeight.w600,
        color: cs.onSurface,
      ),
      h2Padding: const EdgeInsets.only(top: 18, bottom: 6),
      h3: TextStyle(
        fontSize: 16.5,
        height: 1.3,
        fontWeight: FontWeight.w600,
        color: cs.onSurface,
      ),
      h3Padding: const EdgeInsets.only(top: 14, bottom: 4),
      h4: TextStyle(
        fontSize: 14.5,
        height: 1.3,
        fontWeight: FontWeight.w700,
        color: cs.onSurface,
      ),
      h4Padding: const EdgeInsets.only(top: 10, bottom: 2),
      h5: TextStyle(
        fontSize: 13.5,
        height: 1.3,
        fontWeight: FontWeight.w700,
        color: cs.onSurfaceVariant,
      ),
      h5Padding: const EdgeInsets.only(top: 8, bottom: 2),
      h6: TextStyle(
        fontSize: 12.5,
        height: 1.3,
        fontWeight: FontWeight.w700,
        color: cs.onSurfaceVariant,
      ),
      h6Padding: const EdgeInsets.only(top: 8, bottom: 2),
      a: TextStyle(
        color: cs.primary,
        decoration: TextDecoration.underline,
        decorationColor: cs.primary.withValues(alpha: 0.5),
      ),
      code: TextStyle(
        fontSize: 13,
        height: 1.4,
        // 行内代码与链接同色会被当成可点;改为正文色 + 代码底色
        color: cs.onSurface,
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
      listBullet: TextStyle(fontSize: T.fsRead, height: T.lhRead, color: cs.onSurface),
      tableHead: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: cs.onSurface),
      tableBody: TextStyle(fontSize: 13, height: 1.4, color: cs.onSurface),
    );
  }

  /// 中间轮文本的 markdown 样式
  MarkdownStyleSheet _tlSheet(BuildContext context, ColorScheme cs) {
    final p = context.palette;
    return MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
      p: TextStyle(fontSize: T.fsLabel, height: T.lhRead, color: cs.onSurface),
      h2: TextStyle(
        fontSize: 16,
        height: 1.3,
        fontWeight: FontWeight.w600,
        color: cs.onSurface,
      ),
      h2Padding: const EdgeInsets.only(top: 10, bottom: 4),
      h3: TextStyle(
        fontSize: 14.5,
        height: 1.3,
        fontWeight: FontWeight.w600,
        color: cs.onSurface,
      ),
      h3Padding: const EdgeInsets.only(top: 8, bottom: 2),
      a: TextStyle(
        color: cs.primary,
        decoration: TextDecoration.underline,
        decorationColor: cs.primary.withValues(alpha: 0.5),
      ),
      code: TextStyle(
        fontSize: 12,
        height: 1.4,
        color: cs.onSurface,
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
      listBullet: TextStyle(fontSize: T.fsLabel, height: T.lhRead, color: cs.onSurface),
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
              _SelectableAnswer(
                c: c,
                m: m,
                // 流式中不套选区:每帧重建 + 不该引用半截答案;空卡(呼吸点 /
                // 只有中止说明)同样透传
                enabled: m.text.isNotEmpty && !m.streaming,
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
            _tlNode(toolIcon(label), t.isError ? cs.error : p.warn),
            _tlTool(context, t),
          ));
        }
      }
      final isLast = ti == turns.length - 1;
      if (m.text.isNotEmpty && !(isLast && skipLastText))
        rows.add((
          _tlNode(Icons.chat_bubble_outline, cs.onSurfaceVariant),
          _tlText(context, m),
        ));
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
                    // 折叠态就带上目标(bash 的命令/读写的路径),不用展开才知道干了什么
                    (t.title.isNotEmpty && t.title != label)
                        ? '$label · ${t.title}'
                        : label,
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
                // 收起态图片徽标:结果图藏在行内,不点开完全看不见(展开后图本身可见,不再重复标)
                if (t.imgs > 0 && !t.open) ...[
                  const SizedBox(width: 6),
                  Icon(Icons.photo_outlined, size: 13, color: p.violet),
                  const SizedBox(width: 2),
                  Text(
                    '${t.imgs}',
                    style: TextStyle(
                      fontSize: T.fsLabel,
                      fontWeight: FontWeight.w600,
                      color: p.violet,
                    ),
                  ),
                ],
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
                      onTap: () => _openGallery(context, c, _toolImage(c, t, i)),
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
  Widget _askPill(
    BuildContext context,
    String label, {
    required _AskPillState state,
  }) {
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
/// 按 data + 亮度 + 样式表三重判新旧:切主题 AnimatedTheme 插值中途可能先烘出中间态,
/// 只按亮度判断会漏掉插值期间的第二次刷新;把 sheet 也纳入比较,主题色变化即重建。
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
  MarkdownStyleSheet? _sheet;
  Widget? _cached;

  @override
  Widget build(BuildContext context) {
    final b = Theme.of(context).brightness;
    if (_cached == null ||
        widget.data != _data ||
        b != _brightness ||
        widget.sheet != _sheet) {
      _data = widget.data;
      _brightness = b;
      _sheet = widget.sheet;
      // 正文样式显式绑到 DefaultTextStyle(主题 bodyMedium 为底、叠上 p 的字号/行高/色),
      // 绕过框架在 AnimatedTheme 插值/零时长下 DefaultTextStyle 更新通知不传播的边界
      // (否则 Text.rich 根样式停在旧主题色)。
      final base = (Theme.of(context).textTheme.bodyMedium ?? const TextStyle())
          .merge(widget.sheet.p ?? const TextStyle());
      _cached = DefaultTextStyle(
        style: base,
        child: MarkdownBody(
          data: widget.data,
          // selectable 会抢占长按弹系统选择菜单;这里关掉,交给外层气泡的长按操作菜单
          // (复制全文 / 重新生成)。需要选词复制的场景用菜单里的“复制全文”。
          selectable: false,
          onTapLink: (_, href, __) => widget.onTapLink?.call(href),
          builders: {'pre': CodeBlockBuilder()},
          styleSheet: widget.sheet,
        ),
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
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final rm = reduceMotion(context);
    if (rm && _ac.isAnimating) {
      _ac.stop();
    } else if (!rm && !_ac.isAnimating) {
      _ac.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _ac.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    // 无障碍:系统开启“减少动画”时,光标不闪烁只常显
    if (reduceMotion(context)) {
      return Container(
        width: 3,
        height: 18,
        margin: const EdgeInsets.only(left: 1),
        decoration: BoxDecoration(
          color: cs.primary,
          borderRadius: BorderRadius.circular(2),
        ),
      );
    }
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
  a.tools.fold(
    a.tools.length,
    (acc, t) => Object.hash(
      acc,
      identityHashCode(t.title),
      identityHashCode(t.preview),
      identityHashCode(t.result),
      t.running,
      t.isError,
      t.open,
    ),
  ),
);

int _userFp(UserMsg u) =>
    Object.hash(identityHashCode(u.text), u.runOpen, u.failed, u.steered, u.ts, u.echoed);

/// 折叠条/时间轴摘要视角的轮指纹:不含 text——流式出字只改文本,
/// 折叠条只画图标/计数/状态,不该跟着重建
int _stripTurnFp(AssistantMsg a) => Object.hash(
  identityHashCode(a.thinking),
  a.thinkSegs,
  a.thinkOpen,
  a.streaming,
  a.endTs,
  identityHashCode(a.stopNote),
  a.metaOpen,
  a.ts,
  identityHashCode(a.usage),
  a.tools.fold(
    a.tools.length,
    (acc, t) => Object.hash(
      acc,
      identityHashCode(t.title),
      identityHashCode(t.preview),
      identityHashCode(t.result),
      t.running,
      t.isError,
      t.open,
    ),
  ),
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
  final bool live; // 当前任务在跑:尾注耗时走活表
  const _StripBlock(
    this.user,
    this.turns,
    this.lastTs, {
    this.waiting = false,
    this.live = false,
  });
  // key 只锚 user:带 lastTs 会在流式期间每个新 turn 换 key,
  // 整条连动画状态一起重建,_Breath 弹跳从头重置看起来像闪烁
  @override
  Key get key => ValueKey('strip#${user?.hashCode}');
  @override
  int get fingerprint => Object.hash(
    identityHashCode(user),
    user?.runOpen,
    waiting,
    live,
    user?.ts,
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
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final rm = reduceMotion(context);
    if (rm && _ac.isAnimating) {
      _ac.stop();
    } else if (!rm && !_ac.isAnimating) {
      _ac.repeat();
    }
  }

  @override
  void dispose() {
    _ac.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final dots = Row(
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
    );
    // 无障碍:减少动画时三点静态等亮,仍是“等待中”信号
    if (!reduceMotion(context))
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: dots,
      );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Opacity(opacity: 0.85, child: dots),
    );
  }
}

/// 折叠条 chips 行 + 胶囊绘制层(agent loop 可视化)。子项横排(间距 2、交叉轴居中),
/// 活动子项背后画一枚半透明胶囊:阶段前进(请求→思考→工具→回复)时在 chip 间滑动;
/// 下一轮回到 ☁ 时(回绕,活动下标往回跳)原位淡出、到 ☁ 再淡入并带一圈亮度脉冲 =
/// "新一轮开始了",不滑回去;run 收敛(无活动)原位淡出。全部只在 paint 层做,子项布局
/// 与条高不变;减少动画时直接跳位。自带 Ticker,过渡结束即停,静止时零开销。
/// 原型:2026-12-07 strip-loop 方案 b 拍板。
class _PhaseRow extends StatefulWidget {
  final int active; // 活动 chip 下标,-1 = 无(run 已收敛)
  final Color? color; // 胶囊底色,随阶段
  final bool animate;
  final List<Widget> children;
  const _PhaseRow({
    required this.active,
    required this.color,
    required this.animate,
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
    children: widget.children,
  );
}

class _PhaseRowRender extends MultiChildRenderObjectWidget {
  final TickerProvider vsync;
  final int active;
  final Color? color;
  final bool animate;
  const _PhaseRowRender({
    required this.vsync,
    required this.active,
    required this.color,
    required this.animate,
    required super.children,
  });

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderPhaseRow(vsync)
        ..active = active
        ..color = color
        ..animate = animate;

  @override
  void updateRenderObject(BuildContext context, _RenderPhaseRow renderObject) {
    renderObject
      ..active = active
      ..color = color
      ..animate = animate;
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
  double get debugAlpha => _alpha;
  bool get debugTickerActive => _ticker.isActive;

  @override
  double computeMinIntrinsicWidth(double height) =>
      _sumIntrinsicWidth((c) => c.getMinIntrinsicWidth(height));
  @override
  double computeMaxIntrinsicWidth(double height) =>
      _sumIntrinsicWidth((c) => c.getMaxIntrinsicWidth(height));
  @override
  double computeMinIntrinsicHeight(double width) =>
      _maxIntrinsicHeight((c) => c.getMinIntrinsicHeight(width));
  @override
  double computeMaxIntrinsicHeight(double width) =>
      _maxIntrinsicHeight((c) => c.getMaxIntrinsicHeight(width));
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
      Size(w + _gap * math.max(0, childCount - 1), h),
    );
    // 横排 + 交叉轴居中
    var x = 0.0;
    c = firstChild;
    while (c != null) {
      final cd = c.parentData as _PhaseParentData;
      cd.offset = Offset(x, (h - c.size.height) / 2);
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
      // 淡入时的亮度脉冲:一圈逐渐扩散消失的描边(原型的 arrive 光环)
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

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

/// 折叠条尾注活表:任务在跑时每秒走一格,收敛后父级换回静态 Text。跟 _Breath 一样挂在
/// 帧时钟上(run 期间本来就一直出帧),只在字变了才 setState,不碰整条 chips;起点取一次
/// 本机钟,之后按帧时间累加(手机/PC 钟差用 skewMs 换算到服务端时间轴)。
class _RunClock extends StatefulWidget {
  final int startTs; // 服务端时间轴上的起点(用户消息 ts)
  final int skewMs; // 服务端钟 − 本机钟
  final TextStyle style;
  const _RunClock({
    required this.startTs,
    required this.skewMs,
    required this.style,
  });

  @override
  State<_RunClock> createState() => _RunClockState();
}

class _RunClockState extends State<_RunClock>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  late int _t0 = DateTime.now().millisecondsSinceEpoch; // 起跑时的本机钟
  late String _text = fmtDur(_elapsedAt(0));

  int _elapsedAt(int frameMs) => math.max(
    0,
    _t0 + frameMs + widget.skewMs - widget.startTs,
  );

  void _tick(Duration elapsed) {
    final t = fmtDur(_elapsedAt(elapsed.inMilliseconds));
    if (t != _text) setState(() => _text = t);
  }

  @override
  void initState() {
    super.initState();
    _ticker.start();
  }

  @override
  void didUpdateWidget(_RunClock old) {
    super.didUpdateWidget(old);
    if (old.skewMs != widget.skewMs || old.startTs != widget.startTs) {
      // 钟差中途估出来了:从现在起按新钟差算
      _t0 = DateTime.now().millisecondsSinceEpoch;
      _text = fmtDur(_elapsedAt(0));
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Text(_text, style: widget.style);
}

/// 工作中的图标弹跳:小皮球原地上下蹦,落地压扁、空中拉伸,active=false 时静态图标。
/// 弹跳高度走真抛物线 hop=4t(1-t)(离地快、顶点飘,像受重力),落地瞬间 scaleX 挤宽/
/// scaleY 压扁模拟碰撞。全部 Transform 绘制层,宽度零变化,不引入布局抖动。
/// 独立 StatefulWidget 自驱动 AnimationController,不依赖外部 setState
class _Breath extends StatefulWidget {
  final IconData icon;
  final Color color;
  final bool active;
  const _Breath({
    required this.icon,
    required this.color,
    required this.active,
  });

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
  void didChangeDependencies() {
    super.didChangeDependencies();
    final rm = reduceMotion(context);
    if (widget.active && !rm && !_ctl.isAnimating) {
      _ctl.repeat();
    } else if ((!widget.active || rm) && _ctl.isAnimating) {
      _ctl
        ..stop()
        ..value = 1;
    }
  }

  @override
  void didUpdateWidget(_Breath old) {
    super.didUpdateWidget(old);
    final rm = reduceMotion(context);
    if (widget.active && !rm && !_ctl.isAnimating) {
      _ctl.repeat();
    } else if ((!widget.active || rm) && _ctl.isAnimating) {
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
    // 无障碍:减少动画时不弹跳,但保留轮廓→实心的状态信号
    if (!widget.active || reduceMotion(context)) {
      return Icon(
        widget.active ? _filledOf(widget.icon) : widget.icon,
        size: 13,
        color: widget.color,
      );
    }
    // 工作中:轮廓变实心(实心/轮廓的形状差远比亮度差醒目)+ 皮球弹跳。
    // t 每周期 0→1:hop 抛物线 0→1→0,起跳/落地都在周期首尾,repeat() 无缝循环。
    final icon = Icon(_filledOf(widget.icon), size: 13, color: widget.color);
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
      child: icon,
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

// ---------------- 用户气泡长文折叠 / 技能注入芯片 ----------------

/// 超过 8 行的用户消息默认折起,点“展开全文”再看;
/// 折叠高度用 TextPainter 预估(纯展示,不参与布局几何判断,安全)
class _UserFoldText extends StatefulWidget {
  const _UserFoldText(this.text, this.style, {this.onEditResend});

  final String text;
  final TextStyle style;

  /// 长按菜单里的“编辑重发”(放回输入框);由气泡层注入 ChatController
  final VoidCallback? onEditResend;

  @override
  State<_UserFoldText> createState() => _UserFoldTextState();
}

class _UserFoldTextState extends State<_UserFoldText> {
  static const _foldAt = 8;
  bool _expanded = false;

  /// 可选择的正文 + 中文长按菜单(系统默认菜单英文且缺“编辑重发”)
  Widget _selectable() {
    // 每个自定义项都要自己收工具条(hideToolbar),否则菜单挂在原地不关
    void close(EditableTextState editable) => editable.hideToolbar();
    return SelectableText(
      widget.text,
      style: widget.style,
      contextMenuBuilder: (ctx, editable) =>
          AdaptiveTextSelectionToolbar.buttonItems(
            anchors: editable.contextMenuAnchors,
            buttonItems: [
              ContextMenuButtonItem(
                label: '全选',
                onPressed: () =>
                    editable.selectAll(SelectionChangedCause.toolbar),
              ),
              ContextMenuButtonItem(
                label: '复制选中',
                onPressed: () {
                  editable.copySelection(SelectionChangedCause.toolbar);
                  close(editable);
                  toastSmall(ctx, '已复制选中');
                },
              ),
              ContextMenuButtonItem(
                label: '复制全文',
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: widget.text));
                  close(editable);
                  toastSmall(ctx, '已复制全文');
                },
              ),
              if (widget.onEditResend != null)
                ContextMenuButtonItem(
                  label: '编辑重发',
                  onPressed: () {
                    close(editable);
                    widget.onEditResend!();
                  },
                ),
            ],
          ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 超长文本(未剥干净的注入等)不做行数预估,直接全量展示,避免卡顿
    final count = widget.text.length < 6000 ? _countLines(context) : 0;
    if (count <= _foldAt || _expanded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _selectable(),
          if (count > _foldAt)
            _foldToggle(context, '收起', Icons.expand_less_rounded),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 折叠态用 Text(SelectableText 不支持 overflow);展开后才可长按选择
        Text(
          widget.text,
          style: widget.style,
          maxLines: _foldAt,
          overflow: TextOverflow.ellipsis,
        ),
        _foldToggle(context, '展开全文 · $count 行', Icons.expand_more_rounded),
      ],
    );
  }

  Widget _foldToggle(BuildContext context, String label, IconData icon) {
    final ink = widget.style.color ?? Theme.of(context).colorScheme.onSurface;
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: () => setState(() => _expanded = !_expanded),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: T.fsLabel,
                fontWeight: FontWeight.w600,
                color: ink.withValues(alpha: 0.85),
              ),
            ),
            Icon(icon, size: 16, color: ink.withValues(alpha: 0.85)),
          ],
        ),
      ),
    );
  }

  int _countLines(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width - 24 - 32; // 减去气泡边距与内边距
    final tp = TextPainter(
      text: TextSpan(text: widget.text, style: widget.style),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: width.clamp(80, 2000));
    final n = tp.computeLineMetrics().length;
    tp.dispose();
    return n;
  }
}

/// 用户消息开头的 <skill …>注入块 → 一颗芯片,点开滚动区里看源文
class _SkillChip extends StatefulWidget {
  const _SkillChip({required this.name, required this.full});

  final String name;
  final String full;

  @override
  State<_SkillChip> createState() => _SkillChipState();
}

class _SkillChipState extends State<_SkillChip> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => setState(() => _open = !_open),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.white.withValues(alpha: 0.28)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.bolt_rounded, size: 14, color: T.textOnGradient),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    '技能 · ${widget.name}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: T.fsLabel,
                      fontWeight: FontWeight.w600,
                      color: T.textOnGradient,
                    ),
                  ),
                ),
                const SizedBox(width: 5),
                Icon(
                  _open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                  size: 15,
                  color: T.textOnGradient.withValues(alpha: 0.8),
                ),
              ],
            ),
          ),
        ),
        if (_open)
          Container(
            margin: const EdgeInsets.only(top: 6),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(10),
            ),
            constraints: const BoxConstraints(maxHeight: 280),
            child: SingleChildScrollView(
              child: SelectableText(
                widget.full,
                style: TextStyle(
                  fontSize: T.fsMicroDecor,
                  height: 1.45,
                  color: T.textOnGradient.withValues(alpha: 0.9),
                  fontFamily: cs.brightness == Brightness.dark
                      ? null
                      : 'monospace',
                ),
              ),
            ),
          ),
      ],
    );
  }
}
