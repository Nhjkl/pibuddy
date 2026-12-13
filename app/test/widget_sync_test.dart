import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/models.dart';
import 'package:pibuddy_app/widget_sync.dart';

void main() {
  group('workspaceLabel', () {
    test('取路径末段名并裁掉尾部斜杠', () {
      expect(workspaceLabel('/home/sean/.local/learn/pibuddy'), 'pibuddy');
      expect(workspaceLabel('/home/sean/proj///'), 'proj');
      expect(workspaceLabel(''), '工作区');
      expect(workspaceLabel('/'), '工作区');
    });
  });

  group('buildWidgetSnapshot', () {
    test('未配置优先返回 unconfigured', () {
      final snap = buildWidgetSnapshot(
        configured: false,
        connected: false,
        gConnected: false,
        busy: true,
        cwd: '/home/sean/pibuddy',
        sessionId: 's1',
        sessionName: '测试会话',
        sessionPath: '/p.jsonl',
        pendingReq: UiRequest(
          id: 'r1',
          title: '要继续吗',
          options: ['继续', '取消'],
        ),
        bgAsks: const {'s2': '后台问'},
        bgAskMeta: const {},
        unreadCount: 2,
        nowMs: 1000,
      );
      expect(snap.status, 'unconfigured');
      expect(snap.ask, isNull);
      expect(snap.runningCount, 0);
    });

    test('当前会话决策卡优先级最高,携带完整选项与推荐索引', () {
      final snap = buildWidgetSnapshot(
        configured: true,
        connected: true,
        gConnected: true,
        busy: true,
        cwd: '/home/sean/pibuddy',
        sessionId: 's1',
        sessionName: '原子组件开发',
        sessionPath: '/tmp/s1.jsonl',
        pendingReq: UiRequest(
          id: 'req-1',
          title: '采用哪个布局方案？',
          options: ['方案 A', '方案 B', '方案 C'],
          recommended: 1,
          deadline: 99999,
        ),
        bgAsks: const {'s2': '另一个会话提问'},
        bgAskMeta: const {
          's2': {'cwd': '/home/sean/other', 'path': '/tmp/s2.jsonl', 'reqId': 'req-2'},
        },
        unreadCount: 1,
        nowMs: 2000,
      );
      expect(snap.status, 'ask');
      expect(snap.askCount, 2);
      expect(snap.ask, isNotNull);
      expect(snap.ask!.sid, 's1');
      expect(snap.ask!.reqId, 'req-1');
      expect(snap.ask!.options, ['方案 A', '方案 B', '方案 C']);
      expect(snap.ask!.recommended, 1);
      expect(snap.ask!.deadline, 99999);
      expect(snap.sessionPath, '/tmp/s1.jsonl');
    });

    test('当前无决策卡时,展示后台会话的待决策卡并指向目标工作区', () {
      final snap = buildWidgetSnapshot(
        configured: true,
        connected: true,
        gConnected: true,
        busy: true,
        cwd: '/home/sean/pibuddy',
        sessionId: 's1',
        sessionName: '当前会话',
        sessionPath: '/tmp/s1.jsonl',
        pendingReq: null,
        bgAsks: const {'s2': '是否覆盖旧配置？'},
        bgAskMeta: const {
          's2': {'cwd': '/home/sean/other-repo', 'path': '/tmp/s2.jsonl', 'reqId': 'req-bg'},
        },
        unreadCount: 0,
        nowMs: 3000,
      );
      expect(snap.status, 'ask');
      expect(snap.askCount, 1);
      expect(snap.cwd, '/home/sean/other-repo');
      expect(snap.workspaceName, 'other-repo');
      expect(snap.sessionId, 's2');
      expect(snap.ask!.reqId, 'req-bg');
      expect(snap.ask!.title, '是否覆盖旧配置？');
      expect(snap.ask!.options, isEmpty);
    });

    test('后台决策卡携带 bgAskDetails 时直接填充选项、推荐项与倒计时', () {
      final snap = buildWidgetSnapshot(
        configured: true,
        connected: true,
        gConnected: true,
        busy: false,
        cwd: '/home/sean/pibuddy',
        sessionId: 's1',
        sessionName: '当前会话',
        sessionPath: '/tmp/s1.jsonl',
        pendingReq: null,
        bgAsks: const {'s2': '是否立即发版？'},
        bgAskMeta: const {
          's2': {'cwd': '/home/sean/other-repo', 'path': '/tmp/s2.jsonl', 'reqId': 'req-bg2'},
        },
        bgAskDetails: {
          's2': UiRequest(
            id: 'req-bg2',
            title: '是否立即发版？',
            message: '会自动打 arm64 APK',
            options: ['立即发版', '先只打包'],
            recommended: 1,
            deadline: 55555,
          ),
        },
        unreadCount: 0,
        nowMs: 3000,
      );
      expect(snap.status, 'ask');
      expect(snap.ask!.options, ['立即发版', '先只打包']);
      expect(snap.ask!.recommended, 1);
      expect(snap.ask!.hint, '会自动打 arm64 APK');
      expect(snap.ask!.deadline, 55555);
    });

    test('无决策卡时按 running → idle → offline 依次回落', () {
      final running = buildWidgetSnapshot(
        configured: true,
        connected: true,
        gConnected: true,
        busy: true,
        cwd: '/home/sean/pibuddy',
        sessionId: 's1',
        sessionName: '编译中',
        sessionPath: '/tmp/s1.jsonl',
        pendingReq: null,
        bgAsks: const {},
        bgAskMeta: const {},
        unreadCount: 3,
        nowMs: 4000,
      );
      expect(running.status, 'running');
      expect(running.runningCount, 1);
      expect(running.unreadCount, 3);

      final idle = buildWidgetSnapshot(
        configured: true,
        connected: false,
        gConnected: true,
        busy: false,
        cwd: '/home/sean/pibuddy',
        sessionId: 's1',
        sessionName: '空闲会话',
        sessionPath: '/tmp/s1.jsonl',
        pendingReq: null,
        bgAsks: const {},
        bgAskMeta: const {},
        unreadCount: 0,
        nowMs: 5000,
      );
      expect(idle.status, 'idle');

      final offline = buildWidgetSnapshot(
        configured: true,
        connected: false,
        gConnected: false,
        busy: false,
        cwd: '/home/sean/pibuddy',
        sessionId: 's1',
        sessionName: '',
        sessionPath: null,
        pendingReq: null,
        bgAsks: const {},
        bgAskMeta: const {},
        unreadCount: 0,
        nowMs: 6000,
      );
      expect(offline.status, 'offline');
    });

    test('contentSignature 忽略 updatedAt 变化以去重流式高频通知', () {
      final a = buildWidgetSnapshot(
        configured: true,
        connected: true,
        gConnected: true,
        busy: true,
        cwd: '/home/sean/pibuddy',
        sessionId: 's1',
        sessionName: '流式输出',
        sessionPath: null,
        pendingReq: null,
        bgAsks: const {},
        bgAskMeta: const {},
        unreadCount: 0,
        nowMs: 1000,
      );
      final b = buildWidgetSnapshot(
        configured: true,
        connected: true,
        gConnected: true,
        busy: true,
        cwd: '/home/sean/pibuddy',
        sessionId: 's1',
        sessionName: '流式输出',
        sessionPath: null,
        pendingReq: null,
        bgAsks: const {},
        bgAskMeta: const {},
        unreadCount: 0,
        nowMs: 999999,
      );
      expect(a.contentSignature(), b.contentSignature());
    });

    test('未命名会话用 fallbackTitle 兜底,并携带决策卡 hint', () {
      final snap = buildWidgetSnapshot(
        configured: true,
        connected: true,
        gConnected: true,
        busy: true,
        cwd: '/home/sean/pibuddy',
        sessionId: 's1',
        sessionName: '',
        sessionPath: '/tmp/s1.jsonl',
        fallbackTitle: '优化小组件 UI/UX',
        pendingReq: UiRequest(
          id: 'r1',
          title: '是否直接发布？',
          message: '所有测试已绿，可一键发版',
          options: ['发布', '稍后'],
        ),
        bgAsks: const {},
        bgAskMeta: const {},
        unreadCount: 0,
        nowMs: 7000,
      );
      expect(snap.sessionName, '优化小组件 UI/UX');
      expect(snap.ask?.hint, '所有测试已绿，可一键发版');
    });
  });

  group('summarizeUserPrompt', () {
    test('取最后一条用户消息,剥离附件路径并截断超长文本', () {
      final items = <ChatItem>[
        UserMsg('第一条消息'),
        UserMsg('[附件] /tmp/a.png\n  帮我看看   这个界面哪里别扭  '),
      ];
      expect(summarizeUserPrompt(items), '帮我看看 这个界面哪里别扭');

      final longMsg = List.filled(50, '字').join();
      expect(summarizeUserPrompt([UserMsg(longMsg)]).length, 41);
      expect(summarizeUserPrompt([UserMsg(longMsg)]).endsWith('…'), isTrue);
    });
  });

  group('WidgetSnapshot.runningSessions', () {
    test('序列化包含全部运行会话,列表变化时 contentSignature 改变', () {
      final a = WidgetSnapshot(
        status: 'running',
        cwd: '/w/a',
        workspaceName: 'a',
        sessionId: 's1',
        sessionName: '会话一',
        sessionPath: '/p/1.jsonl',
        runningCount: 2,
        runningSessions: const [
          WidgetSession(id: 's1', name: '会话一', cwd: '/w/a', path: '/p/1.jsonl'),
          WidgetSession(id: 's2', name: '会话二', cwd: '/w/b', path: '/p/2.jsonl'),
        ],
        unreadCount: 0,
        askCount: 0,
        updatedAt: 1000,
      );
      final b = WidgetSnapshot(
        status: 'running',
        cwd: '/w/a',
        workspaceName: 'a',
        sessionId: 's1',
        sessionName: '会话一',
        sessionPath: '/p/1.jsonl',
        runningCount: 3,
        runningSessions: const [
          WidgetSession(id: 's1', name: '会话一', cwd: '/w/a', path: '/p/1.jsonl'),
          WidgetSession(id: 's2', name: '会话二', cwd: '/w/b', path: '/p/2.jsonl'),
          WidgetSession(id: 's3', name: '会话三', cwd: '/w/c', path: '/p/3.jsonl'),
        ],
        unreadCount: 0,
        askCount: 0,
        updatedAt: 1000,
      );
      expect((a.toJson()['runningSessions'] as List).length, 2);
      expect(a.contentSignature(), isNot(b.contentSignature()));
    });

    test('运行中与空闲态都携带 lastUser 供桌面卡片主/副标题展示', () {
      WidgetSnapshot build(String lastUserPrompt, {bool busy = true}) =>
          buildWidgetSnapshot(
            configured: true,
            connected: true,
            gConnected: false,
            busy: busy,
            cwd: '/w/a',
            sessionId: 's1',
            sessionName: '优化小组件 UI/UX',
            sessionPath: '/p/1.jsonl',
            lastUserPrompt: lastUserPrompt,
            pendingReq: null,
            bgAsks: const {},
            bgAskMeta: const {},
            unreadCount: 0,
            nowMs: 1000,
          );

      final withPrompt = build('看一下还有什么优化点');
      expect(withPrompt.lastUser, '看一下还有什么优化点');
      expect(withPrompt.toJson()['lastUser'], '看一下还有什么优化点');
      final row = withPrompt.runningSessions.single.toJson();
      expect(row['name'], '优化小组件 UI/UX');
      expect(row['lastUser'], '看一下还有什么优化点');

      // 空闲态同样携带顶层 lastUser,单会话卡片副标题可显示最后一句指令
      final idleWithPrompt = build('看一下还有什么优化点', busy: false);
      expect(idleWithPrompt.status, 'idle');
      expect(idleWithPrompt.lastUser, '看一下还有什么优化点');
      expect(idleWithPrompt.toJson()['lastUser'], '看一下还有什么优化点');

      // 没有用户消息(刚建尚未发首条)时不出 lastUser 键
      final withoutPrompt = build('');
      expect(withoutPrompt.toJson(), isNot(contains('lastUser')));
      expect(
        withoutPrompt.runningSessions.single.toJson(),
        isNot(contains('lastUser')),
      );
      expect(
        withoutPrompt.contentSignature(),
        isNot(withPrompt.contentSignature()),
      );
    });
  });

  group('summarizeAssistantAnswer', () {
    test('跳过仍在流式的回复,清洗 Markdown 为单行并截断超长文本', () {
      final done = AssistantMsg()
        ..streaming = false
        ..text = '## 结果\n- 已修复 **冷启动闪烁**，详见 `tokens.dart` 和 [文档](https://x.y)\n```dart\nfinal a = 1;\n```';
      final live = AssistantMsg()
        ..streaming = true
        ..text = '流式输出中的半句话';
      expect(
        summarizeAssistantAnswer([done, live]),
        '结果 已修复 冷启动闪烁，详见 tokens.dart 和 文档 [代码]',
      );

      final longReply = AssistantMsg()
        ..streaming = false
        ..text = List.filled(140, '结').join();
      final out = summarizeAssistantAnswer([longReply]);
      expect(out.length, 121);
      expect(out.endsWith('…'), isTrue);
    });
  });

  group('answer 与 queuedCount 透传', () {
    test('空闲态携带 answer,运行态携带 queuedCount 并参与去重签名', () {
      final idle = buildWidgetSnapshot(
        configured: true,
        connected: true,
        gConnected: false,
        busy: false,
        cwd: '/w/a',
        sessionId: 's1',
        sessionName: '收口任务',
        sessionPath: '/p/1.jsonl',
        lastAnswer: '全部 316 个测试通过',
        queuedCount: 2,
        pendingReq: null,
        bgAsks: const {},
        bgAskMeta: const {},
        unreadCount: 0,
        nowMs: 1000,
      );
      expect(idle.answer, '全部 316 个测试通过');
      expect(idle.queuedCount, 0);
      expect(idle.toJson()['answer'], '全部 316 个测试通过');
      expect(idle.toJson(), isNot(contains('queuedCount')));

      final running0 = buildWidgetSnapshot(
        configured: true,
        connected: true,
        gConnected: false,
        busy: true,
        cwd: '/w/a',
        sessionId: 's1',
        sessionName: '编译中',
        sessionPath: '/p/1.jsonl',
        lastAnswer: '旧回答不应出现',
        queuedCount: 0,
        pendingReq: null,
        bgAsks: const {},
        bgAskMeta: const {},
        unreadCount: 0,
        nowMs: 1000,
      );
      final running2 = buildWidgetSnapshot(
        configured: true,
        connected: true,
        gConnected: false,
        busy: true,
        cwd: '/w/a',
        sessionId: 's1',
        sessionName: '编译中',
        sessionPath: '/p/1.jsonl',
        lastAnswer: '旧回答不应出现',
        queuedCount: 2,
        pendingReq: null,
        bgAsks: const {},
        bgAskMeta: const {},
        unreadCount: 0,
        nowMs: 1000,
      );
      expect(running2.answer, '');
      expect(running2.queuedCount, 2);
      expect(running2.toJson()['queuedCount'], 2);
      expect(running2.runningSessions.single.toJson()['queued'], 2);
      expect(running0.contentSignature(), isNot(running2.contentSignature()));
    });
  });

  group('diagText', () {
    test('无原生通道时返回空串', () async {
      expect(await WidgetSync.diagText(), '');
    });
  });
}
