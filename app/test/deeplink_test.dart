import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/deeplink.dart';

import 'support/fake_server.dart';

void main() {
  tearDown(resetTestEnv);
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

  group('SessionTarget.parse', () {
    test('完整参数解析(sid + cwd + path)', () {
      final t = SessionTarget.parse(
        'pibuddy://open?sid=s1&cwd=%2Fhome%2Fsean%2Fpibuddy&path=%2Ftmp%2Fs1.jsonl',
      );
      expect(t, isNotNull);
      expect(t!.sid, 's1');
      expect(t.cwd, '/home/sean/pibuddy');
      expect(t.path, '/tmp/s1.jsonl');
    });

    test('无 path 或空 path 视为 null', () {
      final t = SessionTarget.parse('pibuddy://open?sid=s2&cwd=%2Fwork&path=');
      expect(t, isNotNull);
      expect(t!.sid, 's2');
      expect(t.cwd, '/work');
      expect(t.path, isNull);
    });

    test('仅 path + cwd 也允许打开', () {
      final t = SessionTarget.parse(
        'pibuddy://open?cwd=%2Fwork&path=%2Fp.jsonl',
      );
      expect(t, isNotNull);
      expect(t!.sid, '');
      expect(t.path, '/p.jsonl');
    });

    test('非 open host 或缺关键字段返回 null', () {
      expect(SessionTarget.parse('pibuddy://run?sid=s1&cwd=/w'), isNull);
      expect(SessionTarget.parse('pibuddy://open?sid=s1'), isNull);
      expect(SessionTarget.parse('pibuddy://open?cwd=/w'), isNull);
      expect(
        SessionTarget.parse('https://example.com/open?sid=s1&cwd=/w'),
        isNull,
      );
    });
  });
}
