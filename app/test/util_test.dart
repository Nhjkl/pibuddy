import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/util.dart';

void main() {
  test('isNewer semver 比较', () {
    expect(isNewer('0.19.0', '0.18.0'), true);
    expect(isNewer('1.2.10', '1.2.9'), true); // 非 字符串比较
    expect(isNewer('0.18.0', '0.19.0'), false);
    expect(isNewer('0.18.0', '0.18.0'), false); // 相等不算新
    expect(isNewer('1.0.0', '1.0'), false); // 缺位补 0:1.0 = 1.0.0
    expect(isNewer('1.0.1', '1.0.0'), true); // 旧默认版本可收到修复包
  });

  test('joinDir 目录树进子目录', () {
    expect(joinDir('/', 'a'), '/a');
    expect(joinDir('/home', 'a'), '/home/a');
    expect(joinDir('/home/', 'a'), '/home/a');
    expect(joinDir('', 'a'), '/a');
  });
}
