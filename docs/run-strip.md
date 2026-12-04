# 折叠条(中间过程折叠条)设计理念

> 对应实现:`app/lib/widgets/bubbles.dart`(`_runStrip` / `_timeline` / `_blocks`)、
> `app/lib/widgets/chat_screen.dart`(`CollapseRunsPill`)、
> `app/lib/chat_controller.dart`(`RunStripAnchor` / `toggleRun`)。
> 测试:`app/test/strip_icons_test.dart`、`collapse_pill_test.dart`、`compact_mode_test.dart`、
> `reply_popup_test.dart`。

## 一句话理念

**过程是可折叠的脚注,答案是主角。** 条上一眼看清"这轮干了几件事、现在干到哪、花了多久";
想细看点开是扁平时间轴,看迷路了一键收回来。

## 分层模型

消息流按"轮"分组渲染,每轮三个层次:

```
用户消息(轮的开端)
折叠条   ← 一轮全部中间过程的摘要(默认状态)
答案气泡 ← 末轮正文,永远展开
```

归组规则只有一条:**全部轮次(含正在跑的末轮)都归折叠条,气泡只负责答案**。
末轮不单独出 meta 胶囊——若末轮带着自己的胶囊,胶囊生灭会带动整页跳动。

## 条上的信息 = 生命周期计数,不是内容截断

```
⌄ ☁×2  🧠×3  ⚧×5  ✕1  💬×2        3m12s
```

- ☁ 请求 = 已开始的轮数(一轮 = 一次 API 调用),等接口时再 +1
- 🧠 思考 = 段数(被工具/文本打断过几次,`thinkSegs`)
- ⚧ 工具 = 调用总数,**不分类**(bash/读写/搜索/MCP 全一个图标)——条上只看"调了几次、有没有在跑"
- ✕ 失败 = 出错工具数,红色恒显(`strong`)
- 💬 回复 = 出过正文的轮数
- 尾注 = 总耗时(用户消息 ts → 末轮 ts),贴右;未结束不显示

关键取舍:**次数全是"事件到了 +1"的一次性变化,条上没有任何随 delta 跳动的文字**。
流式期间条是静止的,唯一的动态是图标脉冲,零重建成本、零布局抖动。

## 状态用图标形变表达

工作中者的图标 **轮廓→实心 + 1.16 放大脉冲**(`_Breath`,700ms):
`FadeTransition > ScaleTransition > 实心 Icon`,同尺寸原地替换,宽度不变,
`Transform` 不参与布局 → 零抖动。等待接口时 ☁ 呼吸,详细模式从发送那一刻起
就有"在工作中"的归属(简洁模式下由呼吸点承担同样职责)。

## 展开态:扁平时间轴,不嵌套卡片

点条开合 `UserMsg.runOpen`。时间轴每轮依次铺 [思考行][工具行×N][文本行],
左侧节点圆 + 竖线贯穿,不再层层包卡片(早期嵌套卡片信息密度低、纵向爆炸)。
已收敛时末轮文本由答案气泡展示,时间轴里跳过;直播中则不跳。
失败工具自动展开红色标出,历史与实时显示统一。

## 深入过程后永远有"一键回家"

展开的时间轴滑出屏顶后,底部浮出"收起中间过程"胶囊(`CollapseRunsPill`):
任意滚动位置一键折叠全部展开态,并滚回**离视口最近**的那条折叠条。

技术要点(为什么存在 `RunStripAnchor`):
- ListView 懒加载,滑远后折叠条元素卸载,`GlobalKey.currentContext` 为 null,
  不能靠 `localToGlobal` 判断"条是否已滚过屏顶" → 每次回调把仍在视口附近的
  条位置刷进 anchor 缓存(`top` / `height`,列表坐标系)。
- 滚动/数据回调发生在本帧布局之前,`localToGlobal` 是旧几何 → 必须
  `addPostFrameCallback` 帧后再算。
- 折叠不改变折叠条自身的列表坐标 → 收起后直接 `animateTo(anchor.top)`。

## 其他设计决定

- **失败不折叠**:出错的工具/轮次保持展开、红色,错误不允许被折叠藏起来。
- **简洁模式**(`settings.compact`):折叠条与时间轴都不渲染,只有答案 + 呼吸点,
  "在工作中"的信号不中断。
- **窄屏适配**:chips 贴左进 `FittedBox(scaleDown, centerLeft)`,超宽才整组等比缩;
  耗时独立于 FittedBox 贴右,窄屏时 chips 缩、时间不缩。
- **性能**:分块描述对象(`_StripBlock` 等)轻量、每条 SSE 重建便宜,
  widget 在 itemBuilder 按需物化,屏外历史不跟着流式重建。

## 悬浮回复气泡(ReplyPopup):被埋掉的正文短暂浮出

中间轮的正文收进时间轴后完全不可见;长任务进行中,"刚落定的叙述"值得让用户
不经展开就看到(滚离贴底位置收到的回复尤其如此)。设计:气泡錨定在折叠条的
💬 图标上方、带下三角尖尖正对图标(LayerLink + `CompositedTransformFollower`),
tooltip 式而非底部浮卡——指哪弹哪,视线不用迁移。

触发(两个时机,事件驱动不逐字):
- **assistant 事件正文落定**(`chat_controller.dart` `_flashReply`):滚离时收到"回复到了";
- **`streamMsg()` 新轮开跑**:中间轮正文刚被埋掉,让它多停留几秒。

同一信号用 `replyFlashSeq` 单调递增标记,popup 侧自行裁量是否弹:
简洁模式 / 时间轴已开(内容本就可见)/ 末轮且贴底(`stick`,答案气泡正在视口里)
不弹;折叠条不在视口(含贴视口顶,泡向上放不下)不弹。

交互与生命周期:
- 点气泡 → 展开该轮时间轴(`toggleRun`)并 `animateTo(anchor.top)` 滚回折叠条;
- 5s 自动淡出(180ms 透明度+缩放),点空白处即收(GestureDetector translucent,不挡列表滚动);
- 时间轴开着或条滚出视口时,持续校验主动收泡。

实现注意:
- 条几何读 `RunStripAnchor` 缓存坐标(同胶囊,见上节懒加载坑);
- `_check` 在**帧外**收到通知时 `addPostFrameCallback` 不会执行(无帧被调度,
  测试环境/空闲时刻都会踩)→ 先判 `schedulerPhase == idle` 则 `ensureVisualUpdate()`;
- OverlayEntry 排 rootOverlay,不随列表滚动重建;泡水平偏移取 💬 图标宽一半对准中心
  (`replyIconKey`,图标可能被 FittedBox 缩过,用实测尺寸)。

## 待澄清(遗留)

☁/💬 计数语义用户曾觉得"不对"但未说明预期(☁=轮数、💬=出过正文轮数,
链路已核查无重复计数),等用户澄清后再调。
