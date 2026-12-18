import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/load_gate.dart';

import 'support/fake_server.dart';

// 请求代际:交错的加载只让最新一次落状态;POST 结果 adopt 前先 invalidate,
// 作废在途的旧 GET。这里只验代际语义本身,接入效果在个页面测试里。
void main() {
  tearDown(resetTestEnv);
  group('LoadGate', () {
    test('begin 递增:只有最新代际 isCurrent', () {
      final g = LoadGate();
      final g1 = g.begin();
      expect(g.isCurrent(g1), isTrue);
      final g2 = g.begin();
      expect(g.isCurrent(g1), isFalse); // 旧代际被新加载作废
      expect(g.isCurrent(g2), isTrue);
    });

    test('invalidate 作废在途代际:晚到的旧响应被 isCurrent 判掉', () {
      final g = LoadGate();
      final g1 = g.begin();
      g.invalidate(); // 非加载路径拿到新状态(如 POST 结果 adopt)
      expect(g.isCurrent(g1), isFalse);
      final g2 = g.begin();
      expect(g.isCurrent(g2), isTrue); // invalidate 后的新加载照常工作
    });
  });

  group('LoadGateMap', () {
    test('按 key 分流:不同 key 的代际互不影响', () {
      final g = LoadGateMap();
      final a1 = g.begin('/a');
      final b1 = g.begin('/b');
      expect(g.isCurrent('/a', a1), isTrue);
      expect(g.isCurrent('/b', b1), isTrue);
      final a2 = g.begin('/a');
      expect(g.isCurrent('/a', a1), isFalse);
      expect(g.isCurrent('/a', a2), isTrue);
      expect(g.isCurrent('/b', b1), isTrue); // /a 的新加载不影响 /b
    });

    test('invalidate 只作废该 key 的在途代际', () {
      final g = LoadGateMap();
      final a1 = g.begin('/a');
      final b1 = g.begin('/b');
      g.invalidate('/a');
      expect(g.isCurrent('/a', a1), isFalse);
      expect(g.isCurrent('/b', b1), isTrue);
      expect(g.isCurrent('/a', g.begin('/a')), isTrue);
    });
  });
}
