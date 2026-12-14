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
import android.view.View
import android.widget.RemoteViews
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors

/**
 * PiBuddy 极简桌面状态条(4×1 紧凑条 / 4×2 详情条,自动跟随系统深浅色):
 * - 展示四种核心运行态:待决策(最高优先) / 运行中 / 在线就绪 / 离线(未配置);
 * - 点击整卡直达对应会话(或打开 App),右上角刷新钮手动对齐服务端;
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
        /** 4×1 紧凑态高度上限(dp):小于该值时只显示顶栏 + 单行标题,4×2 起展开副标题与底栏 */
        private const val COMPACT_MAX_HEIGHT_DP = 95
        private const val POLL_SCREEN_ON_MS = 30_000L
        private const val POLL_SCREEN_OFF_MS = 150_000L
        private const val IDLE_POLL_MS = 900_000L
        private const val SCREEN_ON_STALE_MS = 60_000L
        private const val ALARM_REQ_CODE = 5001
        private const val REFRESH_REQ_CODE = 5002
        private const val OPEN_REQ_CODE = 5003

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
         * 边沿检测:刚收尾的会话与新决策卡。App 不在前台时经 AskNotifier 弹交互通知,
         * App 进程不在时一并累加未读计数。
         */
        private fun reconcileEdges(context: Context, prev: WidgetState, next: WidgetState): WidgetState {
            val appAlive = MainActivity.isAlive
            val appForeground = MainActivity.isForeground
            var unread = next.unreadCount

            val nowRunningIds = next.runningSessions.mapNotNull { it.id.ifBlank { null } }.toSet()
            for (r in prev.runningSessions) {
                if (r.id.isBlank() || r.id in nowRunningIds) continue
                val settled = next.recentSessions.firstOrNull { it.id == r.id } ?: continue
                if (settled.updatedAt <= 0L) continue
                if (!WidgetStore.markDoneSeenIfNew(context, r.id, settled.updatedAt)) continue
                if (!appAlive) unread += 1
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

        private fun isCompact(context: Context, appWidgetId: Int): Boolean {
            val h = try {
                AppWidgetManager.getInstance(context)
                    .getAppWidgetOptions(appWidgetId)
                    .getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 0)
            } catch (_: Throwable) {
                0
            }
            return h in 1 until COMPACT_MAX_HEIGHT_DP
        }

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

            // 背景、状态点、状态徽章与文字色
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

            // 主标题、副标题、底栏元信息与动作文字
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
                    title = if (state.runningCount > 1) "$name 等 ${state.runningCount} 个任务" else name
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

            rv.setTextViewText(R.id.widget_title, title)
            rv.setInt(R.id.widget_title, "setMaxLines", if (compact) 1 else 2)

            if (compact) {
                rv.setViewVisibility(R.id.widget_subtitle, View.GONE)
                rv.setViewVisibility(R.id.widget_running_bar, View.GONE)
                rv.setViewVisibility(R.id.widget_footer, View.GONE)
                rv.setChronometer(R.id.widget_chrono, SystemClock.elapsedRealtime(), null, false)
                rv.setViewVisibility(R.id.widget_chrono, View.GONE)
            } else {
                rv.setTextViewText(R.id.widget_subtitle, subtitle)
                rv.setViewVisibility(R.id.widget_subtitle, if (subtitle.isNotBlank()) View.VISIBLE else View.GONE)
                rv.setViewVisibility(
                    R.id.widget_running_bar,
                    if (state.status == "running") View.VISIBLE else View.GONE,
                )
                rv.setViewVisibility(R.id.widget_footer, View.VISIBLE)
                rv.setTextViewText(R.id.widget_meta, meta)
                rv.setTextViewText(R.id.widget_hint_cta, cta)
                rv.setTextColor(R.id.widget_hint_cta, color(context, ctaColorRes))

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

            // 整卡点击进入 App(有目标会话时直达该会话)
            val targetSid = ask?.sid?.ifBlank { null } ?: state.sessionId
            val targetCwd = ask?.cwd?.ifBlank { null } ?: state.cwd
            val targetPath = ask?.path?.ifBlank { null } ?: state.sessionPath
            rv.setOnClickPendingIntent(
                android.R.id.background,
                buildOpenAppIntent(context, targetSid, targetCwd, targetPath),
            )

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

        private fun buildOpenAppIntent(context: Context, sid: String, cwd: String, path: String): PendingIntent {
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
                OPEN_REQ_CODE,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        }

        private fun formatUpdated(updatedAt: Long, fallback: String): String {
            if (updatedAt <= 0L) return fallback
            val hhmm = SimpleDateFormat("HH:mm", Locale.getDefault()).format(Date(updatedAt))
            return "更新于 $hhmm"
        }

        private data class Tuple5<A, B, C, D, E>(val a: A, val b: B, val c: C, val d: D, val e: E)
    }
}
