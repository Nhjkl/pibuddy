import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/sse_event.dart';

import 'support/fake_server.dart';

/// flutter_test 没有内置的 TypeError 匹配器(parse 宽容度约束依赖它)
Matcher get throwsTypeError => throwsA(isA<TypeError>());

void main() {
  tearDown(resetTestEnv);
  group('SseEvent.parse:类型与字段', () {
    test('_open → OpenEv(无 seq)', () {
      final e = SseEvent.parse({'t': '_open'});
      expect(e, isA<OpenEv>());
      expect(e.seq, isNull);
      expect(e.name, '_open');
    });

    test('hello → HelloEv:busy 严格 == true,queued/lastSeq 缺省 0', () {
      final e = SseEvent.parse({'t': 'hello', 'busy': true, 'seq': 2});
      expect(e, isA<HelloEv>());
      e as HelloEv;
      expect(e.busy, true);
      expect(e.queued, 0);
      expect(e.lastSeq, 0);
      final off = SseEvent.parse({
        't': 'hello',
        'busy': 1,
        'queued': 3,
        'lastSeq': 9,
      });
      off as HelloEv;
      expect(off.busy, false); // 非 true 即假(与原 ev['busy'] == true 一致)
      expect(off.queued, 3);
      expect(off.lastSeq, 9);
    });

    test('busy → BusyEv;model → ModelEv{id}(线上 name 客户端不消费)', () {
      expect(SseEvent.parse({'t': 'busy', 'v': true}), isA<BusyEv>());
      final m = SseEvent.parse({
        't': 'model',
        'id': 'a/b',
        'name': 'X',
        'seq': 4,
      });
      expect(m, isA<ModelEv>());
      expect((m as ModelEv).id, 'a/b');
      expect(m.name, 'model'); // 事件名 getter,非线上 name 字段
      expect(m.seq, 4);
    });

    test('thinking 三态:think_level 与 thinking{level} → ThinkLevelEv,thinking{text} → ThinkDeltaEv', () {
      final renamed = SseEvent.parse({
        't': 'think_level',
        'level': 'high',
        'levels': ['low', 'high'],
        'seq': 5,
      });
      expect(renamed, isA<ThinkLevelEv>()); // 新事件名直达等级
      expect((renamed as ThinkLevelEv).level, 'high');
      expect(renamed.levels, ['low', 'high']);
      final legacy = SseEvent.parse({
        't': 'thinking',
        'level': 'off',
        'levels': <String>[],
      });
      expect(legacy, isA<ThinkLevelEv>()); // 旧服务端仍发 thinking{level}
      expect((legacy as ThinkLevelEv).level, 'off');
      final delta = SseEvent.parse({'t': 'thinking', 'text': '想'});
      expect(delta, isA<ThinkDeltaEv>());
      expect((delta as ThinkDeltaEv).text, '想');
    });

    test('delta/tool_begin/tool_end:缺省字段兜底空串,id/text 缺失抛 TypeError', () {
      final d = SseEvent.parse({'t': 'delta', 'text': '答'});
      expect((d as DeltaEv).text, '答');
      final tb = SseEvent.parse({'t': 'tool_begin', 'id': 'c1'});
      tb as ToolBeginEv;
      expect(tb.id, 'c1');
      expect(tb.toolName, ''); // 线上 name 字段落 toolName(与事件名 getter 让位)
      expect(tb.title, '');
      expect(tb.preview, '');
      expect(
        () => SseEvent.parse({'t': 'tool_begin', 'name': 'bash'}),
        throwsTypeError,
      );
      final te = SseEvent.parse({'t': 'tool_end', 'id': 'c1'});
      expect((te as ToolEndEv).id, 'c1');
    });

    test('child 三种 → ChildEv:kind 对应,raw 原样透传', () {
      for (final t in ['child_begin', 'child_update', 'child_end']) {
        final raw = {'t': t, 'runId': 'r1', 'seq': 6};
        final e = SseEvent.parse(raw);
        expect(e, isA<ChildEv>());
        final c = e as ChildEv;
        expect(
          c.kind,
          ChildKind.values.firstWhere((k) => 'child_${k.name}' == t),
        );
        expect(c.raw, same(raw));
        expect(c.seq, 6);
      }
    });

    test('assistant:message 必需(缺了抛),usage 可缺;toolResult 同理', () {
      final a = SseEvent.parse({
        't': 'assistant',
        'message': {'role': 'assistant', 'text': '完'},
        'usage': {'input': 1},
        'seq': 7,
      });
      expect(a, isA<AssistantEv>());
      expect((a as AssistantEv).message['text'], '完');
      expect(a.usage, {'input': 1});
      expect(
        SseEvent.parse({'t': 'assistant', 'message': <String, dynamic>{}}),
        isA<AssistantEv>(),
      );
      expect(() => SseEvent.parse({'t': 'assistant'}), throwsTypeError);
      final tr = SseEvent.parse({
        't': 'toolResult',
        'message': {'role': 'toolResult'},
      });
      expect((tr as ToolResultEv).message['role'], 'toolResult');
    });

    test('queue/user:queue 缺 n 兜底 0,user message 原样', () {
      final q = SseEvent.parse({'t': 'queue', 'n': 2, 's': 1});
      expect((q as QueueEv).n, 2);
      expect(q.s, 1);
      expect((SseEvent.parse({'t': 'queue'}) as QueueEv).n, 0);
      final sentinel = Object();
      expect(
        (SseEvent.parse({'t': 'user', 'message': sentinel}) as UserEv).message,
        same(sentinel),
      );
    });

    test('ui_request/ui_hold/ui_resolve:req/id 原样透传,auto 严格 == true', () {
      final req = {'id': 'k1'};
      expect(
        (SseEvent.parse({'t': 'ui_request', 'req': req}) as UiRequestEv).req,
        same(req),
      );
      expect(
        (SseEvent.parse({'t': 'ui_hold', 'id': 'k1'}) as UiHoldEv).id,
        'k1',
      );
      final ur = SseEvent.parse({'t': 'ui_resolve', 'id': 'k1', 'value': 'x'});
      ur as UiResolveEv;
      expect(ur.id, 'k1');
      expect(ur.auto, false);
      expect(ur.raw['value'], 'x');
      expect(
        (SseEvent.parse({
          't': 'ui_resolve',
          'id': 'k1',
          'auto': true,
        }) as UiResolveEv).auto,
        true,
      );
    });

    test('done → DoneEv;error → ErrorEv(message 原样)', () {
      expect(SseEvent.parse({'t': 'done'}), isA<DoneEv>());
      final er = SseEvent.parse({'t': 'error', 'message': '炸了'});
      expect((er as ErrorEv).message, '炸了');
    });

    test('未知类型 → UnknownEv 永不抛,raw/name 保真', () {
      final e = SseEvent.parse({'t': 'wat', 'x': 1, 'seq': 8});
      expect(e, isA<UnknownEv>());
      expect(e.name, 'wat');
      expect((e as UnknownEv).raw['x'], 1);
      expect(e.seq, 8);
      expect(
        SseEvent.parse({'t': 'ui_notify', 'message': 'm'}),
        isA<UnknownEv>(),
      );
    });

    test('坏形状:model 缺 id 抛 TypeError;hello queued 非数字抛 TypeError', () {
      expect(() => SseEvent.parse({'t': 'model'}), throwsTypeError);
      expect(
        () => SseEvent.parse({'t': 'hello', 'queued': 'many'}),
        throwsTypeError,
      );
    });

    test('seq 透传:各事件带 seq 原样可达', () {
      for (final ev in [
        {'t': 'hello', 'seq': 3},
        {'t': 'busy', 'seq': 4},
        {'t': 'think_level', 'level': 'high', 'seq': 5},
        {'t': 'delta', 'text': 'x', 'seq': 6},
        {'t': 'tool_end', 'id': 'c', 'seq': 7},
        {'t': 'queue', 'seq': 8},
        {'t': 'done', 'seq': 9},
        {'t': 'wat', 'seq': 10},
      ]) {
        expect(SseEvent.parse(ev).seq, ev['seq'], reason: ev['t'] as String);
      }
    });
  });
}
