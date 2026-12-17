package dev.sean.pibuddy_app

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Paint
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.os.SystemClock
import android.view.View
import android.widget.RemoteViews
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors

/**
 * PiBuddy 桌面状态面板(4×1 紧凑单行 / 4×2 起泳道面板,4×3 默认三条;自动跟随系统深浅色):
 * - 泳道:每条运行会话一行(标题 + 工具芯片/排队数 + 正计时),下方 6dp 时间轨道,
 *   色条从「开始时刻」画到右端「现在」,条越长 = 跑得越久;实色 = 工具运行,紫色 = 思考中;
 * - 状态优先级:待决策(泳道上方琥珀高亮行) > 运行中 > 在线就绪 / 离线(未配置);
 * - 行级点击直达对应会话,底栏溢出链接与整卡点击打开 App,右上角刷新钮手动对齐服务端;
 * - 后台通过 AlarmManager 轻量轮询(亮屏 30s / 息屏 150s / 空闲 15m / 离线退避重连 4s→5m),
 *   并在 App 不在前台时由边沿检测触发 AskNotifier(决策卡高优交互通知 + 完成通知含追问)。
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
                WidgetStore.diag(context, "小组件 #$id 更新渲染异常 ${e.javaClass.name}: ${e.message}")
            }
        }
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
        val state = WidgetStore.loadState(context)
        try {
            appWidgetManager.updateAppWidget(appWidgetId, buildViews(context, state, appWidgetId))
        } catch (e: Throwable) {
            WidgetStore.diag(context, "小组件 #$appWidgetId 尺寸变化渲染异常 ${e.javaClass.name}: ${e.message}")
        }
    }

    override fun onDisabled(context: Context) {
        cancelFollowUpAlarm(context)
    }

    companion object {
        /** 4×1 紧凑单行的高度上限(dp):低于该值只保留顶栏 + 单行标题,4×2 起展示泳道 / 决策行 / 底栏 */
        private const val COMPACT_MAX_HEIGHT_DP = 95
        private const val POLL_SCREEN_ON_MS = 30_000L
        private const val POLL_SCREEN_OFF_MS = 150_000L
        private const val IDLE_POLL_MS = 900_000L
        private const val SCREEN_ON_STALE_MS = 60_000L
        private const val ALARM_REQ_CODE = 5001
        private const val REFRESH_REQ_CODE = 5002
        private const val OPEN_REQ_CODE = 5003

        // 行级点击请求码:与整卡 OPEN_REQ_CODE 错开,保证各行 PendingIntent 互相独立
        private const val REQ_ASK_ROW = 100
        private const val REQ_ROW_BASE = 200
        private const val REQ_OVERFLOW = 300

        // 泳道面板几何:44dp 一条泳道;刻度行 14dp(≥2 条时)、决策行 34dp;
        // 可用高度 H = 小组件最小高 − 20(根 padding 上下) − 32(header) − 22(footer)
        private const val MAX_LANES = 3
        private const val RECENT_MAX_ROWS = 2
        private const val LANE_ROW_DP = 44
        private const val LANE_RULER_DP = 14
        private const val ASK_ROW_DP = 34
        private const val BODY_FIXED_DP = 74
        private const val TOOL_MAX_WIDTH_RATIO = 0.4f

        private val executor = Executors.newSingleThreadExecutor()

        fun widgetCount(context: Context): Int {
            val mgr = AppWidgetManager.getInstance(context)
            return mgr.getAppWidgetIds(ComponentName(context, PiBuddyWidgetProvider::class.java)).size
        }

        fun hasWidgets(context: Context): Boolean = widgetCount(context) > 0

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
            renderAll(context, WidgetStore.loadState(context))
        }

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

        fun syncFromApp(context: Context, rawJson: String) {
            val prev = WidgetStore.loadState(context)
            val incoming = WidgetStore.decodeState(rawJson) ?: return
            if (incoming.status == "offline" && prev.status != "offline" && prev.status != "unconfigured") {
                refreshFromServerInBackground(context, markOfflineOnFailure = true)
                return
            }
            val merged = WidgetStore.mergeFromApp(prev, incoming)
            WidgetStore.saveState(context, merged)
            if (!hasWidgets(context)) return
            renderAll(context, merged)
            refreshFromServerInBackground(context)
        }

        fun refreshIfHasWidgets(context: Context) {
            if (!hasWidgets(context)) return
            refreshFromServerInBackground(context)
        }

        fun scheduleVerifyRefresh(context: Context, delayMs: Long) {
            if (WidgetStore.verifyInMs(context) <= delayMs) return
            WidgetStore.setVerifyAt(context, SystemClock.elapsedRealtime() + delayMs)
            scheduleFollowUpAlarm(context, WidgetStore.loadState(context))
        }

        fun renderAll(context: Context, state: WidgetState) {
            val mgr = AppWidgetManager.getInstance(context)
            val ids = mgr.getAppWidgetIds(ComponentName(context, PiBuddyWidgetProvider::class.java))
            if (ids.isEmpty()) {
                cancelFollowUpAlarm(context)
                return
            }
            for (id in ids) {
                try {
                    mgr.updateAppWidget(id, buildViews(context, state, id))
                } catch (e: Throwable) {
                    WidgetStore.diag(context, "小组件 #$id 渲染异常 ${e.javaClass.name}: ${e.message}")
                }
            }
            scheduleFollowUpAlarm(context, state)
        }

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
                }
                return true
            }
            if (prev.status != "offline") {
                WidgetStore.diag(context, "拉取失败 ${WidgetClient.lastError}")
            }
            if (!silentOffline) {
                val offline = offlineOf(prev)
                if (WidgetStore.saveStateIfGenMatches(context, gen, offline)) {
                    renderAll(context, offline)
                }
            } else {
                scheduleFollowUpAlarm(context, prev)
            }
            return false
        }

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
                    } else base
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

        private fun pollIntervalMs(context: Context): Long {
            val interactive = try {
                (context.getSystemService(Context.POWER_SERVICE) as? PowerManager)?.isInteractive == true
            } catch (_: Throwable) {
                true
            }
            return if (interactive) POLL_SCREEN_ON_MS else POLL_SCREEN_OFF_MS
        }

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
                if (WidgetStore.saveStateIfGenMatches(context, gen, reconciled)) {
                    renderAll(context, reconciled)
                }
            }
        }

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
         * 边沿检测:刚收尾的会话与新决策卡。App 不在前台时经 AskNotifier 弹交互通知;
         * 未读计数由这里独占累加(Flutter 端不再传 unreadCount),App 回到前台时
         * syncFromApp 清零。
         */
        private fun reconcileEdges(context: Context, prev: WidgetState, next: WidgetState): WidgetState {
            val appForeground = MainActivity.isForeground
            var unread = next.unreadCount

            val nowRunningIds = next.runningSessions.mapNotNull { it.id.ifBlank { null } }.toSet()
            for (r in prev.runningSessions) {
                if (r.id.isBlank() || r.id in nowRunningIds) continue
                val settled = next.recentSessions.firstOrNull { it.id == r.id } ?: continue
                if (settled.updatedAt <= 0L) continue
                if (!WidgetStore.markDoneSeenIfNew(context, r.id, settled.updatedAt)) continue
                unread += 1
                if (!appForeground) AskNotifier.showDone(context, settled)
            }

            for (a in next.asks) {
                val known = prev.asks.any { it.sid == a.sid && it.reqId == a.reqId } ||
                    (prev.ask?.let { it.sid == a.sid && it.reqId == a.reqId } == true)
                if (known || appForeground) continue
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
            for (a in prev.asks) {
                if (next.asks.none { it.sid == a.sid }) AskNotifier.cancelAsk(context, a.sid)
            }
            return if (unread != next.unreadCount) next.copy(unreadCount = unread) else next
        }

        private fun optionMinDp(context: Context, appWidgetId: Int): Int = try {
            AppWidgetManager.getInstance(context)
                .getAppWidgetOptions(appWidgetId)
                .getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 0)
        } catch (_: Throwable) {
            0
        }

        private fun isCompact(context: Context, appWidgetId: Int): Boolean =
            optionMinDp(context, appWidgetId) in 1 until COMPACT_MAX_HEIGHT_DP

        private fun color(context: Context, resId: Int): Int =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                context.getColor(resId)
            } else {
                @Suppress("DEPRECATION")
                context.resources.getColor(resId)
            }

        private fun buildViews(context: Context, state: WidgetState, appWidgetId: Int): RemoteViews {
            val rv = RemoteViews(context.packageName, R.layout.widget_pibuddy)
            val compact = isCompact(context, appWidgetId)
            val now = System.currentTimeMillis()
            val ask = if (state.status == "ask") state.ask else null

            applyHeader(context, rv, state, ask, now)

            // 中区与底栏:泳道面板 / 经典三态 / 最近完成,状态优先级保持 ask > running > offline > unconfigured > idle
            val laneMode = !compact && state.runningSessions.isNotEmpty() && state.status != "offline" && state.status != "unconfigured"
            val copy = bodyCopy(state, ask, compact)
            when {
                laneMode -> renderLanes(context, rv, state, appWidgetId, now)
                compact || state.status == "offline" || state.status == "unconfigured" ||
                    state.recentSessions.isEmpty() -> applyLegacyBody(context, rv, state, copy, compact, now)
                else -> renderRecent(context, rv, state, copy, now)
            }

            // 整卡点击进入 App(有目标会话时直达该会话);泳道态不带会话参数,避免与行级点击冲突
            if (laneMode) {
                rv.setOnClickPendingIntent(
                    android.R.id.background,
                    buildOpenAppIntent(context, "", "", "", OPEN_REQ_CODE),
                )
            } else {
                val targetSid = ask?.sid?.ifBlank { null } ?: state.sessionId
                val targetCwd = ask?.cwd?.ifBlank { null } ?: state.cwd
                val targetPath = ask?.path?.ifBlank { null } ?: state.sessionPath
                rv.setOnClickPendingIntent(
                    android.R.id.background,
                    buildOpenAppIntent(context, targetSid, targetCwd, targetPath, OPEN_REQ_CODE),
                )
            }

            // 右上角刷新钮
            val refreshIntent = Intent(context, WidgetActionReceiver::class.java).apply {
                action = WidgetActionReceiver.ACTION_REFRESH
            }
            val refreshPi = PendingIntent.getBroadcast(
                context,
                REFRESH_REQ_CODE,
                refreshIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            rv.setOnClickPendingIntent(R.id.widget_refresh, refreshPi)

            return rv
        }

        private fun buildOpenAppIntent(
            context: Context,
            sid: String,
            cwd: String,
            path: String,
            requestCode: Int,
        ): PendingIntent {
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
                Intent(context, MainActivity::class.java).apply {
                    action = Intent.ACTION_MAIN
                    addCategory(Intent.CATEGORY_LAUNCHER)
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
                }
            }
            return PendingIntent.getActivity(
                context,
                requestCode,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        }

        /** 顶栏:背景 / 状态点 / 徽章 / 决策倒计时 / 作用域文字(泳道态的作用域由 renderLanes 覆写) */
        private fun applyHeader(
            context: Context,
            rv: RemoteViews,
            state: WidgetState,
            ask: WidgetAskState?,
            now: Long,
        ) {
            val (bgRes, badgeRes, dotRes, statusColorRes, badgeText) = when {
                ask != null -> Tuple5(
                    R.drawable.widget_bg_ask,
                    R.drawable.widget_badge_ask,
                    R.drawable.widget_dot_ask,
                    R.color.widget_status_ask,
                    if (state.askCount > 1) "待决策 ${state.askCount}" else "待决策",
                )
                state.status == "running" -> Tuple5(
                    R.drawable.widget_bg_running,
                    R.drawable.widget_badge_running,
                    R.drawable.widget_dot_running,
                    R.color.widget_status_running,
                    if (state.runningCount > 1) "运行中 ${state.runningCount}" else "运行中",
                )
                state.status == "offline" -> Tuple5(
                    R.drawable.widget_bg,
                    R.drawable.widget_badge_offline,
                    R.drawable.widget_dot_offline,
                    R.color.widget_status_offline,
                    "未连接",
                )
                state.status == "unconfigured" -> Tuple5(
                    R.drawable.widget_bg,
                    R.drawable.widget_badge_offline,
                    R.drawable.widget_dot_offline,
                    R.color.widget_status_offline,
                    "未配置",
                )
                else -> Tuple5(
                    R.drawable.widget_bg,
                    R.drawable.widget_badge_idle,
                    R.drawable.widget_dot_idle,
                    R.color.widget_status_idle,
                    if (state.unreadCount > 0) "已完成 ${state.unreadCount}" else "在线就绪",
                )
            }

            rv.setInt(android.R.id.background, "setBackgroundResource", bgRes)
            rv.setInt(R.id.widget_status_badge, "setBackgroundResource", badgeRes)
            rv.setImageViewResource(R.id.widget_dot, dotRes)
            rv.setTextViewText(R.id.widget_status, badgeText)
            rv.setTextColor(R.id.widget_status, color(context, statusColorRes))

            // 决策卡带倒计时时启用原生零耗电 Chronometer
            val deadline = ask?.deadline
            if (deadline != null && deadline > now && Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                val base = SystemClock.elapsedRealtime() + (deadline - now)
                rv.setChronometerCountDown(R.id.widget_badge_chrono, true)
                rv.setChronometer(R.id.widget_badge_chrono, base, "%s", true)
                rv.setViewVisibility(R.id.widget_badge_chrono, View.VISIBLE)
            } else {
                rv.setChronometer(R.id.widget_badge_chrono, SystemClock.elapsedRealtime(), null, false)
                rv.setViewVisibility(R.id.widget_badge_chrono, View.GONE)
            }

            // 顶栏作用域
            val ws = when {
                ask != null -> WidgetStore.workspaceLabel(ask.cwd).ifBlank { state.workspaceName }
                else -> state.workspaceName
            }.ifBlank { "PiBuddy" }
            val scope = when {
                ask != null && ask.sessionName.isNotBlank() && ask.sessionName != ws -> "$ws · ${ask.sessionName}"
                else -> ws
            }
            rv.setTextViewText(R.id.widget_scope, scope)
        }

        private data class BodyCopy(
            val title: String,
            val subtitle: String,
            val meta: String,
            val cta: String,
            val ctaColorRes: Int,
        )

        /** 经典三态 / 紧凑态的标题与底栏文字;运行态标题在紧凑态压缩为「运行中 N · 名称…」 */
        private fun bodyCopy(state: WidgetState, ask: WidgetAskState?, compact: Boolean): BodyCopy {
            val title: String
            val subtitle: String
            val meta: String
            val cta: String
            val ctaColorRes: Int

            when {
                ask != null -> {
                    title = ask.title.ifBlank { "有决策卡等待处理" }
                    subtitle = when {
                        ask.hint.isNotBlank() -> ask.hint
                        state.askCount > 1 -> "另有 ${state.askCount - 1} 项待决策 · 点击进 App 处理"
                        else -> "点击打开会话直接选择"
                    }
                    meta = formatUpdated(state.updatedAt, "等待决策")
                    cta = "去决策 →"
                    ctaColorRes = R.color.widget_status_ask
                }
                state.status == "running" -> {
                    val primary = state.runningSessions.firstOrNull()
                    val name = (primary?.primaryTitle ?: state.sessionName.ifBlank { state.lastUser })
                        .ifBlank { "AI 正在处理任务" }
                    title = when {
                        compact -> compactRunningTitle(state, name)
                        state.runningCount > 1 -> "$name 等 ${state.runningCount} 个任务"
                        else -> name
                    }
                    subtitle = buildString {
                        val tool = state.tool.ifBlank { primary?.tool.orEmpty() }
                        val snippet = state.snippet.ifBlank { primary?.snippet.orEmpty() }
                        val lastUser = state.lastUser.ifBlank { primary?.lastUser.orEmpty() }
                        when {
                            tool.isNotBlank() -> append("执行 ").append(tool)
                            snippet.isNotBlank() -> append(snippet)
                            lastUser.isNotBlank() && lastUser != name -> append(lastUser)
                            else -> append("后台持续运行中")
                        }
                        if (state.queuedCount > 0) append(" · 排队 ${state.queuedCount}")
                    }
                    meta = buildString {
                        if (state.unreadCount > 0) append("${state.unreadCount} 条未读 · ")
                        append(formatUpdated(state.updatedAt, "运行中"))
                    }
                    cta = "查看 →"
                    ctaColorRes = R.color.widget_status_running
                }
                state.status == "offline" -> {
                    title = "与服务器暂时失联"
                    subtitle = state.offlineReason.ifBlank { "将自动重连，也可点击右上角手动重试" }
                    meta = formatUpdated(state.updatedAt, "等待重连")
                    cta = "打开 →"
                    ctaColorRes = R.color.widget_ink_muted
                }
                state.status == "unconfigured" -> {
                    title = "打开 PiBuddy 连接服务器"
                    subtitle = "随时查看 AI 运行态与挂起决策卡"
                    meta = "未配置服务地址"
                    cta = "去设置 →"
                    ctaColorRes = R.color.widget_ink_muted
                }
                else -> {
                    val rec = state.recentSessions.firstOrNull()
                    val name = state.sessionName.ifBlank { rec?.primaryTitle.orEmpty() }.ifBlank { state.lastUser }
                    title = name.ifBlank { "在线就绪，暂无运行任务" }
                    subtitle = state.answer.ifBlank { rec?.answer.orEmpty() }
                        .ifBlank { state.lastUser.takeIf { it != title }.orEmpty() }
                        .ifBlank { "点击打开 PiBuddy 开始对话" }
                    meta = buildString {
                        if (state.unreadCount > 0) append("${state.unreadCount} 条新完成 · ")
                        append(formatUpdated(state.updatedAt, "服务在线"))
                    }
                    cta = "打开 →"
                    ctaColorRes = R.color.widget_ink_muted
                }
            }
            return BodyCopy(title, subtitle, meta, cta, ctaColorRes)
        }

        /** 紧凑态运行标题:运行中 N · 名称1 · 名称2(N=1 只显示名称) */
        private fun compactRunningTitle(state: WidgetState, firstName: String): String {
            if (state.runningCount <= 1) return firstName
            val names = state.runningSessions.asSequence()
                .map { it.primaryTitle.ifBlank { "未命名" } }
                .take(MAX_LANES)
                .toList()
            return "运行中 ${state.runningCount} · " + names.joinToString(" · ")
        }

        /** 经典三态中区:标题 + 副标题 + 运行条 / 底栏,紧凑态只留单行标题 */
        private fun applyLegacyBody(
            context: Context,
            rv: RemoteViews,
            state: WidgetState,
            copy: BodyCopy,
            compact: Boolean,
            now: Long,
        ) {
            hideLanePanel(rv)
            rv.setTextViewText(R.id.widget_title, copy.title)
            rv.setInt(R.id.widget_title, "setMaxLines", if (compact) 1 else 2)

            if (compact) {
                rv.setViewVisibility(R.id.widget_subtitle, View.GONE)
                rv.setViewVisibility(R.id.widget_running_bar, View.GONE)
                rv.setViewVisibility(R.id.widget_footer, View.GONE)
                rv.setChronometer(R.id.widget_chrono, SystemClock.elapsedRealtime(), null, false)
                rv.setViewVisibility(R.id.widget_chrono, View.GONE)
            } else {
                rv.setTextViewText(R.id.widget_subtitle, copy.subtitle)
                rv.setViewVisibility(R.id.widget_subtitle, if (copy.subtitle.isNotBlank()) View.VISIBLE else View.GONE)
                rv.setViewVisibility(
                    R.id.widget_running_bar,
                    if (state.status == "running") View.VISIBLE else View.GONE,
                )
                rv.setViewVisibility(R.id.widget_footer, View.VISIBLE)
                rv.setTextViewText(R.id.widget_meta, copy.meta)
                rv.setTextViewText(R.id.widget_hint_cta, copy.cta)
                rv.setTextColor(R.id.widget_hint_cta, color(context, copy.ctaColorRes))

                // 运行态底栏正计时
                if (state.status == "running" && state.runStartedAt in 1 until now) {
                    val base = SystemClock.elapsedRealtime() - (now - state.runStartedAt)
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                        rv.setChronometerCountDown(R.id.widget_chrono, false)
                    }
                    rv.setChronometer(R.id.widget_chrono, base, "%s", true)
                    rv.setViewVisibility(R.id.widget_chrono, View.VISIBLE)
                } else {
                    rv.setChronometer(R.id.widget_chrono, SystemClock.elapsedRealtime(), null, false)
                    rv.setViewVisibility(R.id.widget_chrono, View.GONE)
                }
            }
        }

        private fun hideLanePanel(rv: RemoteViews) {
            rv.setViewVisibility(R.id.widget_ask_row, View.GONE)
            rv.setViewVisibility(R.id.widget_ruler, View.GONE)
            rv.removeAllViews(R.id.widget_rows)
            rv.setViewVisibility(R.id.widget_rows, View.GONE)
        }

        /** 泳道面板:决策高亮行(可选)+ 时间刻度(≥2 条时)+ 每条运行一行,放不下的折进底栏链接 */
        private fun renderLanes(
            context: Context,
            rv: RemoteViews,
            state: WidgetState,
            appWidgetId: Int,
            now: Long,
        ) {
            rv.setViewVisibility(R.id.widget_title, View.GONE)
            rv.setViewVisibility(R.id.widget_subtitle, View.GONE)
            rv.setViewVisibility(R.id.widget_running_bar, View.GONE)
            rv.setChronometer(R.id.widget_chrono, SystemClock.elapsedRealtime(), null, false)
            rv.setViewVisibility(R.id.widget_chrono, View.GONE)
            rv.setTextViewText(R.id.widget_hint_cta, "")
            rv.setViewVisibility(R.id.widget_hint_cta, View.GONE)

            val ask = if (state.status == "ask") (state.ask ?: state.asks.firstOrNull()) else state.asks.firstOrNull()
            val lanes = laneCapacity(context, appWidgetId, ask != null)
            val shown = state.runningSessions.take(lanes)
            val hidden = (state.runningCount - shown.size).coerceAtLeast(0)
            val maxStartSec = shown.asSequence()
                .filter { it.startedAt > 0 }
                .map { (now - it.startedAt) / 1000 }
                .maxOrNull() ?: 0L
            val hasRuler = shown.size >= 2 && maxStartSec > 0
            val trackPx = laneTrackPx(context, appWidgetId)

            if (ask != null) {
                rv.setViewVisibility(R.id.widget_ask_row, View.VISIBLE)
                rv.setTextViewText(R.id.ask_title, ask.title.ifBlank { "有决策卡等待处理" })
                rv.setOnClickPendingIntent(
                    R.id.widget_ask_row,
                    buildOpenAppIntent(context, ask.sid, ask.cwd, ask.path, OPEN_REQ_CODE + REQ_ASK_ROW),
                )
            } else {
                rv.setViewVisibility(R.id.widget_ask_row, View.GONE)
            }

            if (hasRuler) {
                rv.setViewVisibility(R.id.widget_ruler, View.VISIBLE)
                rv.setTextViewText(R.id.ruler_0, "← ${rulerText(maxStartSec)}前开始")
                rv.setTextViewText(R.id.ruler_1, rulerText(maxStartSec * 2 / 3))
                rv.setTextViewText(R.id.ruler_2, rulerText(maxStartSec / 3))
                rv.setTextViewText(R.id.ruler_3, "现在")
            } else {
                rv.setViewVisibility(R.id.widget_ruler, View.GONE)
            }

            rv.removeAllViews(R.id.widget_rows)
            shown.forEachIndexed { i, s ->
                rv.addView(R.id.widget_rows, laneViews(context, s, now, hasRuler, maxStartSec, trackPx, i))
            }
            rv.setViewVisibility(R.id.widget_rows, if (shown.isEmpty()) View.GONE else View.VISIBLE)

            // 顶栏作用域:运行会话涉及的工作区去重
            val wsList = state.runningSessions.map { WidgetStore.workspaceLabel(it.cwd) }
                .filter { it.isNotBlank() }
                .distinct()
            rv.setTextViewText(
                R.id.widget_scope,
                when {
                    wsList.isEmpty() -> state.workspaceName.ifBlank { "PiBuddy" }
                    wsList.size <= 2 -> wsList.joinToString(" · ")
                    else -> "${wsList.size} 个工作区"
                },
            )

            rv.setViewVisibility(R.id.widget_footer, View.VISIBLE)
            if (hidden > 0) {
                rv.setTextViewText(R.id.widget_meta, "还有 $hidden 个运行中 · 打开列表 →")
                rv.setTextColor(R.id.widget_meta, color(context, R.color.widget_status_running))
                rv.setInt(R.id.widget_meta, "setPaintFlags", Paint.ANTI_ALIAS_FLAG or Paint.FAKE_BOLD_TEXT_FLAG)
                rv.setOnClickPendingIntent(
                    R.id.widget_footer,
                    buildOpenAppIntent(context, "", "", "", OPEN_REQ_CODE + REQ_OVERFLOW),
                )
            } else {
                rv.setTextViewText(R.id.widget_meta, formatUpdated(state.updatedAt, "运行中"))
                rv.setTextColor(R.id.widget_meta, color(context, R.color.widget_ink_faint))
                rv.setInt(R.id.widget_meta, "setPaintFlags", Paint.ANTI_ALIAS_FLAG)
            }
        }

        /** 单条泳道:标题 + 工具芯片 / 排队数 + 正计时,下方轨道色条按开始时刻偏移 */
        private fun laneViews(
            context: Context,
            s: WidgetSessionState,
            now: Long,
            hasRuler: Boolean,
            maxStartSec: Long,
            trackPx: Int,
            index: Int,
        ): RemoteViews {
            val lane = RemoteViews(context.packageName, R.layout.widget_lane)
            val thinking = s.tool.isBlank()
            lane.setTextViewText(R.id.lane_title, s.primaryTitle.ifBlank { "AI 正在处理任务" })

            if (s.tool.isNotBlank()) {
                lane.setViewVisibility(R.id.lane_tool, View.VISIBLE)
                lane.setTextViewText(R.id.lane_tool, s.tool)
                lane.setInt(R.id.lane_tool, "setMaxWidth", (trackPx * TOOL_MAX_WIDTH_RATIO).toInt())
            } else {
                lane.setViewVisibility(R.id.lane_tool, View.GONE)
            }

            if (s.queued > 0) {
                lane.setViewVisibility(R.id.lane_queue, View.VISIBLE)
                lane.setTextViewText(R.id.lane_queue, "排队 ${s.queued}")
            } else {
                lane.setViewVisibility(R.id.lane_queue, View.GONE)
            }

            if (s.startedAt in 1 until now) {
                val base = SystemClock.elapsedRealtime() - (now - s.startedAt)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                    lane.setChronometerCountDown(R.id.lane_chrono, false)
                }
                lane.setChronometer(R.id.lane_chrono, base, "%s", true)
                lane.setViewVisibility(R.id.lane_chrono, View.VISIBLE)
            } else {
                lane.setChronometer(R.id.lane_chrono, SystemClock.elapsedRealtime(), null, false)
                lane.setViewVisibility(R.id.lane_chrono, View.GONE)
            }
            lane.setTextColor(
                R.id.lane_chrono,
                color(context, if (thinking) R.color.widget_status_thinking else R.color.widget_status_running),
            )
            lane.setInt(
                R.id.lane_bar,
                "setBackgroundResource",
                if (thinking) R.drawable.widget_lane_bar_think else R.drawable.widget_lane_bar,
            )

            // 色条起点 = 1 − 已跑时长 / 总时长(总时长留 8% 余量);无刻度或未知开始时刻则从最左画起
            val elapsedSec = if (s.startedAt in 1 until now) (now - s.startedAt) / 1000 else 0L
            val leftPx = if (hasRuler && maxStartSec > 0 && elapsedSec > 0) {
                ((1.0 - elapsedSec / (maxStartSec * 1.08)) * trackPx).toInt().coerceIn(0, trackPx)
            } else {
                0
            }
            lane.setViewPadding(R.id.lane_track, leftPx, 0, 0, 0)

            lane.setOnClickPendingIntent(
                R.id.lane_root,
                buildOpenAppIntent(context, s.id, s.cwd, s.path, OPEN_REQ_CODE + REQ_ROW_BASE + index),
            )
            return lane
        }

        /** 最近完成态:最多两条已完成行,无 recent 时回退经典文案 */
        private fun renderRecent(context: Context, rv: RemoteViews, state: WidgetState, copy: BodyCopy, now: Long) {
            rv.setViewVisibility(R.id.widget_title, View.GONE)
            rv.setViewVisibility(R.id.widget_subtitle, View.GONE)
            rv.setViewVisibility(R.id.widget_running_bar, View.GONE)
            rv.setViewVisibility(R.id.widget_ask_row, View.GONE)
            rv.setViewVisibility(R.id.widget_ruler, View.GONE)
            rv.setChronometer(R.id.widget_chrono, SystemClock.elapsedRealtime(), null, false)
            rv.setViewVisibility(R.id.widget_chrono, View.GONE)

            rv.removeAllViews(R.id.widget_rows)
            state.recentSessions.take(RECENT_MAX_ROWS).forEachIndexed { i, s ->
                rv.addView(R.id.widget_rows, recentViews(context, s, now, i))
            }
            rv.setViewVisibility(R.id.widget_rows, View.VISIBLE)

            rv.setViewVisibility(R.id.widget_footer, View.VISIBLE)
            rv.setTextViewText(R.id.widget_meta, copy.meta)
            rv.setTextViewText(R.id.widget_hint_cta, copy.cta)
            rv.setTextColor(R.id.widget_hint_cta, color(context, copy.ctaColorRes))
        }

        private fun recentViews(context: Context, s: WidgetSessionState, now: Long, index: Int): RemoteViews {
            val row = RemoteViews(context.packageName, R.layout.widget_recent_row)
            row.setTextViewText(R.id.recent_check, if (s.aborted) "已中止" else "✓")
            row.setTextViewText(R.id.recent_title, s.primaryTitle.ifBlank { "已完成任务" })
            row.setTextViewText(R.id.recent_time, relativeTime(s.updatedAt, now))
            row.setTextViewText(R.id.recent_summary, s.answer.ifBlank { s.lastUser })
            row.setOnClickPendingIntent(
                R.id.recent_root,
                buildOpenAppIntent(context, s.id, s.cwd, s.path, OPEN_REQ_CODE + REQ_ROW_BASE + index),
            )
            return row
        }

        /** 泳道容量:可用高 = 最小高 − 根 padding/header/footer(74dp);先扣决策行,≥2 条泳道再扣刻度行 */
        private fun laneCapacity(context: Context, appWidgetId: Int, hasAsk: Boolean): Int {
            val bodyDp = optionMinDp(context, appWidgetId) - BODY_FIXED_DP
            val askDp = if (hasAsk) ASK_ROW_DP else 0
            val withoutRuler = (bodyDp - askDp) / LANE_ROW_DP
            val lanes = if (withoutRuler >= 2) (bodyDp - askDp - LANE_RULER_DP) / LANE_ROW_DP else withoutRuler
            return lanes.coerceIn(1, MAX_LANES)
        }

        /** 时间轨道宽度估算:取宽约束端点均值,扣左右 padding 与余量 */
        private fun laneTrackPx(context: Context, appWidgetId: Int): Int {
            val opts = try {
                AppWidgetManager.getInstance(context).getAppWidgetOptions(appWidgetId)
            } catch (_: Throwable) {
                null
            }
            val minW = opts?.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 0) ?: 0
            val maxW = opts?.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, minW) ?: minW
            val trackDp = ((minW + maxW) / 2f - 26f).coerceAtLeast(80f)
            return (trackDp * context.resources.displayMetrics.density).toInt()
        }

        private fun rulerText(sec: Long): String = when {
            sec < 60 -> "$sec 秒"
            sec < 3600 -> "${sec / 60} 分"
            else -> "${sec / 3600} 时 ${(sec % 3600) / 60} 分"
        }

        private fun relativeTime(at: Long, now: Long): String {
            if (at <= 0L) return ""
            val min = (now - at) / 60000
            return when {
                min < 1 -> "刚刚"
                min < 60 -> "$min 分前"
                min < 1440 -> "${min / 60} 小时前"
                else -> "${min / 1440} 天前"
            }
        }

        private fun formatUpdated(updatedAt: Long, fallback: String): String {
            if (updatedAt <= 0L) return fallback
            val hhmm = SimpleDateFormat("HH:mm", Locale.getDefault()).format(Date(updatedAt))
            return "更新于 $hhmm"
        }

        private data class Tuple5<A, B, C, D, E>(val a: A, val b: B, val c: C, val d: D, val e: E)
    }
}
