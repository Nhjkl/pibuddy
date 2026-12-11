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
  });
}
