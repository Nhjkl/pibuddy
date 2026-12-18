import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';

import 'support/fake_server.dart';

/// 长历史性能基准(回归护栏,预算宽松防机器差异误报):
/// 2000 条消息(1000 轮)下 TranscriptView 首帧与流式增量的重建成本。
/// 块推导 _blocks() 应保持 O(N) 轻对象 + ListView 懒物化视口;
/// 若未来退化(每条通知深拷贝文本/物化整表),这里会先爆。
void main() {
  tearDown(resetTestEnv);
  testWidgets('perf: 2000 条历史首帧与流式增量重建预算', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    final now = DateTime.now().millisecondsSinceEpoch;
    for (var i = 0; i < 1000; i++) {
      c.items.add(UserMsg('问题 $i ${'背景' * 30}', ts: now));
      c.items.add(
        AssistantMsg()
          ..text = '回答 $i ${'内容' * 200}'
          ..thinking = '思' * 120
          ..tools.add(
            ToolItem(id: 't$i', title: 'ls -la', name: 'bash')
              ..result = 'out ' * 80,
          ),
      );
    }
    final sw = Stopwatch()..start();
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TranscriptView(c))),
    );
    await tester.pump();
    sw.stop();
    final firstMs = sw.elapsedMilliseconds;

    // 流式增量:末条助手文本增长 + refresh(),30 次重建取均值;跑 3 轮取最小:
    // 全量测试并行跑时 CPU 被别的用例挤占,单轮均值曾 7.9ms 误报(发版质量门被卡)。
    // 回归是数量级的(每条通知深拷贝整表),取最小值照样能抓到。
    final last = c.items.last as AssistantMsg;
    var avgDelta = double.infinity;
    for (var round = 0; round < 3; round++) {
      var total = 0;
      for (var i = 0; i < 30; i++) {
        last.text = '${last.text}增';
        final s2 = Stopwatch()..start();
        c.refresh();
        await tester.pump();
        s2.stop();
        total += s2.elapsedMilliseconds;
      }
      final avg = total / 30;
      if (avg < avgDelta) avgDelta = avg;
    }

    // ignore: avoid_print
    print('PERF firstMs=$firstMs avgDeltaMs=${avgDelta.toStringAsFixed(2)}');
    expect(firstMs, lessThan(2000), reason: '2000 条历史首帧 ${firstMs}ms 超预算');
    expect(
      avgDelta,
      lessThan(10),
      reason: '流式增量重建均值 ${avgDelta}ms 超预算(2000 条历史)',
    );
  });
}
