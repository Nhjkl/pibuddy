import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart'
    show precisionErrorTolerance; // hitTest 夹紧用
import 'package:flutter/rendering.dart'; // 折叠条胶囊绘制层(RenderBox 容器 mixin)
import 'package:flutter/scheduler.dart' show Ticker; // 胶囊过渡自驱
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart' show ApiException;
import '../chat_controller.dart';
import '../models.dart';
import '../run_groups.dart';
import '../tokens.dart';
import '../util.dart';
import 'attach_button.dart';
import 'code_block.dart';
import 'dialogs.dart'; // showSheet:全屏查看本轮过程的底部抽屉
import 'image_viewer.dart';
import 'quotes.dart';
import 'radial_menu.dart';
import 'remote_image.dart';
import 'run_anchor.dart';
import 'typing.dart';

part 'answer_block.dart';
part 'bubbles_ask.dart';
part 'bubbles_assistant.dart';
part 'bubbles_media.dart';
part 'bubbles_user.dart';
part 'child_detail.dart';
part 'child_detail_input.dart';
part 'phase_row.dart';
part 'run_clock.dart';
part 'run_sheet.dart';
part 'timeline.dart';
part 'transcript_view.dart';

// ---------------- 消息气泡区 ----------------

/// 时间戳 / 计数等辅助小字(信息性文字,须达 4.5:1:
/// 浅色不吃透明度 onSurfaceVariant 本身 6.8:1,深色仅轻度弱化)
TextStyle _micro(ColorScheme cs, {double alpha = 0.75}) {
  final base = cs.brightness == Brightness.dark
      ? cs.onSurfaceVariant.withValues(alpha: alpha)
      : cs.onSurfaceVariant;
  return TextStyle(fontSize: T.fsMicro, height: 1.2, color: base);
}

void _openLink(BuildContext context, String? href) async {
  if (href == null) return;
  final u = Uri.tryParse(href);
  if (u == null || !u.hasScheme || !await canLaunchUrl(u)) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('无法打开链接: $href')));
    }
    return;
  }
  await launchUrl(u, mode: LaunchMode.externalApplication);
}

void copyText(BuildContext context, String text) {
  Clipboard.setData(ClipboardData(text: text));
  toast(context, '已复制');
}

// ---------------- 会话图集:点任意一张图,从这张开始左右滑看整个会话的图 ----------------

/// 客户端展开选中的技能注入块(含 name 属性),在用户气泡里折成芯片
final _skillRe = RegExp(
  r'^<skill\b[^>]*name="([^"]+)"[^>]*>[\s\S]*?</skill\s*>',
  caseSensitive: false,
);

/// 服务端上传为防重名给文件加的前缀(`时间戳36进制+6位随机-`),图集小字里去掉
final _uploadPrefixRe = RegExp(r'^[0-9a-z]{14}-');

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

/// 工具名 → 专属图标:折叠条/时间轴统一,识别不了的回退通用工具图标
IconData toolIcon(String n) {
  final s = n.toLowerCase();
  if (s.contains('bash') ||
      s.contains('shell') ||
      s.contains('terminal') ||
      s.contains('exec')) {
    return Icons.terminal;
  }
  if (s.contains('web') ||
      s.contains('browser') ||
      s.contains('http') ||
      s.contains('url')) {
    return Icons.public;
  }
  if (s.contains('figma') || s.contains('design')) return Icons.design_services;
  if (s.contains('screenshot') ||
      s.contains('image') ||
      s.contains('photo') ||
      s.contains('vision')) {
    return Icons.image_outlined;
  }
  if (s.contains('delegate') || s.contains('agent')) return Icons.groups;
  if (s.contains('edit') || s.contains('patch') || s.contains('modify')) {
    return Icons.edit_outlined;
  }
  if (s.contains('write') || s.contains('save') || s.contains('create')) {
    return Icons.save_outlined;
  }
  if (s.contains('compress')) return Icons.compress;
  if (s.contains('read') || s.contains('view') || s.contains('cat')) {
    return Icons.description_outlined;
  }
  if (s.contains('grep') || s.contains('search') || s == 'rg') {
    return Icons.search;
  }
  if (s == 'fd' ||
      s.contains('find') ||
      s.contains('glob') ||
      s.contains('folder')) {
    return Icons.folder_open;
  }
  return Icons.build_circle_outlined;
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
  _toolsFp(a.tools),
);

/// 工具胶囊列表的轮指纹(两条指纹函数共用的尾部)
int _toolsFp(List<ToolItem> tools) => tools.fold(
  tools.length,
  (acc, t) => Object.hash(
    acc,
    identityHashCode(t.title),
    identityHashCode(t.preview),
    identityHashCode(t.result),
    t.running,
    t.isError,
    t.childRev, // 子代理进度事件不经 result/imgs 通道,单独入指纹
    t.open,
  ),
);

int _userFp(UserMsg u) => Object.hash(
  identityHashCode(u.text),
  u.runOpen,
  u.runFilter,
  u.failed,
  u.steered,
  u.ts,
  u.echoed,
);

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
  _toolsFp(a.tools),
);

/// 答案气泡展示哪一轮:末轮有字就是末轮;末轮还没出字(思考/跑工具中)或整轮无字
/// (中止在工具后)时留用最近一条有字的轮,等下一段回复出字才换——每轮一起步就把
/// 上一段冲掉,用户来不及看。都没有字则退回末轮。
AssistantMsg _answerTurn(List<AssistantMsg> run) {
  final last = run.last;
  if (last.text.isNotEmpty) return last;
  for (var i = run.length - 2; i >= 0; i--) {
    if (run[i].text.isNotEmpty) return run[i];
  }
  return last;
}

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

/// 折叠条(某轮用户消息的全部中间过程摘要)
class _StripBlock extends _Block {
  final UserMsg? user; // 锚点/开合态载体
  final List<AssistantMsg> turns; // 含末轮(末轮文本由气泡展示);初始等接口时为空
  final int? lastTs;
  final bool waiting; // 正在等接口(☁ 呼吸,请求数 +1)
  final bool live; // 当前任务在跑:尾注耗时走活表

  /// 轮内插话(插入位置, 消息):条上出 ✋×N chip,点了筛选时间轴
  final List<(int, UserMsg)> steers;
  const _StripBlock(
    this.user,
    this.turns,
    this.lastTs, {
    this.waiting = false,
    this.live = false,
    this.steers = const [],
  });
  // key 只锚 user:带 lastTs 会在流式期间每个新 turn 换 key,
  // 整条连动画状态一起重建,_Breath 弹跳从头重置看起来像闪烁
  @override
  Key get key => ValueKey('strip#${user?.hashCode}');
  @override
  int get fingerprint => Object.hash(
    identityHashCode(user),
    user?.runOpen,
    user?.runFilter, // chip 选中态随筛选变化,条要重烘
    waiting,
    live,
    user?.ts,
    lastTs,
    turns.fold(turns.length, (acc, a) => Object.hash(acc, _stripTurnFp(a))),
    // 条只画插话个数:计数入指纹驱动 ✋ chip 重烘,文本实例不入(回显不换个数)
    steers.length,
  );
}

/// 展开的中间过程时间轴(仅在 runOpen 时存在)
class _TimelineBlock extends _Block {
  final UserMsg? user;
  final List<AssistantMsg> turns;

  /// 答案气泡正在展示的那轮;非 live 时它的文本行不在时间轴里再铺一遍,
  /// 筛选视图保留以对上 💬 计数
  final AssistantMsg? bubble;
  final String? filter; // chip 筛选:非 null 时只渲染该类行并附轮次胶囊

  /// 轮内插话 (插入位置, 消息):渲染在第 at 条轮的行之前;at == turns.length
  /// 表示尚无后续轮,渲染在时间轴末尾
  final List<(int, UserMsg)> steers;
  const _TimelineBlock(
    this.user,
    this.turns, {
    this.bubble,
    this.filter,
    this.steers = const [],
  });
  @override
  Key get key => ValueKey('tl#${user?.hashCode}');
  @override
  int get fingerprint => Object.hash(
    identityHashCode(user),
    user?.runOpen,
    bubble?.hashCode,
    filter,
    // 插话回显会换 text 实例并翻转 echoed:都入指纹驱动插话行重烘
    steers.fold(
      steers.length,
      (acc, s) =>
          Object.hash(acc, s.$1, identityHashCode(s.$2.text), s.$2.echoed),
    ),
    turns.fold(turns.length, (acc, a) => Object.hash(acc, _assistantFp(a))),
  );
}

/// 一轮 assistant:答案气泡(过程在折叠条里)
class _TurnBlock extends _Block {
  final AssistantMsg m;
  final bool held; // 留用:末轮还没出字,气泡先继续显示这条早先的轮
  final String note; // 留用时末轮的停止说明:中止/出错落在末轮,正文却是上一段的
  const _TurnBlock(this.m, {this.held = false, this.note = ''});
  @override
  Key get key => ObjectKey(m);
  @override
  int get fingerprint => Object.hash(_assistantFp(m), held, note);
}
