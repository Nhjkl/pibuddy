package dev.sean.pibuddy_app

import android.app.NotificationManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.view.View
import android.widget.RemoteViews
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors

/**
 * PiBuddy 4×2 运行态与决策卡桌面小组件(适配 OriginOS 原子风格)。
 * 支持:
 * - 实时展示待决策卡(最高优先)、AI 运行中、空闲/未读完成、离线状态;
 * - 桌面直接点选决策卡选项,无需打开 App 即可调用 ui_response 提交并刷新;
 * - 点击主体或「更多 →」通过 `pibuddy://open` 直跳目标工作区与会话。
 */
class PiBuddyWidgetProvider : AppWidgetProvider() {

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        val state = WidgetStore.loadState(context)
        val views = buildViews(context, state)
        for (id in appWidgetIds) {
            appWidgetManager.updateAppWidget(id, views)
        }
        // 已配置服务器时顺手后台拉一次最新态
        val cfg = WidgetStore.loadConfig(context)
        if (cfg.configured) {
            val pending = goAsync()
            executor.execute {
                try {
                    refreshFromServer(context, silentOffline = true)
                } finally {
                    pending.finish()
                }
            }
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)
        when (intent.action) {
            ACTION_REFRESH -> handleRefresh(context)
            ACTION_ANSWER -> handleAnswer(context, intent)
        }
    }

    private fun handleRefresh(context: Context) {
        val cfg = WidgetStore.loadConfig(context)
        val cur = WidgetStore.loadState(context)
        if (!cfg.configured) {
            updateAll(context)
            return
        }
        // 先给即时反馈,再在后台线程请求服务端
        renderAll(context, cur, banner = "刷新中…")
        val pending = goAsync()
        executor.execute {
            try {
                refreshFromServer(context, silentOffline = false)
            } finally {
                pending.finish()
            }
        }
    }

    private fun handleAnswer(context: Context, intent: Intent) {
        val sid = intent.getStringExtra(EXTRA_SID)?.trim().orEmpty()
        val reqId = intent.getStringExtra(EXTRA_REQ_ID)?.trim().orEmpty()
        val value = intent.getStringExtra(EXTRA_VALUE)?.trim().orEmpty()
        if (sid.isEmpty() || reqId.isEmpty() || value.isEmpty()) return

        val cfg = WidgetStore.loadConfig(context)
        val cur = WidgetStore.loadState(context)
        renderAll(context, cur, banner = "正在提交：$value…")

        val pending = goAsync()
        executor.execute {
            try {
                when (val res = WidgetClient.submitAnswer(cfg, sid, reqId, value)) {
                    AnswerResult.Ok -> {
                        cancelAskNotifications(context)
                        renderAll(context, cur, banner = "已选择：$value ✓")
                        // 稍等服务端推进状态后再拉最新快照(可能切回运行中或露出下一张卡)
                        try { Thread.sleep(450) } catch (_: InterruptedException) {}
                        refreshFromServer(context, silentOffline = true)
                    }
                    AnswerResult.Expired -> {
                        cancelAskNotifications(context)
                        renderAll(context, cur, banner = "该决策卡已处理，正在更新…")
                        refreshFromServer(context, silentOffline = true)
                    }
                    is AnswerResult.Error -> {
                        renderAll(context, cur, banner = "提交失败（${res.message}），请重试")
                    }
                }
            } finally {
                pending.finish()
            }
        }
    }

    private fun refreshFromServer(context: Context, silentOffline: Boolean) {
        val cfg = WidgetStore.loadConfig(context)
        val prev = WidgetStore.loadState(context)
        if (!cfg.configured) {
            updateAll(context)
            return
        }
        val next = WidgetClient.fetchStatus(cfg, prev)
        if (next != null) {
            WidgetStore.saveState(context, next)
            renderAll(context, next)
        } else if (!silentOffline) {
            val offline = prev.copy(status = "offline", updatedAt = System.currentTimeMillis())
            WidgetStore.saveState(context, offline)
            renderAll(context, offline)
        }
    }

    /** 桌面直接答完决策卡后,顺手清理通知栏里待答的 ask 通知 */
    private fun cancelAskNotifications(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            for (sbn in nm.activeNotifications) {
                if (sbn.notification.channelId == "ask") {
                    nm.cancel(sbn.tag, sbn.id)
                }
            }
        } catch (_: Throwable) {}
    }

    companion object {
        const val ACTION_REFRESH = "dev.sean.pibuddy_app.WIDGET_REFRESH"
        const val ACTION_ANSWER = "dev.sean.pibuddy_app.WIDGET_ANSWER"

        private const val EXTRA_SID = "sid"
        private const val EXTRA_REQ_ID = "req_id"
        private const val EXTRA_VALUE = "value"

        private val executor = Executors.newSingleThreadExecutor()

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
            if (!hasWidgets(context)) return
            val state = WidgetStore.loadState(context)
            renderAll(context, state)
        }

        /**
         * App 推送后台会话的 bgAsk 时往往只带标题不带选项;
         * 仅在桌面确实放了小组件时,由原生后台补拉一次完整选项并重绘。
         */
        fun fillMissingAskOptionsIfNeeded(context: Context) {
            if (!hasWidgets(context)) return
            val state = WidgetStore.loadState(context)
            val ask = state.ask ?: return
            if (ask.options.isNotEmpty()) return
            val cfg = WidgetStore.loadConfig(context)
            if (!cfg.configured) return
            executor.execute {
                val next = WidgetClient.fetchStatus(cfg, state) ?: return@execute
                WidgetStore.saveState(context, next)
                renderAll(context, next)
            }
        }

        private fun renderAll(context: Context, state: WidgetState, banner: String? = null) {
            val mgr = AppWidgetManager.getInstance(context)
            val ids = mgr.getAppWidgetIds(ComponentName(context, PiBuddyWidgetProvider::class.java))
            if (ids.isEmpty()) return
            val views = buildViews(context, state, banner)
            for (id in ids) {
                mgr.updateAppWidget(id, views)
            }
        }

        private fun buildViews(
            context: Context,
            state: WidgetState,
            banner: String? = null,
        ): RemoteViews {
            val rv = RemoteViews(context.packageName, R.layout.widget_pibuddy)

            // 刷新钮
            val refreshIntent = Intent(context, PiBuddyWidgetProvider::class.java).apply {
                action = ACTION_REFRESH
            }
            val refreshPi = PendingIntent.getBroadcast(
                context,
                1001,
                refreshIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            rv.setOnClickPendingIntent(R.id.widget_refresh, refreshPi)

            // 卡片主体直跳(优先跳决策卡/运行中会话,其余直接进 App)
            val openPi = buildOpenPendingIntent(context, state)
            rv.setOnClickPendingIntent(R.id.widget_body, openPi)
            rv.setOnClickPendingIntent(R.id.widget_header, openPi)
            rv.setOnClickPendingIntent(R.id.widget_footer, openPi)

            // 顶栏状态点与文字
            val dotRes: Int
            val statusText: String
            val statusColor: Int
            when (state.status) {
                "ask" -> {
                    dotRes = R.drawable.widget_dot_ask
                    statusText = if (state.askCount > 1) "待决策 · ${state.askCount}" else "待决策"
                    statusColor = context.getColor(R.color.widget_status_ask)
                }
                "running" -> {
                    dotRes = R.drawable.widget_dot_running
                    statusText = if (state.runningCount > 1) "运行中 · ${state.runningCount}" else "运行中"
                    statusColor = context.getColor(R.color.widget_status_running)
                }
                "idle" -> {
                    dotRes = R.drawable.widget_dot_idle
                    statusText = "空闲就绪"
                    statusColor = context.getColor(R.color.widget_status_idle)
                }
                "unconfigured" -> {
                    dotRes = R.drawable.widget_dot_offline
                    statusText = "未配置"
                    statusColor = context.getColor(R.color.widget_status_offline)
                }
                else -> {
                    dotRes = R.drawable.widget_dot_offline
                    statusText = "未连接"
                    statusColor = context.getColor(R.color.widget_status_offline)
                }
            }
            rv.setImageViewResource(R.id.widget_dot, dotRes)
            rv.setTextViewText(R.id.widget_status, statusText)
            rv.setTextColor(R.id.widget_status, statusColor)

            val scopeText = buildScopeText(state)
            rv.setTextViewText(R.id.widget_scope, scopeText)

            // 主体内容 + 底部区
            val ask = state.ask
            if (state.status == "ask" && ask != null) {
                rv.setTextViewText(R.id.widget_title, ask.title.ifBlank { "等待你的选择" })
                if (!banner.isNullOrBlank()) {
                    rv.setViewVisibility(R.id.widget_subtitle, View.VISIBLE)
                    rv.setTextViewText(R.id.widget_subtitle, banner)
                    rv.setViewVisibility(R.id.widget_options, View.GONE)
                    rv.setViewVisibility(R.id.widget_footer, View.VISIBLE)
                    rv.setTextViewText(R.id.widget_pill, "点击进入会话")
                    rv.setTextViewText(R.id.widget_time, formatTime(state.updatedAt))
                } else if (ask.options.isNotEmpty() && ask.reqId.isNotBlank()) {
                    rv.setViewVisibility(R.id.widget_subtitle, View.GONE)
                    rv.setViewVisibility(R.id.widget_footer, View.GONE)
                    rv.setViewVisibility(R.id.widget_options, View.VISIBLE)
                    bindAskOptions(context, rv, ask, openPi)
                } else {
                    // 后台决策卡尚未拉到选项时,引导点开直跳或刷一下
                    rv.setViewVisibility(R.id.widget_subtitle, View.VISIBLE)
                    rv.setTextViewText(R.id.widget_subtitle, "点击卡片直接打开决策卡")
                    rv.setViewVisibility(R.id.widget_options, View.GONE)
                    rv.setViewVisibility(R.id.widget_footer, View.VISIBLE)
                    rv.setTextViewText(R.id.widget_pill, "去选择 →")
                    rv.setTextViewText(R.id.widget_time, formatTime(state.updatedAt))
                }
            } else {
                rv.setViewVisibility(R.id.widget_options, View.GONE)
                rv.setViewVisibility(R.id.widget_footer, View.VISIBLE)
                rv.setViewVisibility(R.id.widget_subtitle, View.VISIBLE)
                when (state.status) {
                    "running" -> {
                        rv.setTextViewText(
                            R.id.widget_title,
                            state.sessionName.ifBlank { "AI 任务执行中" },
                        )
                        rv.setTextViewText(
                            R.id.widget_subtitle,
                            banner ?: if (state.unreadCount > 0) {
                                "另有 ${state.unreadCount} 条已完成结果待查看"
                            } else {
                                "正在处理中，可随时点开查看进度"
                            },
                        )
                        rv.setTextViewText(R.id.widget_pill, state.workspaceName)
                    }
                    "idle" -> {
                        if (state.unreadCount > 0) {
                            rv.setTextViewText(R.id.widget_title, "有 ${state.unreadCount} 个任务已完成")
                            rv.setTextViewText(
                                R.id.widget_subtitle,
                                banner ?: state.sessionName.ifBlank { "点击打开 PiBuddy 查看结果" },
                            )
                            rv.setTextViewText(R.id.widget_pill, "查看结果 →")
                        } else {
                            rv.setTextViewText(
                                R.id.widget_title,
                                state.sessionName.ifBlank { "等待新指令" },
                            )
                            rv.setTextViewText(
                                R.id.widget_subtitle,
                                banner ?: "服务在线 · 随时发起新任务",
                            )
                            rv.setTextViewText(R.id.widget_pill, state.workspaceName)
                        }
                    }
                    "unconfigured" -> {
                        rv.setTextViewText(R.id.widget_title, "打开 PiBuddy 配置服务器")
                        rv.setTextViewText(R.id.widget_subtitle, "配置完成后自动同步运行态与决策卡")
                        rv.setTextViewText(R.id.widget_pill, "去配置 →")
                    }
                    else -> {
                        rv.setTextViewText(R.id.widget_title, "暂时无法连接服务器")
                        rv.setTextViewText(
                            R.id.widget_subtitle,
                            banner ?: "检查网络或点击右上角刷新重试",
                        )
                        rv.setTextViewText(R.id.widget_pill, "重试 / 打开")
                    }
                }
                rv.setTextViewText(R.id.widget_time, formatTime(state.updatedAt))
            }

            return rv
        }

        private fun bindAskOptions(
            context: Context,
            rv: RemoteViews,
            ask: WidgetAskState,
            openPi: PendingIntent,
        ) {
            val slotIds = intArrayOf(R.id.widget_opt_0, R.id.widget_opt_1, R.id.widget_opt_2)
            val opts = ask.options
            val recIdx = ask.recommended.coerceIn(0, (opts.size - 1).coerceAtLeast(0))

            // 最多 3 颗胶囊:选项 ≤3 全部直接放上桌面;4 项时优先放前 2 项(若推荐项在后面则把推荐项置顶),末颗放「更多 →」
            data class Slot(val label: String, val value: String?, val recommended: Boolean)
            val slots = mutableListOf<Slot>()
            if (opts.size <= 3) {
                for (i in opts.indices) {
                    slots += Slot(opts[i], opts[i], i == recIdx)
                }
            } else {
                val chosenIndices = LinkedHashSet<Int>()
                chosenIndices.add(recIdx)
                for (i in opts.indices) {
                    if (chosenIndices.size >= 2) break
                    chosenIndices.add(i)
                }
                for (i in chosenIndices) {
                    slots += Slot(opts[i], opts[i], i == recIdx)
                }
                slots += Slot("更多 →", null, false)
            }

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
                if (slot.value == null) {
                    rv.setOnClickPendingIntent(viewId, openPi)
                } else {
                    val ansIntent = Intent(context, PiBuddyWidgetProvider::class.java).apply {
                        action = ACTION_ANSWER
                        // 唯一 data Uri 避免 Android 复用不同选项的 PendingIntent
                        data = Uri.parse("pibuddy-widget://answer/${ask.reqId}/$i")
                        putExtra(EXTRA_SID, ask.sid)
                        putExtra(EXTRA_REQ_ID, ask.reqId)
                        putExtra(EXTRA_VALUE, slot.value)
                    }
                    val pi = PendingIntent.getBroadcast(
                        context,
                        2000 + i,
                        ansIntent,
                        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                    )
                    rv.setOnClickPendingIntent(viewId, pi)
                }
            }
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
                3001,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        }

        private fun buildScopeText(state: WidgetState): String {
            val ws = state.workspaceName.ifBlank { "PiBuddy" }
            val ask = state.ask
            if (state.status == "ask" && ask != null) {
                val sName = ask.sessionName
                return if (sName.isNotBlank() && sName != ws) "$ws · $sName" else ws
            }
            return ws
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
    }
}
