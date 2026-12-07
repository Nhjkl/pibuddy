# PiBuddy 项目记忆(供新 session 快速接手)

> 最后更新: 2026-12-06, 当前版本 v1.2.45 (已发版+服务已重启)

## 是什么
Flutter(Android+web)手机客户端 ↔ Node HTTP+SSE 服务 ↔ 本机 Pi SDK 的 AI 编程助手。
- 服务: `systemd --user pibuddy`,端口 8788,token `pibuddy-7f3a9c2e1d`
- Web: 8789 静态托管 `app/build/web`;APK 经 `server/dl/` 发布,客户端 `/api/version` 检测更新
- 构建: `/home/sean/.local/share/mise/installs/flutter/3.50.1/bin/flutter`

## 目录/关键文件
- `server/index.mjs` (~970行,零依赖): REST + SSE。要点:
  - 会话: POST `/api/sessions` (cwd+path,openSession 在途去重 key=`p:path`/`c:cwd`), GET `/api/sessions?cwd=`, DELETE `/api/sessions/:id?file=1&cwd=`
  - **seq 协议**: `sseSend` 给每条会话事件盖自增 `seq`;hello 带 `lastSeq`;GET messages 返回 `{messages,lastSeq,running,queued}`(先取 messages 再取 lastSeq → seq>lastSeq 的事件可安全重放;半截流式消息由 message_end 全量覆盖自愈)
  - **命令锁**: `cmdLock.run(id,…)` 串行化 message/abort/queue-delete(锁体同步返回即放锁,不跨 prompt 轮次);abort=clearQueue→abort→逐条 runPrompt 重排,响应带 `requeued`
  - **TTL 回收**: 5min sweeper(.unref),非 streaming 且 idle>30min 的 live 会话 dispose+断流(SSE end 触发客户端自愈)
  - `readBody` 1MiB 上限;http 回调 route().catch 全局兜错;`touch(entry)` 维护 used 时间戳
  - task_done 全局事件带 `{id,cwd,name}`(老客户端按 id 反查)
- `server/lib.mjs`: `createCmdLock()`(per-key FIFO 链,前序失败不毒化) + `createInflight()`(同 key 在途合并);`server/test/lib.test.mjs` 7 测试(node --test test/lib.test.mjs,目录形式在 Node 22 会 MODULE_NOT_FOUND)
- `app/lib/`: `models.dart`(Msg/UserMsg(failed)/AssistantMsg/T…), `api.dart`, `chat_controller.dart`(~1530行, ChangeNotifier,SSE 解析/pendingQ/strips/**命令链/seq 门**), `util.dart`, `error_log.dart`, `tokens.dart`(T.* 设计令牌), `widgets/`(chat_screen, bubbles, input_bar, radial_send_button, workspace_tree_sheet(工作区+历史树,入口=输入卡路径条/AppBar 标题), settings, cwd_picker, mdl_sheet)
- `app/test/`: 22 个文件 87 个测试,全部通过

## 核心机制(易忘)
- **客户端命令链**: chat_controller `_chain<T>(run)` 把发送/终止/撤回按调用顺序串行(前序失败不阻塞后续);send 的 UI 段同步执行,网络段进链,链内按**执行时** `sessionId==null` 判懒创建(前序已建会话就复用);`_creating` 在 send 同步段置位——懒创建窗口内的后续发送进 pendingQ 排队
- **错误分离**: `error()`=会话级(busy=false,服务重启丢会话用);`commandError()`=命令级(切模型/撤回/单条发送失败,只报错不动运行态);服务端 `{t:'error'}` 事件走 `_finishTurn()` 收敛;UserMsg.failed=true 红标「发送失败」,输入框空时还原草稿可重发
- **SSE 暂存+seq 门**: `_subscribeSse` 即 `_buffering=true`;`_syncSnapshot()`(首次进入+重连共用)=GET messages→保留 pendingQ→清 transcript→loadHistory→`_lastSeq=resp.lastSeq`(无条件)→running 时末条 AssistantMsg 标回 streaming;`_drainBuffer` 后按 seq 门统一应用(seq≤lastSeq 直接丢);useSession 顺序=先订阅后快照(订阅→快照间隙不丢事件);keepLocal(懒创建)不拉快照,hello.lastSeq 作基线
- **stop()**: abort 响应 `requeued>0` → `_syncQueue(n)` 保持运行态(等 queue 事件转气泡);=0 → `_finishTurn()`
- **忙时交互**: 发送键=RadialSendButton,忙时点击弧线展开 排队/插话/终止(OverlayEntry,180ms);空闲直接发送
- **排队消息**: 不落气泡,挂 `pendingQ` chips 于输入栏;`queue` n 减少时 `_syncQueue` 才把最早一条转成 UserMsg 气泡;steer 立即注入(空闲时降级普通发送)
- **中间过程时间轴**: 设计理念见 `docs/run-strip.md`;UserMsg.runOpen 展开扁平时间轴(思考/工具/文本独立行,左节点+竖线);`chat_controller.strips: Map<UserMsg, RunStripAnchor>`(GlobalKey+缓存列表坐标 top/height,因 ListView 懒加载滑远后元素卸载,不能靠 localToGlobal);滑出屏顶后 chat_screen 的 `CollapseRunsPill` 浮出"收起中间过程"
- **滚动几何坑**: 滚动回调里 localToGlobal 是旧几何,须 `addPostFrameCallback` 帧后再算;flutter test 里 debugPrint 会丢行,调试用 `throw StateError('PROBE ...')`
- **项目快捷按钮(project-scripts)**: 规范=项目 `.agents/scripts/` 下带 `@key value` 头注释的脚本(`.md` = 提示词按钮),完整规范与写法在全局 skill `~/.agents/skills/project-scripts/SKILL.md`(含 check.mjs 自检)。服务端 `server/project_scripts.mjs`(纯函数解析/扫描 + runner)零依赖:向上找目录、最近覆盖、跳过 homedir(否则 ~/.agents 会被当祖先);登录 shell `$SHELL -lc` + `exec "$0" "$@"` 启动(加载 mise/nvm,免转义),detached 进程组可 kill;`## 名称` 输出行=步骤;同一脚本同时只跑一个(409 带 runId,客户端直接附着);日志落 `os.tmpdir()/pibuddy/runs/`,内存留 2000 行、推流限速 150 行/s;`@output` glob 白名单是产物下载的唯一入口。**没有零配置探测**——按钮只能由 AI 按规范写文件生成,入口是底行「+」键左侧的 ▷ 钮(点开向上弹纵向菜单,与 + 键同一套 `openRadialMenu`;曾试过路径条最左,用户挪到 + 键旁),「让 AI 生成 / 补齐」只是把服务端预置提示词(GENERATE_PROMPT)当普通消息发进当前会话;`fs.watch` 目录 → 全局 SSE `scripts_changed` → 客户端重拉;agent_settled 时比对签名兜底(AI 用 write 工具改文件不触发 fs.watch 的情况)。客户端 `app/lib/scripts.dart`(模型+ScriptController,SSE 附着/重连/停止)+ `widgets/script_button.dart`(▷ 钮 + 菜单、管理页、参数表单、确认框、运行卡:步骤/日志/产物/停止/交给 AI);首版是输入框上方的横向 chip 条,先后改到路径条最左、又挪到 + 键左侧(都因嫌占地方);「管理」里改/删/看日志都是预填交给 AI。flutter_test 的 perf 用例(2000 条流式增量 <6ms)在整机并行跑时偶发超预算,单跑 2.6ms 属负载噪声。服务由 systemd 拉起、脚本走非交互登录 shell(`$SHELL -lc`,本机 zsh),**不加载交互 rc**:首版 check.sh 在按钮里 `flutter: command not found`(127),而 release.sh 能跑只因写死了 PATH。修法两层:runner 把存在的用户级目录(mise/asdf shims、~/.local/bin、cargo、go、npm-global)补进 PATH(`userPathExtras`),脚本开头 `command -v mise && eval "$(mise activate bash --shims)"` 自举,JAVA_HOME/ANDROID_HOME 用 `mise where` 取;改脚本不用重启服务(每次运行重新扫描),改服务端代码才要

## 发版流程
用根目录 `./release.sh [X.Y.Z] ["备注"]`,两阶段:①质量门(analyze 退出码判错/test 全绿,**不动版本号**,失败即停不污染工作树)→②bump pubspec→build web+apk(arm64)→commit(commit 失败即停不发布)→cp APK 到 server/dl/→curl 验证 /api/version。手动顺序相同。

## 浏览器 E2E 技巧
- a11y 快照优先;输入用 uid 点击+Ctrl+A+type_text(mcp fill 会吞 CJK 首字)
- 合成 wheel/pointer/长按事件到不了 Flutter CanvasKit;滚动类交互只能靠 widget test
- ground truth 用会话 jsonl: `ls -t ~/.pi/agent/sessions/<cwd-slug>/*.jsonl | head -1`
- 截图分析(当前模型看不了图)可用 zai MCP `analyze_image` 带明确问题清单

## 近期已交付
- (v1.2.69) project-scripts 阶段1「跑得顺手」(路线 docs/plan-project-scripts.md;验收=发版全程不停留在运行卡/结束有回执/聊天不打断,浏览器 390×844 实测通过,真发版即验收):①非模态运行:启动不再弹运行卡,顶部浮条 ScriptRunsPill(chat_screen,与 CollapseRunsPill 同位)实时「「title」 · Xs · 重连中?」,点回卡;ScriptController._ticker 运行中每秒 notify;attach 断线自动重连 hello→_applySnap(快照对齐),回前台 resync ②结束回执:onRunFinished 一次性回调(aborted 静默),前台 SnackBar 成功「查看」开卡/失败「交给 AI」(scriptHandToAi 直发修复提示词),后台 Notifier.showRunDone(lifecycle resumed 不扰) ③菜单活状态:openRadialMenu 加 listenable+actionsBuilder(元素复用动画不重播),运行中项带耗时+「停止」项,管理/补齐 busy 禁用 ④启动精简:参数全有默认(choices 或显式 [默认],含空串——服务端 parseParam 标 hasDefault)跳表单直跑,表单预填上次值(lastParams),管理页「带参数运行」重开表单;确认框「执行「title」」 ⑤运行卡整理:状态行「状态 · 耗时 · N 步 · M 产物」、日志按 `## 步骤` 折叠(_StepLogs 默认只开最后段,行无 k 退化单段,server pushLine 带 k 需重启服务生效)、「复制尾部 50 行」、@then 提示词按钮 ⑥发版按钮 @output `PiBuddy-v*.apk` 会匹配全部历史 APK(30 个),后续可收紧;教训:release.sh 热缓存下 gradle 全程 1m23s,别被吓到
- (v1.2.61) project-scripts 项目快捷按钮——需求讨论定稿(m00001→m00060):脚本由 AI 构建、规则通用、不做自动探测、空态一键让 AI 生成。①服务端 `server/project_scripts.mjs` + `index.mjs` 路由 `GET /api/scripts`、`POST /api/scripts/run`、`GET /api/scripts/runs/:id`(SSE)、`POST …/abort`、`GET /api/scripts/file`(白名单产物),测试 server/test/project_scripts.test.mjs 7 例 ②客户端 scripts.dart / script_bar.dart / chat_controller 接线(scripts_changed 重拉、切工作区重拉、dispose)+ test/script_bar_test.dart 6 例(空态生成、chip、确认框取消不打接口(_SpyApi)、长按预填) ③全局 skill `~/.agents/skills/project-scripts/`(SKILL.md + check.mjs);仓库自身按钮 `.agents/scripts/{check,build,release(@confirm+@param),logs}.sh` + `review.md` ④教训:bash 里 `## 步骤` 是注释必须 echo;.md 头部只认单行 `<!-- @key -->` 或 front matter,多行注释块整段当提示词;flutter_test 默认 HttpClient mock 返 400,别为单测卸 HttpOverrides(会连到真在跑的 8788 服务,SSE 挂住测试);本会话由 pibuddy 服务派生,在工具命令里 `systemctl --user restart pibuddy` 会把自己一起杀掉(工具结果丢失),重启要请用户点或另开终端
- v1.2.60: 折叠条 agent loop 可视化(评审报告 5 条中用户拍板方案 b,原型 strip-loop.part.html)——①活动胶囊:半透明色块垫在当前阶段 chip 下,阶段前进滑动(220ms),新一轮回 ☁ 原位淡出→跳位→淡入带光环(用户选择),收敛后淡出;自绘 `_PhaseRow`/`_RenderPhaseRow`(RenderBox + ContainerRenderObjectMixin 排 chip,paint 层画胶囊,不占布局/不碰 hit test),减少动画直接跳位;踩坑:ContainerBoxParentData 是 abstract 要自定义 ParentData 子类并 override setupParentData;构造函数初始化列表不能引用实例成员 `_tick`(改构造体里 createTicker);Ticker 重启前必须 stop()(否则 started twice 断言) ②活耗时 `_RunClock`:ticker 驱动走秒(不用 Timer:FakeAsync 下 DateTime.now 不前进没法测;_Breath 本来持续出帧,零额外开销),收敛后冻结;口径修正:末轮 endTs=服务端 ts+durationMs(server/lib.mjs 转发 durationMs,需重启服务生效),直播中按 `c.serverSkewMs` 钟差换算(user/assistant 事件 ts 估计,>1h 不采) ③测试 strip_loop_test 3 例(滑动/回绕淡出淡入/收敛淡出、减少动画跳位、活耗时走秒与冻结;探针 `debugCap/debugAlpha/debugTickerActive`;裸 MediaQueryData(disableAnimations) 尺寸 0 会炸布局,要用 copyWith) ④与原型差异:收敛后胶囊淡出而非停在 💬 ⑤未做:循环图标替代 ☁、tool_execution 真实起止、提问 chip 实心变体。详见 docs/run-strip.md「agent loop 可视化」
- v1.2.55: 修复引用 chip 长文本溢出——Row 的非 flex 子项拿到的 maxWidth 是无限的,`InkWell → Row(min) → Flexible(Text 省略号)` 这种嵌套里 Flexible 根本不生效(且 mainAxisSize.min 不触发 unbounded 断言,release 下直接画出 chip 外 381px);外层再包一层 Flexible 让宽度约束传下去。回归用例 quote_test「chip:手机宽度 + 长引用不溢出」(360 宽 + 40 字引用,断言 ✕ 在 chip 右缘内)
- v1.2.54: 选区引用(借鉴 OhMyBuddy pi-selection-actions)——①完成的答案卡套 SelectionArea(bubbles `_SelectableAnswer`),长按选词 → 工具条「复制选中/引用/复制全文/再问一次」替代原整卡长按面板;流式中不套;再问一次改走 restoreToInput+send,忙时提示先终止 ②引用从 Markdown 深处经 QuoteScope(InheritedWidget)回到 controller(注意:contextMenuBuilder 的 context 在 Overlay 里拿不到 InheritedWidget,要用 State.context);代码块用 SelectionContainer.disabled 退出外层选区,内嵌/全屏工具条加「引用」 ③Quote{text,source} ≤3 段、2000 字截断;线格式 = 消息开头 blockquote `> [Quoted text · assistant]` + 逐行 `> ` + 空行,服务端零改动;models.splitQuotes/serializeQuotes/queueLabel;用户气泡解析顺序 splitQuotes → 技能前缀 → 再 splitQuotes → parseAttachments,引用渲染成 QuoteCard(折叠预览/展开全文) ④输入框上方 PendingQuoteStrip(点看全文/✕移除);草稿键 `quotes.<key>` 随文本持久化;发送时引用块拼在正文前(`/skill:x` 保留首行);restoreToInput 统一编辑重发/发送失败/撤回排队三条还原路径;顺手修了发送后删草稿时 sessionId 可能已变化导致 draft.new 删不掉(draftKey 提前定格) ⑤测试:quote_test 13 例(线格式往返/真实 stub server 发送拼接/三条还原/草稿持久化/气泡/代码块工具条与横向滚动),message_actions_test 改验新工具条(输入栏需自己包 ListenableBuilder;忙态有常驻动画不能 pumpAndSettle)
- v1.2.45: 附件上传(文件)——①输入栏图片键改为「+」附件键(attach_button.dart),点开沿弧线弹出 相册/拍照/文件 三个悬浮按钮,与忙时发送键同一套菜单(抽出 radial_menu.dart:openRadialMenu/BrandDotButton,radial_send_button 改为复用,文案不变) ②文件选择用 file_selector(openFile,Android SAF 无需存储权限,web 走浏览器选择器),单文件≤15MiB(与服务端一致,超限 commandError 提示) ③Api.upload 改流式分块(_ProgressRequest 64KB,进度经 c.uploading ValueNotifier → PendingFileStrip 进度 chip),返回 Uploaded{path,size,name} ④消息格式:每个附件一行 `[附件] <绝对路径>` 跟在正文后(图片同样,旧消息裸图片路径仍可解析:models.parseAttachments/isImagePath/fileExt);发送失败 pendingFiles 与图片/正文一起还原 ⑤气泡:附件图片仍走 RemoteImage,其它文件渲染 FileCard(file_chip.fileIcon 按扩展名选图标),点开底部详情面板:复制服务器路径 / 下载或打开(url_launcher → /api/file) ⑥服务端 /api/upload 接受任意扩展名,文件名 safeUploadName(去路径与控制字符、空白→_、保留中文、≤120 带 ext),落盘 `<14位id>-<name>`,返回 {path,size,name};/api/file 服务任意上传文件(越界 404,image/* inline,其它 attachment; filename*=UTF-8''),MIME 表 uploadMime 在 lib.mjs 可单测 ⑦测试:server lib.test +2(safeUploadName/uploadMime),app attach_test 10 例(解析/拼接/失败还原/气泡/附件键菜单/发送键 ready)
- v1.2.25(未发版): 并发/一致性修复包——①客户端发送串行化(命令链+懒创建去重,懒创建窗口内第二条不再双开会话/乱序) ②SSE seq 快照同步协议(服务端盖 seq+hello/messages 带 lastSeq;客户端暂存+seq 门+半截消息标回 streaming;重连走 _syncSnapshot 替代旧 _reconcile) ③error/commandError 分离(命令失败不再误置 busy=false) ④服务端命令锁(cmdLock 串行 message/abort/queue-delete,锁内 abort 重排)+openSession 在途去重 ⑤stop 按 requeued 对齐 ⑥批量删除只移除成功项(sessions_sheet) ⑦live 会话 TTL 30min 回收 ⑧图片缓存字节预算 64MiB(key 含 serverUrl) ⑨task_done 带 name/cwd ⑩release.sh 两阶段化 ⑨个新回归测试(send_order/error_split/stop/reconcile_seq)
- v1.2.13: 折叠条布局调整:chips 贴左(FittedBox 加 alignment centerLeft,原为盒内居中),耗时贴右(移出 FittedBox,窄屏时 chips 等比缩、时间不缩),轮次删除(tail=dur,无 lastTs 时不显示;strip_icons_test 四处断言同步改)
- v1.1.x: 多服务器管理;工具命令/结果代码块化(全屏查看/按行截断 8行500字);时间轴文本折叠标签;一批健壮性修复(会话代际防抢写/队列重连/ApiException+GET重试/图片LRU降采样)
- v1.2.0–1.2.2: 工作区切换器(输入栏弹层:服务端派生最近目录+置顶持久化+运行中标记;行侧滑移除/隐藏、管理态批量操作,切换即恢复该目录上次会话)
- v1.2.12: ①工作区进入默认恢复最近活跃会话——load→applySettings(restoreLast:true),lastSession[cwd] 优先→/api/sessions 按修改时间取首条→空/失败落回空态(首条消息懒创建) ②折叠条重做:工作中图标轮廓变实+1.16放大脉冲(_Breath 700ms,FadeTransition>ScaleTransition>实心Icon,Transform 不参与布局零抖动;_filledOf 映射 outlined→filled);chips 紧凑(间距7/6/2)单行不换行(Wrap→FittedBox scaleDown,chevron/尾注同盒整行等比缩,窄屏不折行)

## 已知未做/可改进
- 代码块横向滚动(v1.2.54 发现,非本次引入):手指/鼠标从代码**文字**上起手的横向拖动不滚动代码块——SelectableText 的 TapAndHorizontalDragGestureRecognizer 赢了 arena(text_selection.dart onDragSelectionStart 对所有指针类型都接),只有从留白起手才滚;真机一直如此。要修可考虑未聚焦时暂不启用交互选择,或用 RawGesture 拦截
- ⚠️ pi SDK 的 AgentSession.dispose() 返回 undefined(非 promise),绝不能在返回值上链 .catch——TTL 回收器曾因此把进程崩死(2026-12-05 07:11 实崩,44be9610 修复);静态回归测试在 lib.test.mjs 扫描 index.mjs 禁止 dispose() 后直接链任何方法
- 服务端 `/api/workspaces` 已有 30s TTL 缓存+失效(index.mjs wsCache);GET messages 已做 simplify 增量缓存(createSimplifyCache,温路径 0.032ms/GET vs 全量 1.23ms),但仍是全历史扫描——真正的分页/分段加载未做
- 折叠条 ☁/💬 计数语义:用户已拍板不改(m00820「3. 不用改」)。
- 浏览器长列表已深测(5a,2026-12-05):真实 900+ 条会话渲染/展开/流式/粘底全部 OK,无控制台错误,CLS 0.00;顺带修了两个 bug——①stick=false(翻过历史)时切会话不重置贴底(chat_screen _lastSid 检测,v1.2.27 起就存在),②恢复期快照拉取失败(实测:跑 flutter test 饿死 Node 事件循环 ~58s,两次快照 10s 超时)后静默空 transcript 永不自愈——现带退避重试(chat_controller _scheduleResync,2/4/8…s,上限 6 次,snapshot_retry_test)。已知限制:合成滚轮/键盘事件进不了 CanvasKit,滚动流畅度仍靠人工验证+widget test。恢复期本机 CPU 饥饿仍可能让快照慢十几秒(重试自愈),属环境现象非代码缺陷
- 工具结果图片已回显(4,2026-12-05):服务端 GET /api/sessions/<id>/toolimg/<callId>/<idx> 按需从 jsonl 抽图(pickToolImage,mime 块优先否则魔数),simplifyMessage 的 toolResult 带 imgs 计数不内联字节;客户端 ToolItem.imgs+RemoteImage(toolImg:true) 走 64MiB 缓存,点击看大图。MCP/Skill 内页与目录浏览器已卡片化(5b,settings_screen _AssetListPage/CwdPicker)
- 长列表性能已优化(v1.2.27):chat_screen 结构签名门控+TranscriptView 自订阅,bubbles 块级指纹+widget 实例缓存+_blocks 结构签名短路——2000 条流式增量帧 20.7ms→3.5ms(perf_transcript_test 预算线 <6ms);进一步可缓存 KeyedSubtree 包装省 SliverList diff(收益 ~1ms,未做)
