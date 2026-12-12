part of 'chat_controller.dart';

/// 命令面(类本体只留状态字段与生命周期):启动/设置应用、会话与工作区切换、发送链
/// (外部派活/终止/撤回)、草稿与引用、skill 联想、模型/思考/显示开关、项目快捷按钮。
/// send()/useSession()/refresh()/pickModel()/pickThink()/unqueue() 留在类本体:测试要 override
/// 它们,或经 dynamic / 不 import chat_controller.dart 直接调用,看不见 extension
extension ChatCommands on ChatController {
  Future<void> _refreshScripts({bool force = false}) async {
    final a = api;
    if (a == null || _disposed) return;
    await scripts.refresh(a, _cwd, force: force);
  }

  /// 空态 chip / 「+」菜单:把服务端预置提示词发进当前会话,让 AI 按规范生成按钮
  Future<void> generateScripts({bool regenerate = false}) async {
    if (busy || api == null) return;
    final p = regenerate ? scripts.regeneratePrompt : scripts.generatePrompt;
    if (p.isEmpty) return;
    await _sendPrompt(p);
  }

  /// 填入输入框并发送(走普通消息接口:可见、可插话、记入会话)
  Future<void> _sendPrompt(String text) async {
    input.text = text;
    await send();
  }

  void error(String text) {
    ErrorLog.add(text);
    busy = false;
    transcript.addError(text);
    _notify();
  }

  /// 命令级失败(切模型/撤回/单条发送失败):只报错,不动会话运行状态。
  /// 与 error() 的区别:不当掉 busy——正在跑的任务不能因一次网络抖动被标成已完成
  void commandError(String text) {
    ErrorLog.add(text);
    transcript.addError(text);
    _notify();
  }

  /// 简洁模式开关:隐藏中间过程只看最终回答;prefs 持久化
  /// (入口在输入栏 + 菜单的会话组,不占顶栏键)
  Future<void> toggleCompact() async {
    settings.compact = !settings.compact;
    refresh();
    await Store.instance.setBool(K.compact, settings.compact);
  }

  // ---- startup ----

  Future<void> load() async {
    if (ChatController.demo) {
      return _fillDemo(); // screenshot-only build: --dart-define=DEMO=true
    }
    // 多服务器:读全部配置 + 启用项,Settings 仍只承载当前启用服务器的运行时值
    final (servers, activeId) = await ServerProfile.load();
    final act = servers.firstWhere(
      (s) => s.id == activeId,
      orElse: () => servers.first,
    );
    settings
      ..serverUrl = act.serverUrl
      ..token = act.token
      ..cwd = act.cwd
      ..compact = await Store.instance.getBool(K.compact) ?? false;
    recentCwds = List.of(act.recentCwds);
    lastSession = Map.of(act.lastSession);
    if (_disposed) return;
    if (settings.serverUrl.isEmpty || settings.token.isEmpty) {
      needsSetup = true;
      _notify();
    } else {
      applySettings(restoreLast: !Deeplinker.hasPendingOpen);
    }
    if (!kIsWeb) unawaited(checkVersion()); // Android 启动静默查新版(web 永远是最新)
    Notifier.onOpen = openAsk; // 通知点击回跳(含冷启动 payload)
    unawaited(Notifier.consumeLaunch());
    // 外部派活与桌面小组件直跳(pibuddy://run | pibuddy://open | 分享面板 / 选中文字):
    // 就绪后消费冷启动攒下的
    Deeplinker.onDispatch = dispatchPrompt;
    Deeplinker.onOpenSession = (t) =>
        openSession(sid: t.sid, cwd: t.cwd, path: t.path);
    unawaited(Deeplinker.consume());
  }

  /// 通知点击回跳:payload 'sessionId|reqId|cwd|path',按 cwd+path 重开会话后
  /// 待答卡由快照 pendingUi 恢复;服务器重启后旧 sessionId 失效,cwd/path 是可靠凭据
  Future<void> openAsk(String payload) async {
    final parts = payload.split('|');
    if (parts.length < 4 || api == null) return;
    final sid = parts[0];
    final cwd = parts[2];
    final path = parts.sublist(3).join('|'); // 路径本身理论可含 '|',合并回去
    await openSession(sid: sid, cwd: cwd, path: path);
  }

  /// 外部派活(pibuddy://run 链接 / 分享面板 / 选中文字):填入输入框即发,
  /// 忙时走既有排队;带 cwd 先切工作区。服务器未配置时 send 返 false,
  /// 文字留在输入框,配置好后手动发即可
  Future<void> dispatchPrompt(String text, {String? cwd}) async {
    if (_disposed || text.isEmpty) return;
    if (cwd != null &&
        cwd.isNotEmpty &&
        cwd != (openCwd ?? (temp ? ChatController.tempCwd : settings.cwd))) {
      try {
        await switchWorkspace(cwd);
      } catch (_) {
        // 切工作区失败(服务器不可达等):退回当前工作区发
      }
    }
    input.text = text;
    input.selection = TextSelection.collapsed(offset: text.length);
    if (await send() == false) {
      notice = AppNotice('还没配置服务器,内容已留在输入框');
      _notify();
    }
  }

  /// 跳到指定会话(决策卡系统通知 / 站内任务完成通知「查看」共用):
  /// 按 cwd+path 在会话列表找到目标后重开;path 空时退化为按 id 匹配
  Future<void> openSession({
    required String sid,
    required String cwd,
    String? path,
  }) async {
    if (api == null) return;
    if (sid == sessionId) {
      // 人已在该会话里(典型:后台收尾后回到前台点托盘):不跳转,但「看过」要落地,
      // 否则这条永远点不掉
      ledger.enterSession(sid);
      return;
    }
    try {
      final r = await api!.get('/api/sessions', {'cwd': cwd});
      Map<String, dynamic>? hit;
      for (final s
          in ((r['sessions'] ?? []) as List).cast<Map<String, dynamic>>()) {
        final p = s['path'] as String?;
        if (s['id'] == sid || (path != null && path.isNotEmpty && p == path)) {
          hit = s;
          break;
        }
      }
      if (hit == null) {
        if (path == null || path.isEmpty) {
          notice = AppNotice('该会话已不存在,无法打开');
          _notify();
          return;
        }
        // 列表仅取最近 50 条或为临时会话目录时可能未命中:有明确 path 直接让服务端打开
        final nr = await api!.post('/api/sessions', {'cwd': cwd, 'path': path});
        await useSession(
          nr['id'] as String,
          '后台会话',
          temp: cwd == ChatController.tempCwd,
          running: nr['running'] == true,
          cwd: cwd,
          path: path,
        );
        return;
      }
      final hs = (hit['settledAt'] ?? 0) as num;
      final nr = await api!.post('/api/sessions', {
        'cwd': cwd,
        'path': hit['path'],
      });
      await useSession(
        nr['id'] as String,
        (hit['name'] ?? '后台会话') as String,
        temp: cwd == ChatController.tempCwd,
        running: nr['running'] == true,
        cwd: cwd,
        path: hit['path'] as String?,
        settledAt: hs > 0 ? hs.toInt() : null,
      );
    } catch (_) {
      notice = AppNotice('打开会话失败,请重试');
      _notify();
    }
  }

  Future<void> checkVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final r = await api!.get('/api/version');
      latestVer = r['latest'] as String?;
      latestApk = r['apk'] as String?;
      updateAvail = latestVer != null && isNewer(latestVer!, info.version);
      if (!_disposed) _notify();
    } catch (_) {} // 查不到就静默
  }

  /// 设置页保存后调用:重建 Api 并拉取模型列表。

  Future<void> applySettings({bool restoreLast = false}) async {
    final ident = '${settings.serverUrl}|${settings.token}';
    final switched = _apiIdent != null && _apiIdent != ident;
    final cwdChanged =
        _apiIdent != null && !switched && _appliedCwd != settings.cwd;
    _apiIdent = ident;
    if (switched) {
      // 切换服务器:旧 sessionId 在新后端不存在;顺手让旧服务器停掉正在跑的任务
      try {
        if (busy && sessionId != null) {
          unawaited(api!.post('/api/sessions/$sessionId/abort'));
        }
      } catch (_) {}
      await newSession();
    }
    api = Api(settings);
    WidgetSync.syncConfig(
      serverUrl: settings.serverUrl,
      token: settings.token,
      cwd: settings.cwd,
    );
    unawaited(ledger.ensureLoaded());
    ledger.watch();
    _refreshScripts();
    if (cwdChanged) {
      // 只改了工作目录:当前会话还属于旧目录,按新目录恢复现场(设置页已保存)
      await switchWorkspace(settings.cwd, persist: false);
    } else if (restoreLast) {
      // 启动进当前工作区:默认恢复最近活跃会话(运行中/一分钟内有动静的 >
      // 上次打开的 > 修改时间最新的);目录没会话/列表拉不到才落回新会话空态
      await _restoreLastSession(settings.cwd);
    }
    _appliedCwd = settings.cwd;
    _notify();
    await loadModels();
    await restoreDraft(); // 启动时找回上次未发出的草稿(draft.new)
    unawaited(prefetchWorkspaces()); // 预热服务端派生缓存,首次开工作区弹层更快
  }

  Future<void> loadModels() async {
    if (api == null) return;
    try {
      final r = await api!.get('/api/models');
      if (_disposed) return;
      // 单条字段缺失只降级(空 name/provider),不因一条坏数据丢掉整个模型列表
      models = [
        for (final m in (r['models'] ?? []) as List)
          if (m is Map && m['id'] is String)
            {
              'id': m['id'] as String,
              'name': (m['name'] ?? '') as String,
              'provider': (m['provider'] ?? '') as String,
            },
      ];
      for (final m in (r['models'] ?? []) as List) {
        if (m is! Map || m['id'] is! String) continue;
        final cw = m['cw'];
        if (cw is num) modelCw[m['id'] as String] = cw.toInt();
      }
      _notify();
    } catch (_) {}
  }

  void _fillDemo() {
    sessionName = '修复登录页样式';
    curModel = 'bigmodel/glm-5.3';
    models = [
      {
        'id': 'kimi/k3.1-pro',
        'name': 'Kimi K3.1 Pro (Plus·256K)',
        'provider': 'kimi',
      },
      {
        'id': 'kimi/kimi-for-coding',
        'name': 'Kimi for Coding (Plus·1M)',
        'provider': 'kimi',
      },
      {'id': 'kimi/k3', 'name': 'Kimi K3 (Plus·256K)', 'provider': 'kimi'},
      {'id': 'kimi/k3-256k', 'name': 'Kimi K3 256K (Plus)', 'provider': 'kimi'},
      {'id': 'bigmodel/glm-5.3', 'name': 'GLM 5.3', 'provider': 'bigmodel'},
      {
        'id': 'bigmodel/glm-5.3-flash',
        'name': 'GLM-5.3-Flash',
        'provider': 'bigmodel',
      },
    ];
    final t1 = AssistantMsg()
      ..streaming = false
      ..thinking = '用户想要一个干净的登录页。先看一下现有的 login.dart 结构，检查表单校验和布局问题……'
      ..text = '我来看一下登录页的代码。';
    t1.tools
      ..add(
        ToolItem(id: 'a', title: 'read lib/pages/login.dart')
          ..running = false
          ..result = 'class LoginPage extends StatelessWidget {\n  // 表单: 用户名 + 密码 + 登录按钮\n}',
      )
      ..add(
        ToolItem(id: 'b', title: 'rg "LoginPage" lib/')
          ..running = false
          ..result = 'lib/main.dart:23:  home: LoginPage(),\nlib/pages/login.dart:1: class LoginPage',
      );
    final t2 = AssistantMsg()
      ..streaming = false
      ..text = '''找到了。登录页在 `lib/pages/login.dart`,主要问题是:**表单没有校验反馈**,而且密码输入框没有切换明文的功能。

我建议这样改:

1. 给 `TextFormField` 加 `validator`,空值时提示“请输入用户名”
2. 密码框尾部加一个可见性切换图标
3. 登录按钮加 `loading` 状态,防止重复提交

```dart
TextFormField(
  obscureText: _hidePassword,
  decoration: InputDecoration(
    suffixIcon: IconButton(
      icon: Icon(_hidePassword ? Icons.visibility_off : Icons.visibility),
      onPressed: () => setState(() => _hidePassword = !_hidePassword),
    ),
  ),
)
```

需要我直接改吗?''';
    items
      ..add(UserMsg('帮我看看登录页为什么点登录没反应'))
      ..add(t1)
      ..add(t2);
    final t3 = AssistantMsg()
      ..text = '好,顺手把注册页的同样问题也一起修了。'
      ..streaming = false;
    items
      ..add(UserMsg('可以,顺便把注册页也看看'))
      ..add(t3);
    // 流式中的末轮(截图用):思考 chip 显示“思考中…”,答案文末带呼吸光标
    final t4 = AssistantMsg()
      ..streaming = true
      ..thinking = '注册页在 lib/pages/register.dart,校验逻辑和登录页是同一套写法,直接复用修改。';
    t4.text = '注册页的问题和登录页一样,`validator` 缺失。我先改 `lib/pages/register.dart`:';
    items
      ..add(UserMsg('再看看注册页'))
      ..add(t4);
  }

  // ---- 输入草稿:按会话持久化,切会话/重启不丢 ----

  void _onDraftChanged() {
    _draftTimer?.cancel();
    final key = temp ? 'temp' : (sessionId ?? 'new'); // 捕获当下的 key,避免延迟写入串会话
    final txt = input.text;
    final sk = selectedSkill?.name;
    final qs = [for (final q in pendingQuotes) q.toJson()];
    _draftTimer = Timer(const Duration(milliseconds: 600), () async {
      final p = Store.instance;
      await p.setString(K.draft(key), txt);
      // skill tag 随草稿同键族持久化(select/clear 也调本方法刷新)
      if (sk != null) {
        await p.setString(K.skill(key), sk);
      } else {
        await p.remove(K.skill(key));
      }
      // 引用 chip 同理(纯文本,比图片/文件附件更适合持久化)
      if (qs.isNotEmpty) {
        await p.setString(K.quotes(key), jsonEncode(qs));
      } else {
        await p.remove(K.quotes(key));
      }
    });
  }

  Future<void> restoreDraft() async {
    final p = Store.instance;
    if (_disposed) return;
    final key = temp ? 'temp' : (sessionId ?? 'new');
    final d = await p.getString(K.draft(key)) ?? '';
    // 引用 chip 先于正文装回:正文触发的草稿回写会把它一并带上
    pendingQuotes.clear();
    final qr = await p.getString(K.quotes(key));
    if (qr != null && qr.isNotEmpty) {
      try {
        pendingQuotes.addAll(
          (jsonDecode(qr) as List).whereType<Map>().map(
            (j) => Quote.fromJson(j.cast<String, dynamic>()),
          ),
        );
      } catch (_) {} // 损坏就当没有
    }
    if (input.text != d) input.text = d;
    final sk = await p.getString(K.skill(key));
    selectedSkill = sk == null
        ? null
        // 列表还没拉到时降级为仅名字:tag 照常显示,描述留空
        : skills.where((s) => s.name == sk).firstOrNull ?? SkillInfo(name: sk);
  }

  // ---- 选区引用 ----

  /// 选区工具条「引用」:加入输入框 chip 区。超上限拒绝并轻提示(返回 false);
  /// force 用于还原已发消息(撤回/编辑重发),不受上限约束
  bool addQuote(Quote q, {bool force = false}) {
    if (!force && pendingQuotes.length >= quoteMax) {
      notice = AppNotice('最多引用 $quoteMax 段');
      _notify();
      return false;
    }
    var t = q.text.trim();
    if (t.isEmpty) return false;
    if (t.length > quoteMaxLen) t = '${t.substring(0, quoteMaxLen)}…';
    pendingQuotes.add(Quote(t, q.source));
    _onDraftChanged();
    _notify();
    return true;
  }

  void removePendingQuote(int i) {
    if (i < 0 || i >= pendingQuotes.length) return;
    pendingQuotes.removeAt(i);
    _onDraftChanged();
    _notify();
  }

  /// 把一条已发出的消息原文还原到输入框:引用块拆回 chip(其余文字原样,含
  /// `[附件]` 行);append = 追加到现有输入之后(撤回排队),否则覆盖(编辑重发)。
  /// 服务端展开过的 skill 块(`/skill:x` 落盘后是整段 SKILL.md)还原成 tag + 参数
  void restoreToInput(String raw, {bool append = false}) {
    var src = raw;
    final sm = Transcript.skillBlockRe.firstMatch(src);
    if (sm != null) {
      final name = sm.group(1)!;
      selectedSkill = _skillByName(name) ?? SkillInfo(name: name);
      src = sm.group(2) ?? '';
    }
    final s = splitQuotes(src);
    for (final q in s.quotes) {
      addQuote(q, force: true);
    }
    final body = s.text.trim();
    if (!append || input.text.isEmpty) {
      input.text = body;
    } else if (body.isNotEmpty) {
      input.text = '${input.text}\n$body';
    }
    input.selection = TextSelection.collapsed(offset: input.text.length);
  }

  // ---- skill 联想 ----

  /// 首次输入 / 时懒加载;60s TTL,过期后台刷新(stale-while-revalidate)。
  /// 联想只给「启用且有效」的项:被管理页关掉 / SKILL.md 坏掉的 skill 不能被 / 选中
  Future<void> ensureSkills() async {
    if (api == null) return;
    final fresh =
        skillsAt != null &&
        DateTime.now().difference(skillsAt!) < const Duration(seconds: 60);
    if (fresh || skillsLoading) return;
    skillsLoading = true;
    _notify();
    unawaited(ensureSkillUsage());
    try {
      final r = await api!.get('/api/skills', {'cwd': _cwd});
      if (_disposed) return;
      skills = [
        for (final s in (r['skills'] as List? ?? const []))
          if (s is Map) SkillInfo.fromJson(Map<String, dynamic>.from(s)),
      ].where((info) => info.enabled && info.valid).toList();
      skillsAt = DateTime.now();
    } catch (_) {
      // 失败保留旧列表;从未成功过才提示,下次输入 / 自动重试
      if (skills.isEmpty && !_disposed) {
        notice = AppNotice('技能列表加载失败,再输一次 / 可重试');
      }
    } finally {
      if (!_disposed) {
        skillsLoading = false;
        _notify();
      }
    }
  }

  /// skill 启停后(SSE skills_changed)作废缓存:下一次 ensureSkills 必重拉
  void invalidateSkills() {
    skillsAt = null;
  }

  /// 用量是附加信息:失败静默,面板照常按本机偏好(置顶/本机最近)排序;旧服务端没这个路由也一样
  Future<void> ensureSkillUsage() async {
    if (api == null) return;
    final fresh =
        skillUsageAt != null &&
        DateTime.now().difference(skillUsageAt!) < const Duration(seconds: 60);
    if (fresh) return;
    skillUsageAt = DateTime.now(); // 先记时间:失败也要等下个 TTL 再试,别每次按键都打
    try {
      final r = await api!.get('/api/skills/usage', {'cwd': _cwd});
      if (_disposed) return;
      final list = [
        for (final u in (r['usage'] as List? ?? const []))
          if (u is Map) SkillUsage.fromJson(Map<String, dynamic>.from(u)),
      ];
      skillUsage = {for (final u in list) u.key: u};
      SkillPrefs.instance.setUsage(list); // 排序在 SkillPrefs 里,和置顶/本机最近合并考虑
    } catch (_) {}
  }

  void selectSkill(SkillInfo s) {
    selectedSkill = s;
    _onDraftChanged(); // tag 状态随草稿持久化
    _notify();
  }

  void clearSelectedSkill() {
    if (selectedSkill == null) return;
    selectedSkill = null;
    _onDraftChanged();
    _notify();
  }

  SkillInfo? _skillByName(String name) =>
      skills.where((s) => s.name == name).firstOrNull;

  // ---- session lifecycle ----

  Future<void> newSession({bool temp = false}) async {
    if (api == null) return;
    // 不预创建服务端会话:回到空态即可,首条消息发送时才懒创建,避免空会话污染历史列表
    _sessGen++; // 使在途的 useSession 后续步骤失效
    link.detach();
    sessionId = null;
    curPath = null; // 回到未创建态:旧会话的文件路径不得再被 _safeCurPath 采信
    sessionName = temp ? '临时会话' : '新会话';
    this.temp = temp;
    openCwd = null;
    _refreshScripts(); // 临时/常规会话 cwd 不同,按钮跟着换
    // 会话态的模型/思考随会话结束;最近选择暂存到 pending,否则残留的 curModel
    // 会遮住新选择(chip 与弹层高亮都读 curModel ?? pending),看起来像点了没反应
    pendingModel ??= curModel;
    pendingThink ??= (curThink?.isNotEmpty == true ? curThink : null);
    curModel = null;
    curThink = null;
    thinkLevels = [];
    _clearTranscript();
    pendingImages.clear();
    pendingFiles.clear();
    pendingQuotes.clear();
    busy = false;
    _notify();
    await restoreDraft(); // 新会话草稿键为 draft.new;临时会话为 draft.temp
  }

  // ---- 工作区切换 ----

  /// 切换工作目录:记录最近 → 恢复该目录最近活跃会话(没有则新会话)。
  /// 正在跑的任务不中止:服务端继续执行,完成时全局通知照常
  /// (切服务器才 abort——那是因为旧服务器不可达,语义不同)
  Future<void> switchWorkspace(String cwd, {bool persist = true}) async {
    if (api == null) return;
    cwd = cwd.trim();
    if (cwd.isEmpty) return;
    // 目标已是当前会话所属目录(含点「当前」行):不重置会话;
    // 跨目录场景(设置目录≠会话目录)则把设置同步过去
    if (cwd == (openCwd ?? (temp ? ChatController.tempCwd : settings.cwd))) {
      if (cwd != settings.cwd) {
        settings.cwd = cwd;
        _touchCwd(cwd);
        if (persist) unawaited(_persistProfile());
        _notify();
      }
      return;
    }
    // 让在途 useSession 的后续步骤失效,断开旧会话流(不 abort)
    _sessGen++;
    link.detach();
    settings.cwd = cwd;
    temp = false;
    openCwd = null;
    busy = false;
    _appliedCwd = cwd;
    _touchCwd(cwd);
    _refreshScripts();
    _notify();
    if (persist) unawaited(_persistProfile());
    await _restoreLastSession(cwd);
  }

  void _touchCwd(String cwd) {
    recentCwds = [cwd, ...recentCwds.where((x) => x != cwd)];
    if (recentCwds.length > ServerProfile.kMaxRecent) {
      recentCwds.removeRange(ServerProfile.kMaxRecent, recentCwds.length);
    }
  }

  /// 彻底删除工作区后抹掉客户端记忆:cwd 留在 recentCwds/lastSession 时,
  /// 工作区列表的 recent 兜底会让删干净的目录又以空条目回到「最近」
  void forgetWorkspace(String cwd) {
    final had = recentCwds.remove(cwd);
    final hadLast = lastSession.remove(cwd) != null;
    if (had || hadLast) {
      unawaited(_persistProfile());
      _notify();
    }
  }

  /// 按 cwd 恢复现场:最近活跃的会话优先——正在运行的直接跟过去;
  /// 最近一分钟内有动静的(如刚在 CLI/别的设备聊过)也跟过去;
  /// 否则优先上次打开的会话;无记录或记录已失效则进该目录最近一次
  /// 会话(服务端按修改时间倒序);目录空/列表拉不到才开新会话
  Future<void> _restoreLastSession(String cwd) async {
    final gen = _sessGen;
    final path0 = lastSession[cwd];
    try {
      final r = await api!.get('/api/sessions', {'cwd': cwd});
      if (_disposed || gen != _sessGen) return;
      final list = (r['sessions'] ?? []) as List;
      Map? hit;
      // 活跃优先:任务正在跑的会话,进来就能看到进度(列表可能多条在跑,取最近)
      for (final s in list) {
        if (s is Map && s['running'] == true) {
          hit = s;
          break;
        }
      }
      // 列表首条(修改时间最新)一分钟内有动静也算活跃;
      // abs 兼容端机时钟略快于服务器导致的小幅负差
      if (hit == null && list.isNotEmpty) {
        final s = list.first as Map;
        final m = DateTime.tryParse('${s['modified'] ?? ''}');
        if (m != null &&
            DateTime.now().difference(m).inMilliseconds.abs() <=
                ChatController.kActiveSessionMs) {
          hit = s;
        }
      }
      if (hit == null && path0 != null && path0.isNotEmpty) {
        for (final s in list) {
          if (s is Map && s['path'] == path0) {
            hit = s;
            break;
          }
        }
      }
      hit ??= list.isEmpty ? null : (list.first as Map); // 进最近一次会话
      if (hit != null) {
        final hs = (hit['settledAt'] ?? 0) as num;
        await useSession(
          hit['id'] as String,
          (hit['name'] ?? '') as String,
          running: hit['running'] == true,
          cwd: cwd,
          path: hit['path'] as String?,
          settledAt: hs > 0 ? hs.toInt() : null,
        );
        return;
      }
      if (path0 != null && path0.isNotEmpty) {
        lastSession.remove(cwd); // 目录已无会话,清失效记录
        unawaited(_persistProfile());
      }
    } catch (_) {} // 列表拉不到就走新会话
    if (_disposed || gen != _sessGen) return; // 已切走:别动新工作区的状态
    await newSession();
  }

  /// 预热服务端工作区列表(派生扫描 + 30s 缓存),首次打开弹层不用等;顺带记下 home
  Future<void> prefetchWorkspaces() async {
    try {
      final r = await api?.get('/api/workspaces', {
        'recent': jsonEncode(recentCwds),
      });
      final home = r?['home'];
      if (home is String && home.isNotEmpty && home != serverHome) {
        serverHome = home;
        _notifyNow();
      }
    } catch (_) {}
  }

  /// 把 settings.cwd / recentCwds / lastSession 写回启用的 ServerProfile。
  /// 读-改-写:不覆盖设置页可能同时改过的其它字段(name/token/其它服务器);
  /// 链式串行:连续快速切换时后一次状态最终胜出
  Future<void> _persistProfile() {
    _persistChain = _persistChain.then((_) async {
      try {
        final (servers, activeId) = await ServerProfile.load();
        final i = servers.indexWhere((s) => s.id == activeId);
        if (i == -1) return;
        servers[i]
          ..cwd = settings.cwd
          ..recentCwds = List.of(recentCwds)
          ..lastSession = Map.of(lastSession);
        await ServerProfile.save(servers, activeId);
      } catch (_) {} // 持久化失败不影响内存态
    });
    return _persistChain;
  }

  Future<void> stop() async {
    if (sessionId == null) return;
    final sid = sessionId!;
    try {
      // 进命令链:中止与并发发送串行,防住 abort 先到、消息后到的乱序
      final r = await _chain(() => api!.post('/api/sessions/$sid/abort'));
      if (_disposed || sessionId != sid) return;
      final requeued = ((r['requeued'] ?? 0) as num).toInt();
      if (requeued > 0) {
        // 服务端已把排队的消息重新入队续跑:保持运行态,等 queue 事件对齐气泡
        _syncQueue(requeued);
      } else {
        _finishTurn(); // 队列还有活时它只换状态；真结束才收敛(done 再到也幂等)
      }
    } catch (e) {
      commandError('终止失败： $e');
    }
  }

  // ---- UI 状态切换(items 内展开态等) ----

  void toggleRun(UserMsg m) {
    m.runOpen = !m.runOpen;
    _notify();
  }

  void toggleMeta(AssistantMsg m) {
    m.metaOpen = !m.metaOpen;
    _notify();
  }

  void toggleText(AssistantMsg m) {
    m.textOpen = !m.textOpen;
    _notify();
  }

  void toggleTool(ToolItem t) {
    t.open = !t.open;
    _notify();
  }

  void removePendingImage(int i) {
    pendingImages.removeAt(i);
    _notify();
  }

  void removePendingFile(int i) {
    pendingFiles.removeAt(i);
    _notify();
  }

  /// 历史列表里删掉了当前会话 → 回到空态
  void clearAfterDelete() {
    _sessGen++;
    link.detach();
    sessionId = null;
    openCwd = null;
    sessionName = '新会话';
    busy = false;
    _clearTranscript();
    _notify();
  }
}
