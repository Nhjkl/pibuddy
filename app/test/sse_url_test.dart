import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/sse/sse_url.dart';

import 'support/fake_server.dart';

void main() {
  tearDown(resetTestEnv);
  test('无 query 的 url:token 并入 query', () {
    final u = sseUri('http://127.0.0.1:8788/api/events', 'tk');
    expect(u.queryParameters['token'], 'tk');
    expect(u.host, '127.0.0.1');
    expect(u.path, '/api/events');
  });

  test('已带 query 的 url:其它参数保留,旧 token 被覆盖且不重复', () {
    final u = sseUri('http://h/api/events?a=b&session=1&token=old', 'tk');
    expect(u.queryParameters['a'], 'b');
    expect(u.queryParameters['session'], '1');
    expect(u.queryParameters['token'], 'tk');
    expect('token='.allMatches(u.toString()).length, 1);
  });

  test('含 & = 空格 / 中文 的 token:编码后服务端能原样取回', () {
    const token = 'a&b=c d中文';
    final wire = sseUri('http://h/api/events', token).toString();
    expect(wire.contains('&'), isFalse); // & 只能作为参数分隔符,值内已转义
    expect(Uri.parse(wire).queryParameters['token'], token);
  });
}
