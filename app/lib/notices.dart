import 'dart:convert';

/// 站内通知托盘的任务完成条目(未读才在列,同会话多次跑完合并为一条):
/// 只在内存 + prefs(`notices.<serverUrl>`)里存,上限 noticeMax 条、
/// 超 noticeTtl 过期;面板只读,消未读走「进会话 / 左滑单条 / 全部已读」
class NoticeEntry {
  final String sid; // 会话 id(合并键)
  final String cwd; // 会话工作目录(跳转凭据之一)
  final String? path; // 会话文件路径(服务器重启后 id 失效,靠它兜底)
  final String name; // 展示名(空则反序列化时兜底「后台会话」)
  final int count; // 合并的完成次数
  final int ts; // 最近一次完成的毫秒时间戳
  final bool aborted; // 最近一次收尾是否为被中止

  const NoticeEntry({
    required this.sid,
    required this.cwd,
    this.path,
    required this.name,
    required this.ts,
    this.count = 1,
    this.aborted = false,
  });

  Map<String, dynamic> toJson() => {
    'sid': sid,
    'cwd': cwd,
    if (path != null && path!.isNotEmpty) 'path': path,
    'name': name,
    'count': count,
    'ts': ts,
    if (aborted) 'aborted': true,
  };

  static NoticeEntry? tryParse(Object? o) {
    if (o is! Map) return null;
    final sid = o['sid'];
    final cwd = o['cwd'];
    if (sid is! String || sid.isEmpty || cwd is! String) return null;
    final path = o['path'];
    final name = o['name'];
    return NoticeEntry(
      sid: sid,
      cwd: cwd,
      path: path is String && path.isNotEmpty ? path : null,
      name: name is String && name.isNotEmpty ? name : '后台会话',
      count: o['count'] is int && (o['count'] as int) > 0
          ? o['count'] as int
          : 1,
      ts: o['ts'] is int ? o['ts'] as int : 0,
      aborted: o['aborted'] == true,
    );
  }
}

const noticeMax = 50;
const noticeTtl = Duration(days: 7);

/// 存储反序列化:坏 JSON 返回空;过期条目丢弃,按时间新→旧排序,超量截断
List<NoticeEntry> decodeNotices(String? raw) {
  if (raw == null || raw.isEmpty) return const [];
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } catch (_) {
    return const [];
  }
  if (decoded is! List) return const [];
  final deadline = DateTime.now().subtract(noticeTtl).millisecondsSinceEpoch;
  final list = <NoticeEntry>[];
  for (final o in decoded.cast<Object?>()) {
    final e = NoticeEntry.tryParse(o);
    if (e != null && e.ts >= deadline) list.add(e);
  }
  list.sort((a, b) => b.ts.compareTo(a.ts));
  if (list.length > noticeMax) list.removeRange(noticeMax, list.length);
  return list;
}

String encodeNotices(List<NoticeEntry> list) =>
    jsonEncode([for (final e in list) e.toJson()]);

/// 未读账本:sid → 已看到的收尾时间(ms,服务端时钟)。与托盘同机制按服务器分键持久化;
/// 冷启动/重连扫描拿列表行 settledAt 与之比对,补出「App 关着时完成的任务」
const seenMax = 300; // 账本容量上限:超量丢最旧(值最小)的,防会话 id 无限累积

Map<String, int> decodeSeen(String? raw) {
  if (raw == null || raw.isEmpty) return const {};
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } catch (_) {
    return const {};
  }
  if (decoded is! Map) return const {};
  final m = <String, int>{};
  decoded.forEach((k, v) {
    if (k is String && k.isNotEmpty && v is int && v > 0) m[k] = v;
  });
  return m;
}

String encodeSeen(Map<String, int> m) {
  if (m.length > seenMax) {
    final sorted = m.entries.toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    for (final e in sorted.take(m.length - seenMax)) {
      m.remove(e.key); // 丢最旧
    }
  }
  return jsonEncode(m);
}

/// 站内通知(前台轻提示):由 ChatScreen 消费后置 null。任务完成提醒不走这里
/// (走通知托盘 notice_ledger.dart);带 sid/cwd 的是可回跳形态,SnackBar 附「查看」动作
/// 打开该会话(path 可空时回跳退化为按会话 id 匹配)
class AppNotice {
  final String text;
  final String? sid; // 跳转目标会话 id
  final String? cwd; // 目标会话所在工作区
  final String? path; // 会话文件路径(可靠凭据,服务器重启后 id 会失效)
  const AppNotice(this.text, {this.sid, this.cwd, this.path});

  /// 可回跳:至少要有目标会话 id 与工作区
  bool get canJump => sid != null && cwd != null;
}
