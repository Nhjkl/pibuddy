import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/util.dart';

import 'support/fake_server.dart';

void main() {
  tearDown(resetTestEnv);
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

  group('clip 显示用按字素簇截断', () {
    test('emoji(代理对)不被切开', () {
      final r = clip('👍' * 30, 10);
      // 往返相等 = 与 String.fromCharCodes 重拼一致,无孤立代理项
      expect(r, '👍' * 10 + '…');
      expect(r.runes.length, 11); // 10 个 emoji + 省略号(码元是 21 个)
    });

    test('ZWJ 序列(🧑‍💻)不被切开', () {
      expect(clip('🧑‍💻' * 5, 3), '🧑‍💻' * 3 + '…');
    });

    test('长度不足原样', () {
      expect(clip('ab', 10), 'ab');
      expect(clip('', 5), '');
    });

    test('恰好 n 个不补省略号', () {
      expect(clip('👍' * 10, 10), '👍' * 10);
      expect(clip('abc', 3), 'abc');
    });

    test('CJK 混排', () {
      expect(clip('你好世界hello', 3), '你好世…');
      expect(clip('中a英b', 4), '中a英b');
    });

    test('n<=0 返回空', () {
      expect(clip('abc', 0), '');
      expect(clip('abc', -1), '');
    });
  });

  group('stripUploadPrefix 上传落地名剥前缀', () {
    test('14 位 id 前缀剥掉', () {
      expect(stripUploadPrefix('a1b2c3d4e5f6g7-x.txt'), 'x.txt');
    });

    test('不匹配原样返回', () {
      expect(stripUploadPrefix('nohyphen.txt'), 'nohyphen.txt');
      expect(
        stripUploadPrefix('a1b2c3d4e5f6g7h-x'),
        'a1b2c3d4e5f6g7h-x',
      ); // 15 位不算 id
      expect(stripUploadPrefix('a1b2c3d4e5f6g7-'), 'a1b2c3d4e5f6g7-'); // 原名空
      expect(stripUploadPrefix(''), '');
    });
  });
}
