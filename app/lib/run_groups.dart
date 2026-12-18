// 运行分组与等待判定:折叠条(transcript_view.dart 的 _blocks())与「本轮过程」
// 抽屉(run_sheet.dart)共用的纯函数,唯一依赖 models.dart,不 import Flutter。
// 切分规则只有一份:_blocks() 的主循环为渲染须交错日期/错误/用户块而无法直接调用
// runTurnsOf,分组判定一律取本模块的函数,两处须同步核对
import 'models.dart';

/// [u] 是否挂进当前轮作轮内插话(而非开新轮):详细模式下前面已有轮次的插话才算;
/// run 为空(空闲时降级为普通发送)或简洁模式维持右侧气泡、自成一组。
/// [haveTurns] = 当前轮已收集到非空轮次。_blocks() 主循环与 [runTurnsOf] 共用,
/// 保证插话判定只有一份
bool isSteerIntoRun(
  UserMsg u, {
  required bool compact,
  required bool haveTurns,
}) => !compact && u.steered && haveTurns;

/// 某条用户消息锚定的整轮 run:turns = 它到下一条开新轮的用户消息之间的全部
/// 轮次;steers = 轮内插话 (插入位置, 消息),插入位置 = 当时已收集的轮数
/// (== turns.length 表示尚无后续轮,渲染在时间轴末尾)。与 transcript_view.dart
/// 的 _blocks() 分组同规则。[compact] 时插话自成一组:steered 用户消息直接截断
/// 本 run,与 _blocks() 简洁模式维持右侧气泡一致。
/// 抽屉每帧现算:开着的抽屉能看到新落盘的轮次
({List<AssistantMsg> turns, List<(int, UserMsg)> steers}) runTurnsOf(
  List<ChatItem> items,
  UserMsg user, {
  bool compact = false,
}) {
  final turns = <AssistantMsg>[];
  final steers = <(int, UserMsg)>[];
  var inRun = false;
  for (final it in items) {
    if (!inRun) {
      if (identical(it, user)) inRun = true;
      continue;
    }
    if (it is AssistantMsg) {
      turns.add(it);
    } else if (it is UserMsg) {
      // 已有轮次时的插话归本轮继续扫;真下一轮/普通消息:run 到此为止
      if (isSteerIntoRun(it, compact: compact, haveTurns: turns.isNotEmpty)) {
        steers.add((turns.length, it));
      } else {
        break;
      }
    }
  }
  return (turns: turns, steers: steers);
}

/// 转录里末条开新轮的用户消息(轮内插话不算):折叠条/抽屉的 live 与「当前任务」
/// 归属按它判定。须与 [runTurnsOf] 的切分严格镜像:seenTurns 对应「已扫到非空
/// 轮次」,插话且已有轮次时不开新轮也不归零——否则 run 已空的空闲降级插话会被
/// 误判成轮内插话,live/waiting 归属错位。[compact] 同 [runTurnsOf]:简洁模式
/// 插话一律开新轮
UserMsg? lastRunUser(List<ChatItem> items, {bool compact = false}) {
  UserMsg? last;
  var seenTurns = 0;
  for (final it in items) {
    if (it is AssistantMsg) {
      seenTurns++;
    } else if (it is UserMsg && !(it.steered && seenTurns > 0 && !compact)) {
      last = it;
      seenTurns = 0;
    }
  }
  return last;
}

/// [user] 是否是转录里末条开新轮的用户消息(轮内插话不算,规则同 [lastRunUser])
bool isLastRunUser(
  List<ChatItem> items,
  UserMsg user, {
  bool compact = false,
}) => identical(lastRunUser(items, compact: compact), user);

/// 等接口判定(折叠条/抽屉唯一公式),三要素缺一不可:当前任务在跑([live])、
/// 没有任何工具在执行、且没有进行中的轮(还没有轮,或末轮已结束)。
/// message_end 之后到下一段思考之前,模型在等 API:☁ 呼吸、请求数 +1
bool isRunWaiting({required bool live, required List<AssistantMsg> turns}) =>
    live &&
    !turns.any((a) => a.tools.any((t) => t.running)) &&
    (turns.isEmpty || !turns.last.streaming);
