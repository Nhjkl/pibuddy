import 'dart:async';

import 'api.dart';
import 'error_log.dart';
import 'sse/sse_error.dart';

/// 会话事件流的生命周期:订阅、断线阶梯重连、服务端丢会话时按文件找回、快照对齐。
///
/// 快照对齐走 seq 协议:订阅即开始暂存事件,`/messages` 快照落地后按 seq 门统一应用,
/// 订阅→快照的间隙不丢事件、重放免疫;拉不到快照就退避重拉,直到成功。
///
/// 不懂消息语义:事件原样交给 [onEvent],快照原样交给 [onSnapshot]。
/// 会话切换由 owner 调 [attach] / [detach],两者都推进代际,在途的旧快照/重连/找回自动作废。
class SessionLink {
  SessionLink({
    required this.api,
    required this.cwd,
    required this.lite,
    required this.onChange,
    required this.onEvent,
    required this.onSnapshot,
    required this.onGone,
    required this.onRevived,
  });

  final Api Function() api;
  final String Function() cwd; // 按文件找回时用它列会话
  final bool Function() lite; // 简洁模式开没开:订阅与快照按它带 ?lite=1,变了走 [remode]
  final void Function() onChange;
  final void Function(Map<String, dynamic> ev) onEvent;
  final void Function(Map<String, dynamic> resp)
  onSnapshot; // GET /messages 的返回
  final void Function() onGone; // 服务端确认会话已不存在(删除/重启后文件没了)
  final void Function(Map<String, dynamic> reopened, String path) onRevived;

  String? _sid;
  int _gen = 0;
  bool _disposed = false;

  bool connected = false; // SSE 流是否存活
  bool seenOpen = false; // 本次订阅是否已收到 _open(区分首连/重连)
  bool snapshotOk =
      false; // 当前会话是否已有对齐过的快照(keepLocal 路径本地即真相):首连 _open 时仍为 false 就补拉
  int syncInFlight = 0; // 在途快照数:_open 触发补拉前确认没有在途的,免得每次进会话都拉两遍
  bool historyFailed = false; // 历史快照重试耗尽(弱网/服务端不可达):UI 给出"载入失败·重试"而非骨架屏
  // 重连退避阶梯(秒数倍数,乘 reconnectBackoffMs):前两级(2/3)快,吃掉常规网络抖动;
  // 之后逐级拉长,封顶 30× —— 后台挂着不高频空转,人回前台有 reconnectNow 兑底
  static const _reconnectLadder = <int>[2, 3, 5, 8, 13, 21, 30];
  // 前两级只当抖动纯重连;仍连不上才怀疑服务端丢了内存会话,按文件找回
  static const _reviveAfterTries = 2;
  // 快照重试:最多 6 次(耗尽给「载入失败·重试」),位移封顶 2^5=32×(再大间隔已无意义)
  static const _resyncMaxTries = 6;
  static const _resyncShiftCap = 5;

  int reconnectBackoffMs = 1000; // 阶梯秒数 × 该系数;测试压缩到 20 让重连几拍内走完
  int resyncBackoffMs = 2000; // 快照重试退避基值;测试可调小
  int lastSeq = 0; // seq≤此值的事件已被快照覆盖,直接丢弃
  bool buffering = false; // 订阅→快照对齐之间的事件先暂存,对齐后按 seq 门统一应用
  final List<Map<String, dynamic>> buf = [];
  int syncGen = 0; // 快照同步代际:防新旧两次同步互踩
  StreamSubscription? _sub;
  void Function()? _cancel;
  Timer? rTimer; // 重连退避定时器
  int rTries = 0;
  Timer? _resyncTimer;
  int resyncTries = 0;
  bool _resyncOnOpen = false; // remode 后等新连接的 _open 再拉快照(订阅先于快照才不丢事件)

  /// 绑定会话并订阅(订阅即开始暂存事件:hello 与快照之间不丢事件)
  void attach(String id) {
    detach();
    _sid = id;
    _subscribe();
  }

  /// 断开并复位:取消订阅/定时器,清缓冲,代际 +1
  void detach() {
    _gen++;
    _sid = null;
    rTimer?.cancel();
    rTimer = null;
    rTries = 0;
    _resyncTimer?.cancel();
    resyncTries = 0;
    _sub?.cancel();
    _cancel?.call();
    _sub = null;
    _cancel = null;
    connected = false;
    seenOpen = false;
    snapshotOk = false;
    historyFailed = false;
    lastSeq = 0; // 新会话 = 新序号空间
    syncGen++;
    buf.clear();
    buffering = false;
  }

  void dispose() {
    _disposed = true;
    detach();
  }

  /// seq 门:快照已含的旧事件(seq≤lastSeq)返回 false,调用方直接丢弃
  bool acceptSeq(dynamic sq) {
    if (sq is num) {
      final s = sq.toInt();
      if (s <= lastSeq) return false;
      lastSeq = s;
    }
    return true;
  }

  void bumpSeq(int s) {
    if (s > lastSeq) lastSeq = s;
  }

  void buffer(Map<String, dynamic> ev) => buf.add(ev);

  void onOpen() {
    final wasDown = !connected && seenOpen;
    connected = true;
    rTries = 0;
    rTimer?.cancel();
    rTimer = null;
    onChange();
    // 新连接 = 新的快照预算:之前离线期间耗尽的重试次数不该让这次对齐只剩一次机会
    resyncTries = 0;
    if (wasDown) {
      ErrorLog.add('已重连');
      unawaited(sync()); // 订阅时已开暂存,对齐后统一应用
    } else if (_resyncOnOpen || (!snapshotOk && syncInFlight == 0)) {
      // remode(简洁/详细切换)或首连但快照还没对齐过(进会话时的快照预算已耗尽/仍在退避):
      // 借这次连接补拉,否则显示已连接却永久空 transcript。订阅时可能已放行过暂存,这里重新开暂存
      _resyncOnOpen = false;
      buffering = true;
      unawaited(sync());
    }
    seenOpen = true;
  }

  /// 简洁模式切换:事件流的 lite 参数变了 → 重订阅(新 URL),并由新连接的 _open 重拉
  /// 对应模式的快照。在途旧快照作废(syncGen++);期间事件照旧暂存,seq 门对齐
  void remode() {
    if (_sid == null || _disposed) return;
    syncGen++;
    _resyncOnOpen = true;
    _sub?.cancel();
    _cancel?.call();
    connected = false;
    seenOpen = false;
    _subscribe();
    onChange();
  }

  void _subscribe() {
    buffering = true;
    final e = api().events(_sid!, lite: lite());
    _cancel = e.cancel;
    _sub = e.events.listen(
      onEvent,
      onError: _onDown,
      onDone: () => _onDown(StateError('连接关闭')),
    );
  }

  void _onDown(Object err) {
    if (_sid == null || _disposed) return;
    if (!connected && rTimer != null) return; // 已在重连排队
    ErrorLog.add('SSE 断开: $err');
    connected = false;
    onChange();
    final gen = _gen;
    // 404 = 服务端可达但内存里没这个会话(重启/TTL 回收/另一端删除):第一级就按文件找回,不必空转两级;
    // 连接层失败 = 服务端不可达:探测也是白等(GET 最长 ~20s),直接退避重连
    final gone = err is SseHttpException && err.status == 404;
    final unreachable = err is SseUnreachable;
    final i = rTries < _reconnectLadder.length - 1
        ? rTries
        : _reconnectLadder.length - 1;
    final d = _reconnectLadder[i];
    rTimer = Timer(Duration(milliseconds: reconnectBackoffMs * d), () async {
      rTimer = null;
      if (_disposed || gen != _gen) return; // 排队期间切了会话:新会话自带订阅
      // 连不上但服务端可达:多为服务重启丢了内存会话 → 按文件找回
      if ((gone || (!unreachable && rTries >= _reviveAfterTries)) &&
          await _revive(gen)) {
        return;
      }
      if (_disposed || gen != _gen) return; // revive 期间切了会话:别给新会话 rTries++/重订阅
      rTries++;
      reconnect();
    });
  }

  /// 服务端丢了内存会话(重启/TTL 回收/另一端删除)时按 cwd+path 找回并重开。
  /// 进入时冻结代际与会话 id:每个 await 后检查,用户已切走就不再碰新会话的状态。
  /// 返回 true 让阶梯停手(已恢复,或新会话有自己的订阅);false 继续退避重连
  Future<bool> _revive(int gen) async {
    final sid = _sid, cwd = this.cwd();
    if (sid == null) return false;
    bool stale() => _disposed || gen != _gen || _sid != sid;
    try {
      final r = await api().get('/api/sessions', {'cwd': cwd});
      if (stale()) return true;
      Map<String, dynamic>? hit;
      for (final s
          in ((r['sessions'] ?? []) as List).cast<Map<String, dynamic>>()) {
        if (s['id'] == sid) {
          // 用冻结的 sid:此刻 _sid 可能已是用户刚切过去的新会话
          hit = s;
          break;
        }
      }
      if (hit == null) {
        detach();
        onGone();
        return true;
      }
      final path = hit['path'] as String;
      final nr = await api().post('/api/sessions', {'cwd': cwd, 'path': path});
      if (stale()) return true;
      ErrorLog.add('服务端重启，已按文件恢复会话');
      onRevived(nr, path);
      return true;
    } catch (_) {
      return stale(); // 服务端仍不可达 → false 继续退避;已切走 → true 停阶梯
    }
  }

  void reconnect() {
    if (_sid == null || connected || _disposed) return;
    _sub?.cancel();
    _cancel?.call();
    _subscribe();
  }

  /// 已断线则立即重连,不等退避(切回前台 / 发消息前试探)
  void reconnectNow() {
    if (!connected && _sid != null && !_disposed) {
      rTimer?.cancel();
      rTimer = null;
      // 后台期间阶梯常已爬到 30s 上限;触发这里即人回来了/网络环境已换,台阶作废。
      // 解锁后 WiFi 重关联的头一次尝试多半失败,不归零就要干等旧台阶(最长 30s+)才下一跳
      rTries = 0;
      reconnect();
    }
  }

  /// 快照对齐(首次进入 + 重连共用):拉 messages+lastSeq,暂存事件按 seq 门统一应用。
  /// 服务端先取 messages 再取 lastSeq → seq>lastSeq 的事件都可安全重放
  Future<void> sync() async {
    final g = ++syncGen;
    final myGen = _gen;
    final id = _sid;
    if (id == null) {
      drain();
      return;
    }
    syncInFlight++;
    try {
      final r = await api().get(
        '/api/sessions/$id/messages',
        lite() ? {'lite': '1'} : null,
      );
      if (_disposed || myGen != _gen || g != syncGen) return; // 更新的同步接管
      lastSeq = ((r['lastSeq'] ?? 0) as num).toInt();
      _resyncTimer?.cancel();
      resyncTries = 0;
      snapshotOk = true;
      historyFailed = false;
      onSnapshot(r);
    } catch (_) {
      // 快照拉不到(网络抖动/机器负载饿死事件循环):退化为按 hello 的 lastSeq
      // 直接放行暂存事件,并安排退避重试 —— 否则恢复阶段会静默空 transcript 且永不自愈。
      // 只给仍是当前代际的会话排重试:被更新一次同步接管的失败不该再排一次重建
      if (!_disposed && myGen == _gen && g == syncGen) _scheduleResync();
    } finally {
      syncInFlight--;
    }
    if (_disposed || myGen != _gen || g != syncGen) return;
    drain();
  }

  /// 懒创建首发:本地 transcript 即真相,不拉快照;hello 的 lastSeq 作序号基线
  void syncLocal() {
    drain();
    snapshotOk = true;
  }

  /// 快照拉取失败后按 2/4/8/15s… 退避重拉,直到成功;代际门保证旧尝试自动作废
  void _scheduleResync() {
    _resyncTimer?.cancel();
    if (_disposed || _sid == null) return;
    if (resyncTries >= _resyncMaxTries) {
      ErrorLog.add('快照同步失败,已停止重试(重新进入会话可恢复)');
      historyFailed = true;
      onChange();
      return;
    }
    final d = Duration(
      milliseconds:
          resyncBackoffMs <<
          (resyncTries < _resyncShiftCap ? resyncTries : _resyncShiftCap),
    );
    resyncTries++;
    _resyncTimer = Timer(d, () {
      if (_disposed || _sid == null) return;
      buffering = true; // 重试拉取期间事件先暂存,拉到后按 seq 门统一应用,不丢窗口内事件
      unawaited(sync());
    });
  }

  /// 历史载入失败后手动重试:清零退避计数,重新拉快照(期间事件照旧暂存)
  void retryHistory() {
    if (_sid == null || syncInFlight > 0) return;
    historyFailed = false;
    resyncTries = 0;
    buffering = true;
    onChange();
    unawaited(sync());
  }

  void drain() {
    buffering = false;
    final b = List<Map<String, dynamic>>.of(buf);
    buf.clear();
    for (final ev in b) {
      onEvent(ev); // 复用 seq 门:快照已含的旧事件在此被丢弃
    }
  }
}
