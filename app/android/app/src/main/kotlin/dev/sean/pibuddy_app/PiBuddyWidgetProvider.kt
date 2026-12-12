package dev.sean.pibuddy_app

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.os.SystemClock
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.widget.RemoteViews
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors

/**
 * PiBuddy 桌面小组件(4×2 紧凑卡 / 4×3+ 任务合流列表,适配 OriginOS 原子风格)。
 * 支持:
 * - 实时展示待决策卡(最高优先)、AI 运行中、空闲/未读/最近任务流、离线状态;
 * - 4×3/4×4 大尺寸卡片自动展示「待决策 → 运行中 → 最近会话」统一任务流,消灭大卡留白,
 *   有决策卡时其它会话以列表排在决策卡下方;
 * - 桌面直接点选决策卡选项(经 exported=false 的 WidgetActionReceiver 提交 ui_response);
 *   运行中的单会话卡带「停止」按钮(二次确认后 abort);
 * - 顶栏「+」按钮秒开原生派活浮层 QuickPromptActivity(不冷启动 Flutter 引擎);
 * - 运行中/待决策/空闲期间通过 AlarmManager 轻量轮询(亮屏 30s、息屏 150s、空闲 15 分钟),不依赖 App 进程常驻;
 * - 掉线后保留掉线前的内容并说明原因(地址错 / 服务没起 / Token 失效 / 版本过旧),原生按阶梯自动重连(4s → 5m);
 * - App 进程不在时,由轮询补「任务完成 / 新决策卡」通知与未读计数;
 * - 开机完成与覆盖安装后自动重绘并拉取(系统此时不会再按 updatePeriodMillis 排期)。
 */
class PiBuddyWidgetProvider : AppWidgetProvider() {

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        val state = WidgetStore.loadState(context)
        for (id in appWidgetIds) {
            try {
                appWidgetManager.updateAppWidget(id, buildViews(context, state, id))
            } catch (e: Throwable) {
                // 单个实例渲染失败不能拖累其它实例,更不能让进程崩溃(各 ROM 对 RemoteViews 的限制不同)
                WidgetStore.diag(context, "小组件 #$id 更新渲染异常 ${e.javaClass.name}: ${e.message}")
            }
        }
        notifyListChangedIfNeeded(context, appWidgetManager, appWidgetIds, state)
        scheduleFollowUpAlarm(context, state)

        val cfg = WidgetStore.loadConfig(context)
        if (cfg.configured) {
            val pending = goAsync()
            runAsync(context, pending) {
                refreshFromServer(context, silentOffline = true)
            }
        }
    }

    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle,
    ) {
        // 用户拖拽调整卡片尺寸(4×2 ↔ 4×4):立即按新尺寸重绘单卡或合流列表
        val state = WidgetStore.loadState(context)
        try {
            appWidgetManager.updateAppWidget(appWidgetId, buildViews(context, state, appWidgetId))
        } catch (e: Throwable) {
            WidgetStore.diag(context, "小组件 #$appWidgetId 尺寸变化渲染异常 ${e.javaClass.name}: ${e.message}")
        }
        notifyListChangedIfNeeded(context, appWidgetManager, intArrayOf(appWidgetId), state)
    }

    override fun onDisabled(context: Context) {
        cancelFollowUpAlarm(context)
    }

    /** 列表区形态:无列表 / 4×2 并发运行列表 / 大卡空闲任务流 / 大卡运行焦点下方其它会话 / 决策卡下方其它会话 */
    private enum class ListMode { NONE, RUNNING, UNIFIED, BESIDE_RUNNING, BESIDE_ASK }

    companion object {
        /** 4×3/4×4 大卡最小高度阈值(dp):OriginOS 4×2 高格约 224dp,250dp 确保 4×2 走焦点单卡、4×3(336dp)+ 走焦点+任务流 */
        private const val LARGE_MIN_HEIGHT_DP = 250
        /** AOSP 紧凑 4×2 高度上限(dp):约 110dp,空间极紧,决策卡保持单行横排 */
        private const val COMPACT_MAX_HEIGHT_DP = 155
        /** 轮询间隔:亮屏 30s(盯着桌面看进度,完成/决策卡最坏晚半分钟),息屏 150s(Doze 下还会被压到维护窗口) */
        private const val POLL_SCREEN_ON_MS = 30_000L
        private const val POLL_SCREEN_OFF_MS = 150_000L
        /** 空闲慢轮询:在网页端/本机别处发起的任务也能自己出现,不必打开 App */
        private const val IDLE_POLL_MS = 900_000L
        /** 亮屏/解锁时快照超过这个时长才真的去拉取 */
        private const val SCREEN_ON_STALE_MS = 60_000L
        /** 「停止」二次确认窗口:首次点变「确认停止?」,超过窗口自动还原 */
        private const val ABORT_CONFIRM_WINDOW_MS = 8_000L
        private const val ALARM_REQ_CODE = 5001

        private val executor = Executors.newSingleThreadExecutor()

        /** 最近一次重绘是否带横幅:核实刷新失败时也要把横幅清掉,不让「已选择 ✓」之类永久停留 */
        @Volatile
        private var bannerShown = false

        /** 当前桌面上已放置的小组件数量 */
        fun widgetCount(context: Context): Int {
            val mgr = AppWidgetManager.getInstance(context)
            return mgr.getAppWidgetIds(ComponentName(context, PiBuddyWidgetProvider::class.java)).size
        }

        /** 桌面上是否放置了至少一个本组件实例 */
        fun hasWidgets(context: Context): Boolean = widgetCount(context) > 0

        /** 请求系统将小组件固定到桌面(Android 8+;部分国产 ROM 对未上架应用会静默忽略) */
        fun requestPin(context: Context): Pair<Boolean, Boolean> {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false to false
            val mgr = AppWidgetManager.getInstance(context)
            if (!mgr.isRequestPinAppWidgetSupported) return false to false
            val provider = ComponentName(context, PiBuddyWidgetProvider::class.java)
            val ok = try {
                mgr.requestPinAppWidget(provider, null, null)
            } catch (_: Throwable) {
                false
            }
            return true to ok
        }

        fun updateAll(context: Context) {
            if (!hasWidgets(context)) {
                cancelFollowUpAlarm(context)
                return
            }
            val state = WidgetStore.loadState(context)
            renderAll(context, state)
        }

        /** 广播异步任务封装:单线程串行,pending.finish() 始终兜底防广播超时异常;
         *  任务抛异常时记入诊断并按当前快照重绘,避免「刷新中…」这类横幅永久卡住 */
        fun runAsync(context: Context, pending: BroadcastReceiver.PendingResult, block: () -> Unit) {
            executor.execute {
                try {
                    block()
                } catch (e: Throwable) {
                    WidgetStore.diag(context, "后台任务异常 ${e.javaClass.name}: ${e.message}")
                    try {
                        renderAll(context, WidgetStore.loadState(context))
                    } catch (_: Throwable) {}
                } finally {
                    try {
                        pending.finish()
                    } catch (_: Throwable) {}
                }
            }
        }

        /**
         * App 前台推送的快照只描述「当前会话」:与本地已知的并发/最近列表合并后立即重绘,
         * 再后台向服务端拉一次真实快照对齐(通过 stateGen 拦截慢速旧结果反写覆盖)。
         */
        fun syncFromApp(context: Context, rawJson: String) {
            val prev = WidgetStore.loadState(context)
            val incoming = WidgetStore.decodeState(rawJson) ?: return
            // App 报「离线」只说明它自己的事件流断了(息屏后省电断网/进程被冻结最常见),不代表服务端不可达:
            // 保留现有卡片,由小组件独立探测;探测也失败才标「未连接」并进入自动重连
            if (incoming.status == "offline" && prev.status != "offline" && prev.status != "unconfigured") {
                refreshFromServerInBackground(context, markOfflineOnFailure = true)
                return
            }
            val merged = WidgetStore.mergeFromApp(prev, incoming)
            WidgetStore.saveState(context, merged) // 没放小组件也落盘,后续添加时 onUpdate 直接有最新态
            if (!hasWidgets(context)) return
            renderAll(context, merged)
            refreshFromServerInBackground(context)
        }

        /** App 切到后台时向服务端对齐一次最新快照(无小组件则跳过) */
        fun refreshIfHasWidgets(context: Context) {
            if (!hasWidgets(context)) return
            refreshFromServerInBackground(context)
        }

        fun renderAllWithBanner(context: Context, state: WidgetState, banner: String) {
            renderAll(context, state, banner = banner)
        }

        /** 带横幅重绘后安排一次「核实刷新」:不等下一轮轮询,最迟 [delayMs] 后向服务端对齐并清掉横幅 */
        fun scheduleVerifyRefresh(context: Context, delayMs: Long) {
            // 已有更早的核实在排队就不往后推
            if (WidgetStore.verifyInMs(context) <= delayMs) return
            WidgetStore.setVerifyAt(context, SystemClock.elapsedRealtime() + delayMs)
            scheduleFollowUpAlarm(context, WidgetStore.loadState(context))
        }

        /** 横幅还挂着时按当前快照重绘一次把它清掉(拉取失败、拿不到新快照时用) */
        fun clearBannerIfShown(context: Context) {
            if (!bannerShown) return
            bannerShown = false
            try {
                renderAll(context, WidgetStore.loadState(context))
            } catch (_: Throwable) {}
        }

        fun renderAll(context: Context, state: WidgetState, banner: String? = null) {
            val mgr = AppWidgetManager.getInstance(context)
            val ids = mgr.getAppWidgetIds(ComponentName(context, PiBuddyWidgetProvider::class.java))
            if (ids.isEmpty()) {
                cancelFollowUpAlarm(context)
                return
            }
            bannerShown = !banner.isNullOrBlank()
            for (id in ids) {
                try {
                    mgr.updateAppWidget(id, buildViews(context, state, id, banner))
                } catch (e: Throwable) {
                    WidgetStore.diag(context, "小组件 #$id 渲染异常 ${e.javaClass.name}: ${e.message}")
                }
            }
            notifyListChangedIfNeeded(context, mgr, ids, state)
            scheduleFollowUpAlarm(context, state)
        }

        /**
         * 同步拉取服务端最新态并重绘(供广播后台线程调用)。
         * 返回 true 表示拉取成功(或已被更新的本地推送取代无需覆盖);false 表示网络失败。
         */
        fun refreshFromServer(context: Context, silentOffline: Boolean): Boolean {
            val cfg = WidgetStore.loadConfig(context)
            val prev = WidgetStore.loadState(context)
            if (!cfg.configured) {
                updateAll(context)
                return false
            }
            val gen = WidgetStore.currentGen()
            val next = WidgetClient.fetchStatus(cfg, prev)
            if (next != null) {
                WidgetStore.resetOfflineRetry(context)
                val reconciled = reconcileEdges(context, prev, next)
                if (WidgetStore.saveStateIfGenMatches(context, gen, reconciled)) {
                    renderAll(context, reconciled)
                } else {
                    clearBannerIfShown(context)
                }
                return true
            }
            if (prev.status != "offline") {
                // 离线重连链路里每跳都失败是预期的,只在首次掉线时记一条
                WidgetStore.diag(context, "拉取失败 ${WidgetClient.lastError}")
            }
            if (!silentOffline) {
                val offline = offlineOf(prev)
                if (WidgetStore.saveStateIfGenMatches(context, gen, offline)) {
                    renderAll(context, offline)
                }
            } else {
                // 静默失败也要续排下一轮,否则一次网络抖动就把轮询/重连链条掐断,卡片停在旧状态
                scheduleFollowUpAlarm(context, prev)
            }
            return false
        }

        /**
         * 运行中/待决策/空闲时安排轻量 Alarm 刷新,App 进程被杀后也能自动刷新完成态与倒计时(间隔随亮灭屏切换);
         * 离线时按阶梯自动重连(息屏期间被系统推迟的闹钟在亮屏后立即触发,卡片自己恢复);
         * 空闲降到 15 分钟一次,未配置或桌面上无小组件时立即撤掉 Alarm。
         * 有「核实刷新」在排队时提前到它的时刻。
         */
        fun scheduleFollowUpAlarm(context: Context, state: WidgetState) {
            val base = pollIntervalMs(context)
            val delayMs = when (state.status) {
                "running" -> base
                "offline" -> WidgetStore.offlineRetryDelayMs(context)
                "ask" -> {
                    val now = System.currentTimeMillis()
                    val deadline = state.ask?.deadline
                    if (deadline != null && deadline > now && deadline - now < base) {
                        (deadline - now + 1_500L).coerceAtLeast(3_000L)
                    } else {
                        base
                    }
                }
                "idle" -> IDLE_POLL_MS
                else -> {
                    cancelFollowUpAlarm(context)
                    return
                }
            }
            if (!hasWidgets(context)) {
                cancelFollowUpAlarm(context)
                return
            }
            val finalDelay = minOf(delayMs, WidgetStore.verifyInMs(context)).coerceAtLeast(1_000L)
            val am = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return
            val triggerAt = SystemClock.elapsedRealtime() + finalDelay
            val pi = alarmPendingIntent(context)
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    am.setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, triggerAt, pi)
                } else {
                    am.set(AlarmManager.ELAPSED_REALTIME_WAKEUP, triggerAt, pi)
                }
            } catch (_: Throwable) {}
        }

        /** 当前轮询间隔:亮屏 30s、息屏 150s。每次排闹钟时重新评估,亮/灭屏后在下一跳收敛 */
        private fun pollIntervalMs(context: Context): Long {
            val interactive = try {
                (context.getSystemService(Context.POWER_SERVICE) as? PowerManager)?.isInteractive == true
            } catch (_: Throwable) {
                true
            }
            return if (interactive) POLL_SCREEN_ON_MS else POLL_SCREEN_OFF_MS
        }

        /**
         * 亮屏/解锁(App 进程存活时经 MainActivity 的动态广播):快照超过 1 分钟才拉取,并把闹钟切到亮屏节奏;
         * App 进程不在时收不到该广播,由息屏节奏的下一跳轮询兜底。
         */
        fun onScreenOn(context: Context) {
            if (!hasWidgets(context)) return
            val cfg = WidgetStore.loadConfig(context)
            if (!cfg.configured) return
            val state = WidgetStore.loadState(context)
            if (System.currentTimeMillis() - state.updatedAt > SCREEN_ON_STALE_MS) {
                refreshFromServerInBackground(context)
            } else {
                scheduleFollowUpAlarm(context, state)
            }
        }

        /** 开机完成 / 覆盖安装:重绘缓存快照并拉取一次(系统此时不会再按 updatePeriodMillis 排期) */
        fun onSystemStart(context: Context, reason: String, pending: BroadcastReceiver.PendingResult) {
            WidgetStore.diag(context, "系统事件 $reason")
            updateAll(context)
            val cfg = WidgetStore.loadConfig(context)
            runAsync(context, pending) {
                if (cfg.configured && hasWidgets(context)) {
                    refreshFromServer(context, silentOffline = true)
                }
            }
        }

        fun cancelFollowUpAlarm(context: Context) {
            val am = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return
            try {
                am.cancel(alarmPendingIntent(context))
            } catch (_: Throwable) {}
        }

        private fun alarmPendingIntent(context: Context): PendingIntent {
            val intent = Intent(context, WidgetActionReceiver::class.java).apply {
                action = WidgetActionReceiver.ACTION_ALARM_POLL
            }
            return PendingIntent.getBroadcast(
                context,
                ALARM_REQ_CODE,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        }

        /**
         * 后台拉取服务端真实快照对齐。探测失败时:运行中/待决策续排下一轮轮询;
         * [markOfflineOnFailure](App 报离线后的核实探测)才把卡片标成「未连接」并进入自动重连。
         */
        private fun refreshFromServerInBackground(context: Context, markOfflineOnFailure: Boolean = false) {
            val cfg = WidgetStore.loadConfig(context)
            if (!cfg.configured) return
            val gen = WidgetStore.currentGen()
            executor.execute {
                val cur = WidgetStore.loadState(context)
                val next = WidgetClient.fetchStatus(cfg, cur)
                if (next == null) {
                    if (markOfflineOnFailure) {
                        WidgetStore.diag(context, "离线核实失败 ${WidgetClient.lastError}")
                        val offline = offlineOf(cur)
                        // 期间若 App 已重连并写入更新的快照(stateGen 递增),不覆盖
                        if (WidgetStore.saveStateIfGenMatches(context, gen, offline)) {
                            renderAll(context, offline)
                        }
                    } else {
                        scheduleFollowUpAlarm(context, cur)
                    }
                    return@execute
                }
                WidgetStore.resetOfflineRetry(context)
                val reconciled = reconcileEdges(context, cur, next)
                // 期间若 App 又写入更新的快照(stateGen 递增),丢弃本次旧拉取,防 running 闪回 idle
                if (WidgetStore.saveStateIfGenMatches(context, gen, reconciled)) {
                    renderAll(context, reconciled)
                }
            }
        }

        /** 标记离线:记下掉线前的形态与原因,离线卡片据此保留内容并给出可行动的提示 */
        private fun offlineOf(prev: WidgetState): WidgetState {
            val f = WidgetClient.lastFailure
            return prev.copy(
                status = "offline",
                offlineFrom = if (prev.status != "offline") prev.status else prev.offlineFrom,
                offlineReason = f?.detail ?: "",
                offlineKind = f?.kind?.name ?: "",
                updatedAt = System.currentTimeMillis(),
            )
        }

        /**
         * 服务端快照落盘前的边沿检测:哪些会话刚收尾、哪些决策卡新出现。
         * App 进程不在时没人替它记未读/弹通知,由这里补上;App 活着时未读以它的账本为准,
         * 前台时通知也由它经 SSE 自己弹(这里只去重,不重复打扰)。
         */
        private fun reconcileEdges(context: Context, prev: WidgetState, next: WidgetState): WidgetState {
            val appAlive = MainActivity.isAlive
            val appForeground = MainActivity.isForeground
            var unread = next.unreadCount

            // 刚收尾:上一轮还在运行、这次进了最近列表
            val nowRunningIds = next.runningSessions.mapNotNull { it.id.ifBlank { null } }.toSet()
            for (r in prev.runningSessions) {
                if (r.id.isBlank() || r.id in nowRunningIds) continue
                val settled = next.recentSessions.firstOrNull { it.id == r.id } ?: continue
                if (settled.updatedAt <= 0L) continue
                if (!WidgetStore.markDoneSeenIfNew(context, r.id, settled.updatedAt)) continue
                if (!appAlive) unread += 1
                if (!appForeground) AskNotifier.showDone(context, settled)
            }

            // 新决策卡:App 不在前台时补一条可直接选项的通知
            for (a in next.asks) {
                val known = prev.asks.any { it.sid == a.sid && it.reqId == a.reqId } ||
                    (prev.ask?.let { it.sid == a.sid && it.reqId == a.reqId } == true)
                if (known || appForeground) continue
                // App 在后台时它自己会经 SSE 弹同一条通知并先登记;这里登记不上就说明已弹过,不再重复打扰
                if (!WidgetStore.markAskSeenIfNew(context, a.sid, a.reqId)) continue
                AskNotifier.showAsk(
                    context,
                    a.sid,
                    a.reqId,
                    a.title,
                    a.hint,
                    a.cwd,
                    a.path,
                    a.options,
                    a.recommended,
                )
            }
            // 已解决的决策卡:该会话没有后续卡时撤掉它的通知
            for (a in prev.asks) {
                if (next.asks.none { it.sid == a.sid }) AskNotifier.cancelAsk(context, a.sid)
            }
            return if (unread != next.unreadCount) next.copy(unreadCount = unread) else next
        }

        private fun widgetHeightDp(context: Context, appWidgetId: Int): Int {
            val opts = try {
                AppWidgetManager.getInstance(context).getAppWidgetOptions(appWidgetId)
            } catch (_: Throwable) {
                return 0
            }
            return opts.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 0)
        }

        private fun isLargeWidget(context: Context, appWidgetId: Int): Boolean =
            widgetHeightDp(context, appWidgetId) >= LARGE_MIN_HEIGHT_DP

        private fun isCompactWidget(context: Context, appWidgetId: Int): Boolean {
            val h = widgetHeightDp(context, appWidgetId)
            return h in 1 until COMPACT_MAX_HEIGHT_DP
        }

        /**
         * 计算某小组件实例的列表形态与条目:
         * - 决策卡:4×2 走单卡;4×3/4×4 大卡把其它会话(其它决策卡 / 运行中 / 最近)排在决策卡下方;
         * - 离线 / 未配置:走单卡形态;
         * - 4×3/4×4 大卡运行中:顶部保留焦点运行任务(含实时工具/计时/停止钮),下方排其它运行与最近会话;
         * - 4×3/4×4 大卡空闲:展示最近会话合流列表(至少 1 条即显示,消灭大卡留白);
         * - 4×2 小卡:仅在 2 个以上并发运行会话时展示运行列表。
         */
        private fun listModeFor(
            context: Context,
            appWidgetId: Int,
            state: WidgetState,
        ): Pair<ListMode, List<WidgetSessionState>> {
            val ask = state.ask
            if (state.status == "ask" && ask != null) {
                if (!isLargeWidget(context, appWidgetId)) return ListMode.NONE to emptyList()
                val beside = WidgetStore.itemsBesideAsk(state, ask)
                return if (beside.isNotEmpty()) ListMode.BESIDE_ASK to beside else ListMode.NONE to emptyList()
            }
            if (state.status == "unconfigured" || state.status == "offline") return ListMode.NONE to emptyList()
            if (isLargeWidget(context, appWidgetId)) {
                if (state.status == "running") {
                    val primarySid = state.runningSessions.firstOrNull()?.id?.ifBlank { null } ?: state.sessionId
                    val beside = WidgetStore.itemsBesideRunning(state, primarySid)
                    return if (beside.isNotEmpty()) ListMode.BESIDE_RUNNING to beside else ListMode.NONE to emptyList()
                }
                val unified = WidgetStore.unifiedTaskItems(state)
                if (unified.isNotEmpty()) return ListMode.UNIFIED to unified
                return ListMode.NONE to emptyList()
            }
            if (state.status == "running" && state.runningSessions.size > 1) {
                return ListMode.RUNNING to state.runningSessions
            }
            return ListMode.NONE to emptyList()
        }

        private fun notifyListChangedIfNeeded(
            context: Context,
            mgr: AppWidgetManager,
            ids: IntArray,
            state: WidgetState,
        ) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) return
            val listIds = ids.filter { listModeFor(context, it, state).first != ListMode.NONE }.toIntArray()
            if (listIds.isNotEmpty()) {
                @Suppress("DEPRECATION")
                mgr.notifyAppWidgetViewDataChanged(listIds, R.id.widget_running_list)
            }
        }

        private fun buildViews(
            context: Context,
            state: WidgetState,
            appWidgetId: Int,
            banner: String? = null,
        ): RemoteViews {
            val rv = RemoteViews(context.packageName, R.layout.widget_pibuddy)

            // 掉线不清空卡片:有旧内容时按掉线前的形态渲染,最后再叠加「未连接」样式
            val offline = state.status == "offline"
            val keepContent = offline &&
                state.offlineFrom in setOf("ask", "running", "idle") &&
                WidgetStore.hasOfflineContent(state)
            val st = if (keepContent) state.copy(status = state.offlineFrom) else state
            val large = isLargeWidget(context, appWidgetId)
            val compact = isCompactWidget(context, appWidgetId)
            val now = System.currentTimeMillis()

            // 顶栏「+」原生秒开派活浮层
            val addIntent = Intent(context, QuickPromptActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
                putExtra(QuickPromptActivity.EXTRA_CWD, state.cwd)
            }
            val addPi = PendingIntent.getActivity(
                context,
                1002,
                addIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            rv.setOnClickPendingIntent(R.id.widget_quick_add, addPi)

            // 刷新钮(指向 exported=false 的内部接收器)
            val refreshIntent = Intent(context, WidgetActionReceiver::class.java).apply {
                action = WidgetActionReceiver.ACTION_REFRESH
            }
            val refreshPi = PendingIntent.getBroadcast(
                context,
                1001,
                refreshIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            rv.setOnClickPendingIntent(R.id.widget_refresh, refreshPi)

            // 卡片主体直跳(优先跳决策卡/运行中会话,其余直接进 App)
            val openPi = buildOpenPendingIntent(context, st)
            val launcherPi = buildLauncherPendingIntent(context)
            rv.setOnClickPendingIntent(R.id.widget_body, openPi)
            rv.setOnClickPendingIntent(R.id.widget_header, openPi)
            rv.setOnClickPendingIntent(R.id.widget_footer, openPi)
            rv.setOnClickPendingIntent(R.id.widget_banner, openPi)

            val (mode, listItems) = listModeFor(context, appWidgetId, st)
            val listMode = mode != ListMode.NONE
            // 列表是中区的一个子视图:纯列表形态收起标题区,焦点+列表形态保留顶部焦点区
            rv.setViewVisibility(R.id.widget_body, View.VISIBLE)
            rv.setViewVisibility(R.id.widget_running_list, if (listMode) View.VISIBLE else View.GONE)
            val titleGone = mode == ListMode.RUNNING || mode == ListMode.UNIFIED
            val besideMode = mode == ListMode.BESIDE_ASK || mode == ListMode.BESIDE_RUNNING
            rv.setViewVisibility(R.id.widget_title, if (titleGone) View.GONE else View.VISIBLE)
            if (titleGone) rv.setViewVisibility(R.id.widget_subtitle, View.GONE)
            // RemoteViews 是在桌面已有的视图上 reapply:本轮没显式设置的属性会沿用上一轮的值,
            // 所以所有会随状态切换的属性每轮都要复位(透明度/停止钮/工具胶囊/纵向选项/计时器/标题区位置与行数)
            rv.setFloat(R.id.widget_body, "setAlpha", 1f)
            rv.setViewVisibility(R.id.widget_action2, View.GONE)
            rv.setViewVisibility(R.id.widget_tool_pill, View.GONE)
            rv.setViewVisibility(R.id.widget_options_stack, View.GONE)
            rv.setViewVisibility(R.id.widget_options, View.GONE)
            rv.setViewVisibility(R.id.widget_opt_reply, View.GONE)
            stopChrono(rv, R.id.widget_badge_chrono)
            stopChrono(rv, R.id.widget_chrono)
            rv.setInt(
                R.id.widget_body,
                "setGravity",
                if (titleGone || besideMode) Gravity.TOP else Gravity.CENTER_VERTICAL,
            )
            rv.setInt(R.id.widget_title, "setMaxLines", if (besideMode || compact) 1 else 2)
            rv.setInt(R.id.widget_subtitle, "setMaxLines", if (besideMode || compact) 1 else 2)
            if (listMode) bindSessionList(context, rv, mode, listItems, appWidgetId)

            // 按状态切换语义卡片底板、状态徽章与运行微光条
            val cardBgRes: Int
            val badgeBgRes: Int
            val dotRes: Int
            val statusText: String
            val statusColor: Int
            when (st.status) {
                "ask" -> {
                    cardBgRes = R.drawable.widget_bg_ask
                    badgeBgRes = R.drawable.widget_badge_ask
                    dotRes = R.drawable.widget_dot_ask
                    statusText = if (st.askCount > 1) "待决策 · ${st.askCount}" else "待决策"
                    statusColor = context.getColor(R.color.widget_status_ask)
                }
                "running" -> {
                    cardBgRes = R.drawable.widget_bg_running
                    badgeBgRes = R.drawable.widget_badge_running
                    dotRes = R.drawable.widget_dot_running
                    statusText = if (st.runningCount > 1) "运行中 · ${st.runningCount}" else "运行中"
                    statusColor = context.getColor(R.color.widget_status_running)
                }
                "idle" -> {
                    cardBgRes = R.drawable.widget_bg
                    badgeBgRes = R.drawable.widget_badge_idle
                    dotRes = R.drawable.widget_dot_idle
                    statusText = if (st.unreadCount > 0) "已完成 · ${st.unreadCount}" else "在线就绪"
                    statusColor = context.getColor(R.color.widget_status_idle)
                }
                "unconfigured" -> {
                    cardBgRes = R.drawable.widget_bg
                    badgeBgRes = R.drawable.widget_badge_offline
                    dotRes = R.drawable.widget_dot_offline
                    statusText = "未配置"
                    statusColor = context.getColor(R.color.widget_status_offline)
                }
                else -> {
                    cardBgRes = R.drawable.widget_bg
                    badgeBgRes = R.drawable.widget_badge_offline
                    dotRes = R.drawable.widget_dot_offline
                    statusText = "未连接"
                    statusColor = context.getColor(R.color.widget_status_offline)
                }
            }
            rv.setInt(android.R.id.background, "setBackgroundResource", cardBgRes)
            rv.setInt(R.id.widget_status_badge, "setBackgroundResource", badgeBgRes)
            rv.setImageViewResource(R.id.widget_dot, dotRes)
            rv.setTextViewText(R.id.widget_status, statusText)
            rv.setTextColor(R.id.widget_status, statusColor)
            rv.setViewVisibility(
                R.id.widget_running_bar,
                if (st.status == "running") View.VISIBLE else View.GONE,
            )

            rv.setTextViewText(R.id.widget_scope, buildScopeText(st, listItems))

            val timeLabel = formatTime(st.updatedAt)
            val clockLabel = clockTime(st.updatedAt)
            val ask = st.ask
            if (st.status == "ask" && ask != null) {
                val quickAskPi = buildQuickAskPendingIntent(context, ask)
                val hasCountdown = !offline && ask.deadline != null && ask.deadline > now
                if (hasCountdown) {
                    startCountDownChrono(rv, R.id.widget_badge_chrono, ask.deadline!! - now)
                }

                val useStack = ask.options.isNotEmpty() && ask.reqId.isNotBlank() &&
                    shouldStackAskOptions(ask, large, compact)
                rv.setTextViewText(R.id.widget_title, ask.title.ifBlank { "等待你的选择" })
                if (useStack && !large) {
                    // 4×2 纵向选项时标题收成 1 行、省略重复副标题,把空间完整让给不截断的选项胶囊
                    rv.setInt(R.id.widget_title, "setMaxLines", 1)
                    rv.setInt(R.id.widget_body, "setGravity", Gravity.TOP)
                    val compactHint = ask.hint.takeIf { it.isNotBlank() && ask.options.size <= 2 }
                    if (compactHint != null) {
                        rv.setViewVisibility(R.id.widget_subtitle, View.VISIBLE)
                        rv.setInt(R.id.widget_subtitle, "setMaxLines", 1)
                        rv.setTextViewText(R.id.widget_subtitle, compactHint)
                    } else {
                        rv.setViewVisibility(R.id.widget_subtitle, View.GONE)
                    }
                } else {
                    val askSub = buildAskHint(ask, st.askCount, hasBadgeChrono = hasCountdown)
                    if (askSub != null) {
                        rv.setViewVisibility(R.id.widget_subtitle, View.VISIBLE)
                        rv.setTextViewText(R.id.widget_subtitle, askSub)
                    } else {
                        rv.setViewVisibility(R.id.widget_subtitle, View.GONE)
                    }
                }

                if (!banner.isNullOrBlank()) {
                    rv.setViewVisibility(R.id.widget_options, View.GONE)
                    rv.setViewVisibility(R.id.widget_options_stack, View.GONE)
                    rv.setViewVisibility(R.id.widget_footer, View.GONE)
                    rv.setViewVisibility(R.id.widget_banner, View.VISIBLE)
                    rv.setTextViewText(R.id.widget_banner, banner)
                } else if (useStack) {
                    rv.setViewVisibility(R.id.widget_banner, View.GONE)
                    rv.setViewVisibility(R.id.widget_options, View.GONE)
                    rv.setViewVisibility(R.id.widget_options_stack, View.VISIBLE)
                    bindAskStackOptions(context, rv, ask, quickAskPi)
                    if (large) {
                        rv.setViewVisibility(R.id.widget_footer, View.VISIBLE)
                        val footMeta = when {
                            hasCountdown -> "倒计时结束将自动选推荐"
                            st.askCount > 1 -> "另有 ${st.askCount - 1} 张决策卡排队"
                            ask.options.size > 3 -> "共 ${ask.options.size} 个选项 · 可自定义回复"
                            else -> "点选立即生效 · 可自定义回复"
                        }
                        rv.setTextViewText(R.id.widget_meta, footMeta)
                        bindFooterAction(
                            context,
                            rv,
                            R.id.widget_action,
                            if (ask.options.size > 3) "全部 / 回复" else "自定义回复",
                            highlighted = false,
                            pi = quickAskPi,
                        )
                    } else {
                        // 4×2 堆叠 2 个长选项时收起底栏避免纵向裁切,点标题区秒开原生回复浮层
                        rv.setViewVisibility(R.id.widget_footer, View.GONE)
                        rv.setOnClickPendingIntent(R.id.widget_body, quickAskPi)
                    }
                } else if (ask.options.isNotEmpty() && ask.reqId.isNotBlank()) {
                    rv.setViewVisibility(R.id.widget_banner, View.GONE)
                    rv.setViewVisibility(R.id.widget_footer, View.GONE)
                    rv.setViewVisibility(R.id.widget_options_stack, View.GONE)
                    rv.setViewVisibility(R.id.widget_options, View.VISIBLE)
                    rv.setOnClickPendingIntent(R.id.widget_body, quickAskPi)
                    bindAskOptions(context, rv, ask, compact, quickAskPi)
                } else {
                    rv.setViewVisibility(R.id.widget_banner, View.GONE)
                    rv.setViewVisibility(R.id.widget_options, View.GONE)
                    rv.setViewVisibility(R.id.widget_options_stack, View.GONE)
                    rv.setViewVisibility(R.id.widget_footer, View.VISIBLE)
                    rv.setTextViewText(
                        R.id.widget_meta,
                        if (timeLabel.isNotEmpty()) "点击查看完整选项 · $timeLabel" else "点击查看完整选项",
                    )
                    bindFooterAction(context, rv, R.id.widget_action, "去选择 →", highlighted = true, pi = openPi)
                }
            } else {
                rv.setViewVisibility(R.id.widget_options, View.GONE)
                rv.setViewVisibility(R.id.widget_options_stack, View.GONE)
                if (!titleGone) rv.setViewVisibility(R.id.widget_subtitle, View.VISIBLE)
                if (!banner.isNullOrBlank()) {
                    rv.setViewVisibility(R.id.widget_footer, View.GONE)
                    rv.setViewVisibility(R.id.widget_banner, View.VISIBLE)
                    rv.setTextViewText(R.id.widget_banner, banner)
                } else {
                    rv.setViewVisibility(R.id.widget_banner, View.GONE)
                    rv.setViewVisibility(R.id.widget_footer, View.VISIBLE)
                }

                if (mode == ListMode.RUNNING || mode == ListMode.UNIFIED) {
                    val runNum = listItems.count { it.kind == WidgetSessionState.KIND_RUNNING }
                    val summaryMeta = when {
                        runNum > 0 && listItems.size > runNum -> "$runNum 运行中 · 共 ${listItems.size} 条会话"
                        runNum > 0 -> "$runNum 个会话运行中"
                        st.unreadCount > 0 -> "${st.unreadCount} 条未读 · 最近 ${listItems.size} 条会话"
                        else -> "最近 ${listItems.size} 条会话"
                    }
                    rv.setTextViewText(
                        R.id.widget_meta,
                        if (timeLabel.isNotEmpty()) "$summaryMeta · $timeLabel" else summaryMeta,
                    )
                    bindFooterAction(
                        context,
                        rv,
                        R.id.widget_action,
                        if (st.status == "running") "打开 →" else if (st.unreadCount > 0) "查看结果 →" else "＋ 派活",
                        highlighted = st.status == "idle",
                        pi = if (st.status == "idle" && st.unreadCount == 0) addPi else openPi,
                    )
                } else when (st.status) {
                    "running" -> {
                        val primaryRun = st.runningSessions.firstOrNull()
                        val focusSid = primaryRun?.id?.ifBlank { null } ?: st.sessionId
                        val focusStartedAt = primaryRun?.startedAt?.takeIf { it > 0L } ?: st.runStartedAt
                        val focusTool = primaryRun?.tool?.trim()?.ifBlank { null } ?: st.tool.trim()
                        val focusSnippet = primaryRun?.snippet?.trim()?.ifBlank { null } ?: st.snippet.trim()
                        val focusQueued = primaryRun?.queued?.takeIf { it > 0 } ?: st.queuedCount
                        val (title, promptSub) = if (primaryRun != null) {
                            primaryRun.primaryTitle.ifBlank { "AI 任务执行中" } to primaryRun.secondaryText
                        } else {
                            resolveTitleAndPrompt(st, "AI 任务执行中")
                        }
                        rv.setTextViewText(R.id.widget_title, title)

                        if (focusTool.isNotBlank()) {
                            rv.setViewVisibility(R.id.widget_tool_pill, View.VISIBLE)
                            rv.setTextViewText(R.id.widget_tool_pill, "⚡ ${focusTool.take(36)}")
                            val underTool = if (focusSnippet.isNotBlank()) "✎ $focusSnippet" else promptSub
                            if (compact || mode == ListMode.BESIDE_RUNNING) {
                                // 紧凑卡或大卡焦点+列表态:工具胶囊已承担实时状态,省略副标题避免挤压列表
                                rv.setViewVisibility(R.id.widget_subtitle, View.GONE)
                            } else if (underTool.isNotBlank()) {
                                rv.setViewVisibility(R.id.widget_subtitle, View.VISIBLE)
                                rv.setInt(R.id.widget_subtitle, "setMaxLines", 1)
                                rv.setTextViewText(R.id.widget_subtitle, underTool)
                            } else {
                                rv.setViewVisibility(R.id.widget_subtitle, View.GONE)
                            }
                        } else {
                            rv.setViewVisibility(R.id.widget_tool_pill, View.GONE)
                            rv.setViewVisibility(R.id.widget_subtitle, View.VISIBLE)
                            val runSub = when {
                                focusSnippet.isNotBlank() -> "✎ $focusSnippet"
                                promptSub.isNotBlank() -> promptSub
                                st.unreadCount > 0 -> "另有 ${st.unreadCount} 条完成结果待查看"
                                else -> "正在思考与组织回复，点开看实时输出"
                            }
                            rv.setTextViewText(R.id.widget_subtitle, runSub)
                        }

                        // 底栏实时跳秒计时器(零耗电原生 Chronometer)
                        val hasChrono = !offline && focusStartedAt > 0L
                        if (hasChrono) {
                            startElapsedChrono(rv, R.id.widget_chrono, now - focusStartedAt)
                        }
                        val queueTag = if (focusQueued > 0) "排队 $focusQueued" else ""
                        val phaseWord = if (focusSnippet.isNotBlank()) "输出中" else "思考中"
                        val meta = when {
                            hasChrono && mode == ListMode.BESIDE_RUNNING ->
                                if (queueTag.isNotEmpty()) "$queueTag · 另有 ${listItems.size} 条" else "另有 ${listItems.size} 条"
                            hasChrono && queueTag.isNotEmpty() -> "· $queueTag"
                            hasChrono && st.unreadCount > 0 -> "· ${st.unreadCount} 未读"
                            hasChrono && focusTool.isBlank() -> phaseWord
                            hasChrono -> ""
                            queueTag.isNotEmpty() && timeLabel.isNotEmpty() -> "$queueTag · $timeLabel"
                            queueTag.isNotEmpty() -> queueTag
                            focusTool.isBlank() && timeLabel.isNotEmpty() -> "$phaseWord · $timeLabel"
                            timeLabel.isNotEmpty() -> "同步于 $timeLabel"
                            else -> "持续同步中"
                        }
                        rv.setTextViewText(R.id.widget_meta, meta)
                        bindFooterAction(
                            context,
                            rv,
                            R.id.widget_action,
                            if (large) "查看进度 →" else "进度 →",
                            highlighted = true,
                            pi = openPi,
                        )
                        bindStopButton(context, rv, focusSid, offline)
                    }
                    "idle" -> {
                        val matchedRecent = st.recentSessions.firstOrNull { it.id.isNotBlank() && it.id == st.sessionId }
                            ?: st.recentSessions.firstOrNull()
                        val focusAnswer = st.answer.trim().ifBlank { matchedRecent?.answer?.trim() ?: "" }
                        val wasAborted = matchedRecent?.aborted == true &&
                            (st.sessionId.isBlank() || matchedRecent.id == st.sessionId)
                        val answerSub = if (focusAnswer.isNotBlank()) {
                            (if (wasAborted) "⏹ " else "✓ ") + focusAnswer
                        } else ""
                        if (st.unreadCount > 0) {
                            val (title, promptSub) = resolveTitleAndPrompt(
                                st,
                                "有 ${st.unreadCount} 个任务已完成",
                            )
                            rv.setTextViewText(R.id.widget_title, title)
                            rv.setTextViewText(
                                R.id.widget_subtitle,
                                answerSub.ifBlank { promptSub.ifBlank { "${st.unreadCount} 条最新回复等待查看" } },
                            )
                            rv.setTextViewText(
                                R.id.widget_meta,
                                if (clockLabel.isNotEmpty()) "更新于 $clockLabel" else "服务在线",
                            )
                            bindFooterAction(context, rv, R.id.widget_action, "查看结果 →", highlighted = true, pi = openPi)
                        } else {
                            val (title, promptSub) = resolveTitleAndPrompt(st, "等待新指令")
                            rv.setTextViewText(R.id.widget_title, title)
                            rv.setTextViewText(
                                R.id.widget_subtitle,
                                answerSub.ifBlank { promptSub.ifBlank { "服务在线 · 点右下角即可快速派发新任务" } },
                            )
                            rv.setTextViewText(
                                R.id.widget_meta,
                                if (clockLabel.isNotEmpty()) "在线 · $clockLabel" else "服务在线",
                            )
                            bindFooterAction(context, rv, R.id.widget_action, "＋ 派活", highlighted = true, pi = addPi)
                        }
                    }
                    "unconfigured" -> {
                        rv.setTextViewText(R.id.widget_title, "打开 PiBuddy 连接服务器")
                        rv.setTextViewText(R.id.widget_subtitle, "配置完成后自动同步运行态与决策卡")
                        rv.setTextViewText(R.id.widget_meta, "尚未配置连接")
                        bindFooterAction(context, rv, R.id.widget_action, "去配置 →", highlighted = true, pi = launcherPi)
                    }
                    else -> {
                        // 没有可保留的旧内容:按失败类别说明原因并给出对应的动作
                        val copy = offlineCopy(state)
                        rv.setTextViewText(R.id.widget_title, copy.title)
                        rv.setTextViewText(R.id.widget_subtitle, copy.reason)
                        rv.setTextViewText(
                            R.id.widget_meta,
                            if (clockLabel.isNotEmpty()) "自动重试中 · $clockLabel" else "自动重试中",
                        )
                        bindFooterAction(
                            context,
                            rv,
                            R.id.widget_action,
                            copy.action,
                            highlighted = true,
                            pi = if (copy.needsApp) launcherPi else refreshPi,
                        )
                    }
                }
            }

            if (offline && keepContent) applyOfflineOverlay(context, rv, state, st, refreshPi, launcherPi)

            return rv
        }

        private fun stopChrono(rv: RemoteViews, viewId: Int) {
            rv.setViewVisibility(viewId, View.GONE)
            rv.setChronometer(viewId, SystemClock.elapsedRealtime(), null, false)
        }

        private fun startElapsedChrono(rv: RemoteViews, viewId: Int, elapsedMs: Long) {
            val base = SystemClock.elapsedRealtime() - elapsedMs.coerceAtLeast(0L)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                rv.setChronometerCountDown(viewId, false)
            }
            rv.setChronometer(viewId, base, "%s", true)
            rv.setViewVisibility(viewId, View.VISIBLE)
        }

        private fun startCountDownChrono(rv: RemoteViews, viewId: Int, remainMs: Long) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return
            val base = SystemClock.elapsedRealtime() + remainMs.coerceAtLeast(0L)
            rv.setChronometerCountDown(viewId, true)
            rv.setChronometer(viewId, base, "%s", true)
            rv.setViewVisibility(viewId, View.VISIBLE)
        }

        /**
         * 纵向堆叠判定:
         * - 极窄卡(≤155dp):永不堆叠,走横排
         * - 大卡(≥250dp):始终全宽纵向堆叠(3×32dp + 底栏约 235dp,完整不裁切)
         * - 4×2(156–249dp):仅在 ≤2 项且存在超 8 字长选项时纵向堆叠 2 行(配无底栏约 160dp);
         *   3+ 项走横排(附带「回复 / 全部(N)」按钮直开 QuickAskActivity),避免 4×2 纵向溢出裁切。
         */
        private fun shouldStackAskOptions(ask: WidgetAskState, large: Boolean, compact: Boolean): Boolean {
            if (compact) return false
            if (large) return true
            return ask.options.size <= 2 && ask.options.any { it.length > 8 }
        }

        private data class OfflineCopy(
            val title: String,
            val reason: String,
            val action: String,
            val needsApp: Boolean,
        )

        /** 通用离线卡的文案:让用户一眼知道该重试、该去 App 里改配置、还是该去电脑上重启服务 */
        private fun offlineCopy(state: WidgetState): OfflineCopy {
            val reason = state.offlineReason.trim()
            return when (state.offlineKind) {
                FailKind.AUTH.name -> OfflineCopy(
                    "Token 已失效",
                    reason.ifBlank { "请在 App 设置里重新保存连接" },
                    "打开 App 处理 →",
                    needsApp = true,
                )
                FailKind.OUTDATED.name -> OfflineCopy(
                    "服务端版本过旧",
                    reason.ifBlank { "电脑上的 pibuddy 服务需要重启一次" },
                    "重试 →",
                    needsApp = false,
                )
                FailKind.SERVER.name -> OfflineCopy(
                    "服务端出错",
                    reason.ifBlank { "请稍后重试，或到电脑上查看 pibuddy 日志" },
                    "重试 →",
                    needsApp = false,
                )
                FailKind.BAD_RESPONSE.name -> OfflineCopy(
                    "服务端响应异常",
                    reason.ifBlank { "服务端返回了无法解析的内容" },
                    "重试 →",
                    needsApp = false,
                )
                else -> OfflineCopy(
                    "暂时无法连接服务器",
                    reason.ifBlank { "请检查网络或服务是否在线" },
                    "立即重试",
                    needsApp = false,
                )
            }
        }

        /** 离线保留内容时底栏的精炼原因,避免把具体故障吞成笼统的「连接中断」 */
        private fun shortOfflineHint(state: WidgetState): String = when (state.offlineKind) {
            FailKind.AUTH.name -> "Token 已失效"
            FailKind.OUTDATED.name -> "服务端需重启"
            FailKind.SERVER.name -> "服务端出错"
            FailKind.BAD_RESPONSE.name -> "响应异常"
            else -> {
                val r = state.offlineReason
                when {
                    r.contains("超时") -> "连接超时"
                    r.contains("解析") -> "地址无法解析"
                    r.contains("TLS") -> "证书校验失败"
                    r.contains("连不上") -> "服务未启动"
                    else -> "连接中断"
                }
            }
        }

        /**
         * 掉线叠加层:保留掉线前的标题/列表(压暗),徽章改「未连接」,收起无法使用的选项、停止钮与计时器,
         * 底栏给出精炼故障原因与可执行的恢复动作(Token 失效直达 App,其它一键重试)。
         */
        private fun applyOfflineOverlay(
            context: Context,
            rv: RemoteViews,
            raw: WidgetState,
            st: WidgetState,
            refreshPi: PendingIntent,
            launcherPi: PendingIntent,
        ) {
            rv.setInt(android.R.id.background, "setBackgroundResource", R.drawable.widget_bg)
            rv.setInt(R.id.widget_status_badge, "setBackgroundResource", R.drawable.widget_badge_offline)
            rv.setImageViewResource(R.id.widget_dot, R.drawable.widget_dot_offline)
            rv.setTextViewText(R.id.widget_status, "未连接")
            rv.setTextColor(R.id.widget_status, context.getColor(R.color.widget_status_offline))
            rv.setViewVisibility(R.id.widget_running_bar, View.GONE)
            rv.setViewVisibility(R.id.widget_action2, View.GONE)
            stopChrono(rv, R.id.widget_badge_chrono)
            stopChrono(rv, R.id.widget_chrono)
            rv.setFloat(R.id.widget_body, "setAlpha", 0.6f)

            val clock = clockTime(System.currentTimeMillis())
            val hint = shortOfflineHint(raw)
            val needsApp = raw.offlineKind == FailKind.AUTH.name
            val meta = if (clock.isNotEmpty()) "$hint · $clock" else "$hint · 自动重试中"
            when (st.status) {
                "ask" -> {
                    rv.setViewVisibility(R.id.widget_options, View.GONE)
                    rv.setViewVisibility(R.id.widget_options_stack, View.GONE)
                    rv.setViewVisibility(R.id.widget_banner, View.GONE)
                    rv.setViewVisibility(R.id.widget_footer, View.VISIBLE)
                    rv.setOnClickPendingIntent(R.id.widget_body, if (needsApp) launcherPi else refreshPi)
                    rv.setTextViewText(R.id.widget_meta, meta)
                    bindFooterAction(
                        context,
                        rv,
                        R.id.widget_action,
                        if (needsApp) "去 App →" else "重试 →",
                        highlighted = true,
                        pi = if (needsApp) launcherPi else refreshPi,
                    )
                }
                "running" -> {
                    rv.setViewVisibility(R.id.widget_banner, View.GONE)
                    rv.setViewVisibility(R.id.widget_footer, View.VISIBLE)
                    rv.setTextViewText(R.id.widget_meta, meta)
                    bindFooterAction(
                        context,
                        rv,
                        R.id.widget_action,
                        if (needsApp) "去 App →" else "重试 →",
                        highlighted = true,
                        pi = if (needsApp) launcherPi else refreshPi,
                    )
                }
                else -> {
                    rv.setTextViewText(R.id.widget_meta, meta)
                    if (needsApp) {
                        bindFooterAction(context, rv, R.id.widget_action, "去 App →", highlighted = true, pi = launcherPi)
                    }
                }
            }
        }

        /**
         * 可滚动任务列表(4×2 并发运行列表 / 4×4 焦点下方其它任务 / 4×4 空闲最近会话 / 决策卡下方的其它会话)。
         * Android 12+ 使用 RemoteCollectionItems 随本次 RemoteViews 内联推送,避免 ROM 杀后台后 RemoteViewsService 滞后。
         */
        private fun bindSessionList(
            context: Context,
            rv: RemoteViews,
            mode: ListMode,
            items: List<WidgetSessionState>,
            appWidgetId: Int,
        ) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val builder = RemoteViews.RemoteCollectionItems.Builder()
                    .setHasStableIds(true)
                    .setViewTypeCount(1)
                val used = HashSet<Long>(items.size)
                val showWs = PiBuddyWidgetService.showWorkspaceColumn(items)
                items.forEachIndexed { index, session ->
                    val itemId = PiBuddyWidgetService.stableId(session, index, used)
                    builder.addItem(itemId, PiBuddyWidgetService.buildSessionRow(context, session, showWs))
                }
                rv.setRemoteAdapter(R.id.widget_running_list, builder.build())
            } else {
                val svc = Intent(context, PiBuddyWidgetService::class.java).apply {
                    putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, appWidgetId)
                    putExtra(
                        PiBuddyWidgetService.EXTRA_MODE,
                        when (mode) {
                            ListMode.UNIFIED -> PiBuddyWidgetService.MODE_UNIFIED
                            ListMode.BESIDE_ASK -> PiBuddyWidgetService.MODE_BESIDE_ASK
                            ListMode.BESIDE_RUNNING -> PiBuddyWidgetService.MODE_BESIDE_RUNNING
                            else -> PiBuddyWidgetService.MODE_RUNNING
                        },
                    )
                    data = Uri.parse(toUri(Intent.URI_INTENT_SCHEME))
                }
                @Suppress("DEPRECATION")
                rv.setRemoteAdapter(R.id.widget_running_list, svc)
            }

            val templateIntent = Intent(context, MainActivity::class.java).apply {
                action = Intent.ACTION_VIEW
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
            val templatePi = PendingIntent.getActivity(context, 4001, templateIntent, flags)
            rv.setPendingIntentTemplate(R.id.widget_running_list, templatePi)
        }

        private fun bindStopButton(context: Context, rv: RemoteViews, rawSid: String, offline: Boolean) {
            val sid = rawSid.trim()
            if (offline || sid.isEmpty()) return // 布局默认隐藏:离线时无法 abort,多会话列表也不提供逐条停止
            val (pendingSid, pendingAt) = WidgetStore.pendingAbort(context)
            val confirming = pendingSid == sid &&
                SystemClock.elapsedRealtime() - pendingAt in 0 until ABORT_CONFIRM_WINDOW_MS
            rv.setViewVisibility(R.id.widget_action2, View.VISIBLE)
            rv.setTextViewText(R.id.widget_action2, if (confirming) "确认停止？" else "停止")
            rv.setInt(
                R.id.widget_action2,
                "setBackgroundResource",
                if (confirming) R.drawable.widget_danger_bg else R.drawable.widget_chip_bg,
            )
            rv.setTextColor(
                R.id.widget_action2,
                context.getColor(if (confirming) R.color.widget_danger else R.color.widget_ink_muted),
            )
            if (confirming) {
                stopChrono(rv, R.id.widget_chrono)
                rv.setTextViewText(R.id.widget_meta, "再次点击确认停止任务")
            }
            val abortIntent = Intent(context, WidgetActionReceiver::class.java).apply {
                action = WidgetActionReceiver.ACTION_ABORT
                putExtra(WidgetActionReceiver.EXTRA_SID, sid)
            }
            val pi = PendingIntent.getBroadcast(
                context,
                1003,
                abortIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            rv.setOnClickPendingIntent(R.id.widget_action2, pi)
        }

        private fun bindFooterAction(
            context: Context,
            rv: RemoteViews,
            viewId: Int,
            label: String,
            highlighted: Boolean,
            pi: PendingIntent,
        ) {
            rv.setViewVisibility(viewId, View.VISIBLE)
            rv.setTextViewText(viewId, label)
            rv.setInt(
                viewId,
                "setBackgroundResource",
                if (highlighted) R.drawable.widget_opt_rec_bg else R.drawable.widget_chip_bg,
            )
            rv.setTextColor(
                viewId,
                context.getColor(
                    if (highlighted) R.color.widget_accent_ink else R.color.widget_ink,
                ),
            )
            rv.setOnClickPendingIntent(viewId, pi)
        }

        private fun buildAskHint(ask: WidgetAskState, askCount: Int, hasBadgeChrono: Boolean): String? {
            if (ask.hint.isNotBlank()) return ask.hint
            if (!hasBadgeChrono) {
                val now = System.currentTimeMillis()
                val deadline = ask.deadline
                if (deadline != null && deadline > now) {
                    val sec = ((deadline - now + 500) / 1000).coerceAtLeast(1)
                    return if (sec <= 60) "约 ${sec}s 后将自动选择推荐项" else "含自动推荐倒计时 · 点击可立即选择"
                }
            }
            if (askCount > 1) return "当前还有 ${askCount - 1} 张决策卡排队等待"
            return null
        }

        private data class AskSlot(val label: String, val value: String?, val recommended: Boolean)

        private fun buildAskSlots(ask: WidgetAskState, moreLabel: String): List<AskSlot> {
            val opts = ask.options
            val recIdx = ask.recommended.coerceIn(0, (opts.size - 1).coerceAtLeast(0))
            val slots = mutableListOf<AskSlot>()
            if (opts.size <= 3) {
                for (i in opts.indices) {
                    val isRec = i == recIdx
                    val text = if (isRec) "★ ${opts[i]}" else opts[i]
                    slots += AskSlot(text, opts[i], isRec)
                }
            } else {
                val chosenIndices = LinkedHashSet<Int>()
                chosenIndices.add(recIdx)
                for (i in opts.indices) {
                    if (chosenIndices.size >= 2) break
                    chosenIndices.add(i)
                }
                for (i in chosenIndices) {
                    val isRec = i == recIdx
                    val text = if (isRec) "★ ${opts[i]}" else opts[i]
                    slots += AskSlot(text, opts[i], isRec)
                }
                slots += AskSlot(moreLabel, null, false)
            }
            return slots
        }

        private fun answerPendingIntent(context: Context, ask: WidgetAskState, slotIndex: Int, value: String): PendingIntent {
            val ansIntent = Intent(context, WidgetActionReceiver::class.java).apply {
                action = WidgetActionReceiver.ACTION_ANSWER
                data = Uri.parse("pibuddy-widget://answer/${ask.reqId}/$slotIndex")
                putExtra(WidgetActionReceiver.EXTRA_SID, ask.sid)
                putExtra(WidgetActionReceiver.EXTRA_REQ_ID, ask.reqId)
                putExtra(WidgetActionReceiver.EXTRA_VALUE, value)
                putExtra(WidgetActionReceiver.EXTRA_CWD, ask.cwd)
                putExtra(WidgetActionReceiver.EXTRA_PATH, ask.path)
            }
            return PendingIntent.getBroadcast(
                context,
                2000 + slotIndex,
                ansIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        }

        /** 决策卡纵向全宽选项(最多 3 条,每条完整展示不截断;超过 3 条时末项直开原生 QuickAskActivity) */
        private fun bindAskStackOptions(
            context: Context,
            rv: RemoteViews,
            ask: WidgetAskState,
            quickAskPi: PendingIntent,
        ) {
            val slotIds = intArrayOf(R.id.widget_stack_opt_0, R.id.widget_stack_opt_1, R.id.widget_stack_opt_2)
            val slots = buildAskSlots(ask, "查看全部 ${ask.options.size} 个选项 / 自定义回复 →")
            val recInk = context.getColor(R.color.widget_accent_ink)
            val normalInk = context.getColor(R.color.widget_ink)
            val mutedInk = context.getColor(R.color.widget_ink_muted)

            for (i in slotIds.indices) {
                val viewId = slotIds[i]
                if (i >= slots.size) {
                    rv.setViewVisibility(viewId, View.GONE)
                    continue
                }
                val slot = slots[i]
                rv.setViewVisibility(viewId, View.VISIBLE)
                rv.setTextViewText(viewId, slot.label)
                rv.setInt(
                    viewId,
                    "setBackgroundResource",
                    if (slot.recommended) R.drawable.widget_opt_rec_bg else R.drawable.widget_opt_bg,
                )
                rv.setTextColor(
                    viewId,
                    when {
                        slot.recommended -> recInk
                        slot.value == null -> mutedInk
                        else -> normalInk
                    },
                )
                rv.setOnClickPendingIntent(
                    viewId,
                    if (slot.value == null) quickAskPi else answerPendingIntent(context, ask, i, slot.value),
                )
            }
        }

        /** 决策卡横排短选项(仅在选项简短或极窄卡片上使用;附带原生自定义回复按钮) */
        private fun bindAskOptions(
            context: Context,
            rv: RemoteViews,
            ask: WidgetAskState,
            compact: Boolean,
            quickAskPi: PendingIntent,
        ) {
            val slotIds = intArrayOf(R.id.widget_opt_0, R.id.widget_opt_1, R.id.widget_opt_2)
            val slots = buildAskSlots(ask, "全部(${ask.options.size})")
            val recInk = context.getColor(R.color.widget_accent_ink)
            val normalInk = context.getColor(R.color.widget_ink)
            val mutedInk = context.getColor(R.color.widget_ink_muted)
            val textSp = if (slots.size >= 3) 11.5f else 12.5f

            for (i in slotIds.indices) {
                val viewId = slotIds[i]
                if (i >= slots.size) {
                    rv.setViewVisibility(viewId, View.GONE)
                    continue
                }
                val slot = slots[i]
                rv.setViewVisibility(viewId, View.VISIBLE)
                rv.setTextViewText(viewId, slot.label)
                rv.setTextViewTextSize(viewId, TypedValue.COMPLEX_UNIT_SP, textSp)
                rv.setInt(
                    viewId,
                    "setBackgroundResource",
                    if (slot.recommended) R.drawable.widget_opt_rec_bg else R.drawable.widget_opt_bg,
                )
                rv.setTextColor(
                    viewId,
                    when {
                        slot.recommended -> recInk
                        slot.value == null -> mutedInk
                        else -> normalInk
                    },
                )
                rv.setOnClickPendingIntent(
                    viewId,
                    if (slot.value == null) quickAskPi else answerPendingIntent(context, ask, i, slot.value),
                )
            }

            // 2 个短选项(或非极窄卡 3 个极短选项)右侧附带「回复」钮直开原生 QuickAskActivity
            val showReply = slots.size <= 2 || (!compact && slots.size == 3 && ask.options.all { it.length <= 4 })
            if (showReply) {
                rv.setViewVisibility(R.id.widget_opt_reply, View.VISIBLE)
                rv.setOnClickPendingIntent(R.id.widget_opt_reply, quickAskPi)
            } else {
                rv.setViewVisibility(R.id.widget_opt_reply, View.GONE)
            }
        }

        private fun buildQuickAskPendingIntent(context: Context, ask: WidgetAskState): PendingIntent {
            val intent = Intent(context, QuickAskActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
                data = Uri.parse("pibuddy-widget://quick-ask/${ask.reqId}")
                putExtra(QuickAskActivity.EXTRA_SID, ask.sid)
                putExtra(QuickAskActivity.EXTRA_REQ_ID, ask.reqId)
            }
            return PendingIntent.getActivity(
                context,
                1004,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        }

        private fun buildOpenPendingIntent(context: Context, state: WidgetState): PendingIntent {
            val ask = state.ask
            val sid = ask?.sid?.ifBlank { null } ?: state.sessionId
            val cwd = ask?.cwd?.ifBlank { null } ?: state.cwd
            val path = ask?.path?.ifBlank { null } ?: state.sessionPath

            val intent = if (cwd.isNotBlank() && (sid.isNotBlank() || path.isNotBlank())) {
                val uri = Uri.Builder()
                    .scheme("pibuddy")
                    .authority("open")
                    .appendQueryParameter("sid", sid)
                    .appendQueryParameter("cwd", cwd)
                    .appendQueryParameter("path", path)
                    .build()
                Intent(Intent.ACTION_VIEW, uri, context, MainActivity::class.java).apply {
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
                    putExtra(MainActivity.EXTRA_WIDGET_LINK, uri.toString())
                }
            } else {
                launcherIntent(context)
            }
            return PendingIntent.getActivity(
                context,
                3001,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        }

        /** 不带会话参数、直接拉起主界面(Token 失效等需要去 App 里处理的情况) */
        private fun buildLauncherPendingIntent(context: Context): PendingIntent =
            PendingIntent.getActivity(
                context,
                3002,
                launcherIntent(context),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )

        private fun launcherIntent(context: Context): Intent =
            Intent(context, MainActivity::class.java).apply {
                action = Intent.ACTION_MAIN
                addCategory(Intent.CATEGORY_LAUNCHER)
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }

        private fun buildScopeText(state: WidgetState, listItems: List<WidgetSessionState>): String {
            val ws = state.workspaceName.ifBlank { "PiBuddy" }
            val ask = state.ask
            if (state.status == "ask" && ask != null) {
                val sName = ask.sessionName
                return if (sName.isNotBlank() && sName != ws) "$ws · $sName" else ws
            }
            if (listItems.size > 1) {
                val labels = listItems
                    .map { WidgetStore.workspaceLabel(it.cwd) }
                    .filter { it.isNotBlank() && it != "工作区" }
                    .distinct()
                return when (labels.size) {
                    0 -> ws
                    1 -> labels[0]
                    2 -> "${labels[0]} · ${labels[1]}"
                    else -> "${labels.size} 个工作区"
                }
            }
            return ws
        }

        /** 单会话卡片主/副标题:会话标题作主标题,最后一条用户指令作副标题(与主标题同句时省略副标题) */
        private fun resolveTitleAndPrompt(state: WidgetState, fallbackTitle: String): Pair<String, String> {
            val name = state.sessionName.trim()
            val last = state.lastUser.trim()
            val title = when {
                name.isBlank() -> last.ifBlank { fallbackTitle }
                last.isNotBlank() && WidgetStore.isSamePrompt(name, last) && last.length > name.length -> last
                else -> name
            }
            val sub = if (last.isNotBlank() && !WidgetStore.isSamePrompt(title, last)) last else ""
            return title to sub
        }

        private fun formatTime(ts: Long): String {
            if (ts <= 0L) return ""
            val diff = System.currentTimeMillis() - ts
            return when {
                diff < 45_000L -> "刚刚"
                diff < 3_600_000L -> "${(diff / 60_000L).coerceAtLeast(1)}分钟前"
                else -> SimpleDateFormat("HH:mm", Locale.getDefault()).format(Date(ts))
            }
        }

        /** 空闲态没有轮询重绘,相对时间会冻结在「刚刚」,所以用绝对时刻 */
        private fun clockTime(ts: Long): String {
            if (ts <= 0L) return ""
            return SimpleDateFormat("HH:mm", Locale.getDefault()).format(Date(ts))
        }
    }
}
