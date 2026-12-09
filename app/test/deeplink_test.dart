import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/deeplink.dart';

void main() {
  group('Dispatch.parse', () {
    test('基础链接:仅 text', () {
      final d = Dispatch.parse('pibuddy://run?text=hello');
      expect(d?.text, 'hello');
      expect(d?.cwd, isNull);
    });
    test('带 cwd 与 URL 编码(中文/空格/路径)', () {
      final d = Dispatch.parse(
        'pibuddy://run?text=%E8%B7%91%E4%B8%80%E4%B8%8B%20%E6%B5%8B%E8%AF%95'
        '&cwd=%2Fhome%2Fsean%2Fpibuddy',
      );
      expect(d?.text, '跑一下 测试');
      expect(d?.cwd, '/home/sean/pibuddy');
    });
    test('分享/选中文字(share: 前缀)', () {
      final d = Dispatch.parse('share:帮我看看这个报错\nError: x');
      expect(d?.text, '帮我看看这个报错\nError: x');
      expect(d?.cwd, isNull);
    });
    test('无法派发的输入返回 null', () {
      expect(Dispatch.parse('pibuddy://run'), isNull);
      expect(Dispatch.parse('pibuddy://run?cwd=/x'), isNull);
      expect(Dispatch.parse('share:   '), isNull);
      expect(Dispatch.parse('https://example.com/?text=x'), isNull);
      expect(Dispatch.parse(''), isNull);
    });
    test('正文首尾空白裁掉;cwd 空串视为未带', () {
      final d = Dispatch.parse('pibuddy://run?text=%20hi%20&cwd=');
      expect(d?.text, 'hi');
      expect(d?.cwd, isNull);
    });
  });
}
