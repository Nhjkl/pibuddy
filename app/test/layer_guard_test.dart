import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/util.dart';

import 'support/fake_server.dart';

void main() {
  tearDown(resetTestEnv);
  test('LayerGuard 防重入:同 key 已开时 begin=false,end 后可再进', () {
    expect(LayerGuard.begin('k'), isTrue);
    expect(LayerGuard.begin('k'), isFalse); // 连点被忽略
    LayerGuard.end('k');
    expect(LayerGuard.begin('k'), isTrue); // 关闭后可再次打开
    LayerGuard.end('k');
  });

  test('LayerGuard 不同 key 互不影响', () {
    expect(LayerGuard.begin('a'), isTrue);
    expect(LayerGuard.begin('b'), isTrue);
    LayerGuard.end('a');
    LayerGuard.end('b');
  });
}
