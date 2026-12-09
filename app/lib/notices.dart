import 'dart:convert';

/// 站内通知托盘的任务完成条目(未读才在列,同会话多次跑完合并为一条):
/// 只在内存 + prefs(`notices.<serverUrl>`)里存,上限 noticeMax 条、
/// 超 noticeTtl 过期,点开面板即全部清空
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
      count: o['count'] is int && (o['count'] as int) > 0 ? o['count'] as int : 1,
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
