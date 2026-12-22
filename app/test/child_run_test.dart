import 'package:flutter_test/flutter_test.dart';
import 'package:pibuddy_app/transcript.dart';

import 'support/fake_server.dart';

/// 子代理进度归约:child_begin/update/end 在工具行下挂运行记录并原地推进;
/// 历史 toolResult.child.runs 按行合档(有/无先行胶囊两条路径)
void main() {
  tearDown(resetTestEnv);
  test('child_begin 建胶囊+运行记录,重复投递去重;update/end 原地推进并 bump childRev', () {
    final t = Transcript();
    // 先来 tool_begin(subagent 工具行),再 child_begin 挂运行
    t.onToolBegin('c1', 'subagent', 'scout', '', now: 1000);
    t.onChildEvent({
      't': 'child_begin',
      'callId': 'c1',
      'runId': 'r1',
      'agent': 'scout',
      'task': '查一下',
    }, now: 1001);

    final tool = t.findTool('c1')!;
    expect(tool.name, 'subagent');
    expect(tool.children, hasLength(1));
    final run = tool.children.single;
    expect(run.runId, 'r1');
    expect(run.status, 'running');
    final rev0 = tool.childRev;
    expect(rev0, greaterThan(0));

    // 重复 child_begin 去重:不加新记录也不 bump
    t.onChildEvent({
      't': 'child_begin',
      'callId': 'c1',
      'runId': 'r1',
      'agent': 'scout',
      'task': '查一下',
    }, now: 1002);
    expect(tool.children, hasLength(1));
    expect(tool.childRev, rev0);

    t.onChildEvent({
      't': 'child_update',
      'runId': 'r1',
      'steps': 3,
      'curTool': 'grep',
    }, now: 1003);
    expect(run.steps, 3);
    expect(run.curTool, 'grep');

    t.onChildEvent({
      't': 'child_end',
      'runId': 'r1',
      'status': 'completed',
      'steps': 5,
      'elapsedMs': 4200,
    }, now: 1004);
    expect(run.status, 'completed');
    expect(run.steps, 5);
    expect(run.elapsedMs, 4200);
    expect(run.curTool, '');
    expect(tool.childRev, greaterThan(rev0));
  });

  test('child_begin 先于 tool_begin 到达:补建 subagent 胶囊挂到流式轮', () {
    final t = Transcript();
    t.onUserEcho({'role': 'user', 'content': '跑一个子代理'});
    t.onChildEvent({
      't': 'child_begin',
      'callId': 'c9',
      'runId': 'r9',
      'agent': 'explorer',
      'task': '看看',
    }, now: 2000);
    final tool = t.findTool('c9')!;
    expect(tool.name, 'subagent');
    expect(tool.title, 'explorer');
    expect(tool.children.single.runId, 'r9');
    // 并行第二个运行:同一胶囊下再挂一条
    t.onChildEvent({
      't': 'child_begin',
      'callId': 'c9',
      'runId': 'r10',
      'agent': 'scout',
      'task': '再看看',
    }, now: 2001);
    expect(tool.children, hasLength(2));
  });

  test('历史重建:toolResult 无先行胶囊时补建,child.runs 合档状态', () {
    final t = Transcript();
    t.onUserEcho({'role': 'user', 'content': '跑'});
    t.onToolResult({
      'role': 'toolResult',
      'toolCallId': 'h1',
      'toolName': 'subagent',
      'text': '结果',
      'isError': false,
      'child': {
        'runs': [
          {
            'runId': 'hr1',
            'agent': 'scout',
            'status': 'completed',
            'steps': 4,
            'elapsedMs': 1200,
            'task': '历史任务',
          },
        ],
      },
    });
    final tool = t.findTool('h1')!;
    expect(tool.running, false);
    final run = tool.children.single;
    expect(run.runId, 'hr1');
    expect(run.status, 'completed');
    expect(run.steps, 4);
    expect(run.elapsedMs, 1200);
  });

  test('历史合档并进既有运行记录:live 已收 child_end,快照 toolResult 不回退状态', () {
    final t = Transcript();
    t.onToolBegin('c2', 'subagent', '', '', now: 3000);
    t.onChildEvent({
      't': 'child_begin',
      'callId': 'c2',
      'runId': 'r2',
      'agent': 'scout',
      'task': '任务',
    }, now: 3001);
    t.onChildEvent({
      't': 'child_end',
      'runId': 'r2',
      'status': 'failed',
      'steps': 2,
      'elapsedMs': 800,
    }, now: 3002);
    final tool = t.findTool('c2')!;
    final rev1 = tool.childRev;
    t.onToolResult({
      'role': 'toolResult',
      'toolCallId': 'c2',
      'toolName': 'subagent',
      'text': '',
      'isError': true,
      'child': {
        'runs': [
          {
            'runId': 'r2',
            'agent': 'scout',
            'status': 'failed',
            'steps': 2,
            'elapsedMs': 800,
            'task': '任务',
          },
        ],
      },
    });
    // 同一 runId 合档:不产生新记录,状态保持 failed(相同值覆写无副作用)
    expect(tool.children, hasLength(1));
    expect(tool.children.single.status, 'failed');
    expect(tool.children.single.steps, 2);
    expect(tool.childRev, greaterThan(rev1));
  });

  test('断线重连:无 child_begin,直接来带 agent/task 的 child_update → 补建完整记录', () {
    final t = Transcript();
    t.onToolBegin('c1', 'subagent', 'scout', '', now: 4000);
    t.onChildEvent({
      't': 'child_update',
      'runId': 'r1',
      'callId': 'c1',
      'agent': 'scout',
      'task': '查一下',
      'steps': 2,
      'curTool': 'grep',
    }, now: 4001);
    final tool = t.findTool('c1')!;
    expect(tool.children, hasLength(1));
    final run = tool.children.single;
    expect(run.runId, 'r1');
    expect(run.agent, 'scout');
    expect(run.task, '查一下');
    expect(run.steps, 2);
    expect(run.status, 'running');
    expect(tool.childRev, greaterThan(0));
  });

  test('child_begin 带 worktree:解析出字段;update/end 推进后保留', () {
    final t = Transcript();
    t.onToolBegin('c1', 'subagent', 'coder', '', now: 5000);
    t.onChildEvent({
      't': 'child_begin',
      'callId': 'c1',
      'runId': 'r1',
      'agent': 'coder',
      'task': '修一下',
      'worktree': {
        'name': 'fix-bug',
        'path': '/repo-wt/fix-bug',
        'branch': 'pibuddy/fix-bug',
      },
    }, now: 5001);
    final run = t.findTool('c1')!.children.single;
    expect(run.worktree, {
      'name': 'fix-bug',
      'path': '/repo-wt/fix-bug',
      'branch': 'pibuddy/fix-bug',
    });
    // update 原地推进 / end 终态:不动 worktree
    t.onChildEvent({
      't': 'child_update',
      'runId': 'r1',
      'steps': 1,
      'curTool': 'grep',
    }, now: 5002);
    expect(run.worktree, isNotNull);
    t.onChildEvent({
      't': 'child_end',
      'runId': 'r1',
      'status': 'completed',
      'steps': 2,
      'elapsedMs': 100,
    }, now: 5003);
    expect(
      t.findTool('c1')!.children.single.worktree?['branch'],
      'pibuddy/fix-bug',
    );
  });

  test('worktree 缺失/非 Map:run.worktree 为 null(与现有行为一致)', () {
    final t = Transcript();
    t.onToolBegin('c1', 'subagent', 'scout', '', now: 5100);
    t.onChildEvent({
      't': 'child_begin',
      'callId': 'c1',
      'runId': 'r1',
      'agent': 'scout',
      'task': '查一下',
    }, now: 5101);
    expect(t.findTool('c1')!.children.single.worktree, isNull);
    t.onChildEvent({
      't': 'child_begin',
      'callId': 'c1',
      'runId': 'r2',
      'agent': 'scout',
      'task': '再查',
      'worktree': '不是Map',
    }, now: 5102);
    expect(t.findTool('c1')!.children.last.worktree, isNull);
  });

  test('回填整条替换时透传 worktree', () {
    final t = Transcript();
    t.onToolBegin('c1', 'subagent', '', '', now: 5200);
    // child_begin 只带 worktree、agent/task 为空:建出带 worktree 的空名记录
    t.onChildEvent({
      't': 'child_begin',
      'callId': 'c1',
      'runId': 'r1',
      'agent': '',
      'task': '',
      'worktree': {'name': 'w', 'path': '/repo-wt/w', 'branch': 'pibuddy/w'},
    }, now: 5201);
    expect(t.findTool('c1')!.children.single.worktree, isNotNull);
    // update 带字段 → 回填整条替换:worktree 不得丢
    t.onChildEvent({
      't': 'child_update',
      'runId': 'r1',
      'callId': 'c1',
      'agent': 'scout',
      'task': '查一下',
      'steps': 1,
    }, now: 5202);
    final run = t.findTool('c1')!.children.single;
    expect(run.agent, 'scout');
    expect(run.worktree?['branch'], 'pibuddy/w');
  });

  test('空记录回填:旧服务端 update 建出空记录,end 带字段补齐 agent/task 并推进状态', () {
    final t = Transcript();
    t.onToolBegin('c1', 'subagent', '', '', now: 4100);
    // 旧服务端 update/end 不带 agent/task:补挂出空名字空任务的记录
    t.onChildEvent({
      't': 'child_update',
      'runId': 'r1',
      'callId': 'c1',
      'steps': 1,
    }, now: 4101);
    final tool = t.findTool('c1')!;
    expect(tool.children.single.agent, '');
    expect(tool.children.single.task, '');
    final rev0 = tool.childRev;
    // 新服务端的 end 带字段 → 回填,不新增记录,状态照常推进
    t.onChildEvent({
      't': 'child_end',
      'runId': 'r1',
      'callId': 'c1',
      'agent': 'scout',
      'task': '查一下',
      'status': 'completed',
      'steps': 4,
      'elapsedMs': 900,
    }, now: 4102);
    expect(tool.children, hasLength(1));
    final run = tool.children.single;
    expect(run.agent, 'scout');
    expect(run.task, '查一下');
    expect(run.status, 'completed');
    expect(run.steps, 4);
    expect(run.elapsedMs, 900);
    expect(tool.childRev, greaterThan(rev0));
  });
}
