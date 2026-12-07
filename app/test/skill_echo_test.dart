import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/api.dart';
import 'package:pibuddy_app/chat_controller.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widgets/bubbles.dart';
import 'package:shared_preferences/shared_preferences.dart';

// 发出带 skill 的消息:气泡先落原文 `/skill:name 参数`,服务端回显 SDK 落盘的
// 展开文本(`<skill …>…</skill>`)后,原气泡原地换成展开文本 → 发出即见 skill 折叠,
// 不必等重载;编辑重发把展开块还原成 tag + 参数。

Future<void> _json(HttpRequest req, Object body) async {
  req.response.headers.contentType = ContentType.json;
  req.response.write(jsonEncode(body));
  await req.response.close();
}

/// 与 SDK _expandSkillCommand 同格式
const _expanded =
    '<skill name="toktok-api" location="/a/SKILL.md">\nReferences are relative to /a.\n\n# toktok-api\n接口文档查询助手\n</skill>\n\n查接口 /chat/list';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  SharedPreferences.setMockInitialValues({});

  group('skill 回显对齐(真 socket stub)', () {
    late ChatController c;
    var stubQueued = false; // 服务端答复 queued:忙时排队

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      stubQueued = false;
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(server.close);
      server.listen((req) async {
        final path = req.uri.path;
        if (req.method == 'POST' && path == '/api/sessions/s1/message') {
          await utf8.decoder.bind(req).join();
          await _json(req, {'queued': stubQueued});
        } else if (path == '/api/sessions/s1/events') {
          req.response.statusCode = 401;
          await req.response.close(); // SSE 立即断,同 first_send_test
        } else if (req.method == 'GET' && path == '/api/skills') {
          await _json(req, {
            'skills': [
              {
                'name': 'toktok-api',
                'description': '接口文档查询助手',
                'source': 'global',
                'path': '/a',
                'disableModelInvocation': false,
              },
            ],
          });
        } else {
          await _json(req, <String, dynamic>{});
        }
      });
      c = ChatController();
      addTearDown(c.dispose);
      c.settings.serverUrl = 'http://127.0.0.1:${server.port}';
      c.settings.token = 't';
      c.api = Api(c.settings);
    });

    Future<void> sendWithSkill(String args) async {
      await c.ensureSkills();
      c.sessionId = 's1';
      c.connected = true; // 视为 SSE 在线:send 不再去订阅(stub 的 /events 直接 401)
      c.selectSkill(c.skills.firstWhere((s) => s.name == 'toktok-api'));
      c.input.text = args;
      expect(await c.send(), isTrue);
    }

    test('回显展开文本:原气泡原地换成 <skill> 块,不新增气泡', () async {
      await sendWithSkill('查接口 /chat/list');
      final u = c.items.whereType<UserMsg>().single;
      expect(u.text, '/skill:toktok-api 查接口 /chat/list');
      expect(u.echoed, isFalse);

      c.onEvent({
        't': 'user',
        'seq': 1,
        'message': {'role': 'user', 'text': _expanded, 'ts': 123},
      });
      expect(c.items.whereType<UserMsg>().single, same(u));
      expect(u.text, _expanded);
      expect(u.echoed, isTrue);
      expect(u.ts, 123); // 以服务端落盘时间为准,同重载后
    });

    test('对不上的回显(另一端发的消息)不动已有气泡,也不新增', () async {
      await sendWithSkill('查接口 /chat/list');
      final u = c.items.whereType<UserMsg>().single;
      c.onEvent({
        't': 'user',
        'seq': 1,
        'message': {'role': 'user', 'text': '另一端发的消息', 'ts': 5},
      });
      expect(c.items.whereType<UserMsg>(), hasLength(1));
      expect(u.text, '/skill:toktok-api 查接口 /chat/list');
      expect(u.echoed, isFalse);
    });

    test('排队消息出队转正后,回显同样对齐', () async {
      c.sessionId = 's1';
      c.busy = true;
      stubQueued = true;
      await sendWithSkill('第二个问题');
      expect(c.pendingQ, ['/skill:toktok-api 第二个问题']);
      expect(c.items.whereType<UserMsg>(), isEmpty);

      c.onEvent({'t': 'queue', 'n': 0, 'seq': 1}); // 轮到它开跑:原文落进气泡
      final u = c.items.whereType<UserMsg>().single;
      expect(u.text, '/skill:toktok-api 第二个问题');

      const exp =
          '<skill name="toktok-api" location="/a/SKILL.md">\nReferences are relative to /a.\n\n# toktok-api\n接口文档查询助手\n</skill>\n\n第二个问题';
      c.onEvent({
        't': 'user',
        'seq': 2,
        'message': {'role': 'user', 'text': exp, 'ts': 9},
      });
      expect(c.items.whereType<UserMsg>().single, same(u));
      expect(u.text, exp);
      expect(u.echoed, isTrue);
    });

    test('多条排队(中止重排):各自回显各自对齐,按 (skill, 参数) 匹配不按位置', () async {
      c.sessionId = 's1';
      final a = UserMsg('/skill:toktok-api 问题A', ts: 1);
      final b = UserMsg('/skill:toktok-api 问题B', ts: 2);
      final plain = UserMsg('普通问题', ts: 3);
      c.items.addAll([a, b, plain]);
      String exp(String args) =>
          '<skill name="toktok-api" location="/a/SKILL.md">\n正文\n</skill>\n\n$args';

      // 插话先回显(次序与气泡次序不同)
      c.onEvent({'t': 'user', 'seq': 1, 'message': {'role': 'user', 'text': '普通问题', 'ts': 10}});
      c.onEvent({'t': 'user', 'seq': 2, 'message': {'role': 'user', 'text': exp('问题B'), 'ts': 11}});
      c.onEvent({'t': 'user', 'seq': 3, 'message': {'role': 'user', 'text': exp('问题A'), 'ts': 12}});
      expect(plain.echoed, isTrue);
      expect(b.text, exp('问题B'));
      expect(a.text, exp('问题A'));
      expect(c.items.whereType<UserMsg>(), hasLength(3));
    });

    test('编辑重发:展开后的 skill 块还原成 tag + 参数,不把 SKILL.md 整块塞进输入框', () async {
      await c.ensureSkills();
      c.restoreToInput(_expanded);
      expect(c.selectedSkill?.name, 'toktok-api');
      expect(c.input.text, '查接口 /chat/list');

      // 不在列表里的 skill 名也能还原成 tag
      c.input.clear();
      c.selectedSkill = null;
      c.restoreToInput('<skill name="nope" location="/x">\n正文\n</skill>');
      expect(c.selectedSkill?.name, 'nope');
      expect(c.input.text, isEmpty);
    });
  });

  testWidgets('气泡:回显前显示原文,回显后立即出现 skill 折叠(无需重载)', (tester) async {
    final c = ChatController();
    addTearDown(c.dispose);
    c.items.add(UserMsg('/skill:toktok-api 查接口 /chat/list'));
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: TranscriptView(c))));
    await tester.pump();
    expect(find.textContaining('技能 · toktok-api'), findsNothing);
    expect(find.textContaining('/skill:toktok-api'), findsOneWidget);

    c.onEvent({
      't': 'user',
      'message': {'role': 'user', 'text': _expanded, 'ts': 1},
    });
    // 通知经 microtask 合并后 setState:两帧后才落地
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('技能 · toktok-api'), findsOneWidget);
    expect(find.textContaining('/skill:toktok-api'), findsNothing);
    expect(find.textContaining('查接口 /chat/list'), findsOneWidget);
    // 注入全文不直接铺开
    expect(find.textContaining('接口文档查询助手'), findsNothing);
  });
}
