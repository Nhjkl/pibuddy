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
import android.util.TypedValue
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
        val listMode = isListMode(state)
        for (id in appWidgetIds) {
            appWidgetManager.updateAppWidget(id, buildViews(context, state, id))
        }
        if (listMode && Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            @Suppress("DEPRECATION")
            appWidgetManager.notifyAppWidgetViewDataChanged(appWidgetIds, R.id.widget_running_list)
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
        @Volatile
        private var lastBgRefreshAt = 0L

        private fun isListMode(state: WidgetState): Boolean =
            state.status == "running" && state.runningSessions.size > 1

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
            refreshFromServerInBackground(context)
        }

        /**
         * App 前台推送的快照只描述「当前会话」:与本地已知的并发运行列表合并后立即重绘,
         * 再后台向服务端拉一次真实的多会话列表对齐(静默,离线不覆盖)。
         */
        fun syncFromApp(context: Context, rawJson: String) {
            val prev = WidgetStore.loadState(context)
            val incoming = WidgetStore.decodeState(rawJson) ?: return
            val merged = WidgetStore.mergeFromApp(prev, incoming)
            WidgetStore.saveState(context, merged) // 没放小组件也落盘,后续添加时 onUpdate 直接有最新态
            if (!hasWidgets(context)) return
            renderAll(context, merged)
            refreshFromServerInBackground(context)
        }

        /**
         * App 切到后台时主动向服务端对齐一次最新并发会话列表(2s 节流,无小组件则跳过)。
         */
        fun refreshIfHasWidgets(context: Context) {
            if (!hasWidgets(context)) return
            val now = System.currentTimeMillis()
            if (now - lastBgRefreshAt < 2000L) return
            lastBgRefreshAt = now
            refreshFromServerInBackground(context)
        }

        private fun refreshFromServerInBackground(context: Context) {
            val cfg = WidgetStore.loadConfig(context)
            if (!cfg.configured) return
            lastBgRefreshAt = System.currentTimeMillis()
            executor.execute {
                val cur = WidgetStore.loadState(context)
                val next = WidgetClient.fetchStatus(cfg, cur) ?: return@execute
                WidgetStore.saveState(context, next)
                renderAll(context, next)
            }
        }

        private fun renderAll(context: Context, state: WidgetState, banner: String? = null) {
            val mgr = AppWidgetManager.getInstance(context)
            val ids = mgr.getAppWidgetIds(ComponentName(context, PiBuddyWidgetProvider::class.java))
            if (ids.isEmpty()) return
            val listMode = isListMode(state)
            for (id in ids) {
                mgr.updateAppWidget(id, buildViews(context, state, id, banner))
            }
            if (listMode && Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
                @Suppress("DEPRECATION")
                mgr.notifyAppWidgetViewDataChanged(ids, R.id.widget_running_list)
            }
        }

        private fun buildViews(
            context: Context,
            state: WidgetState,
            appWidgetId: Int,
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
            rv.setOnClickPendingIntent(R.id.widget_banner, openPi)

            // 多会话并发:中区整块换成可滚动 ListView(展示全部运行中会话,每行独立直跳对应会话)
            val listMode = isListMode(state)
            rv.setViewVisibility(R.id.widget_running_list, if (listMode) View.VISIBLE else View.GONE)
            rv.setViewVisibility(R.id.widget_body, if (listMode) View.GONE else View.VISIBLE)
            if (listMode) bindRunningList(context, rv, state, appWidgetId)

            // 按状态切换语义卡片底板、状态徽章与运行微光条
            val cardBgRes: Int
            val badgeBgRes: Int
            val dotRes: Int
            val statusText: String
            val statusColor: Int
            when (state.status) {
                "ask" -> {
                    cardBgRes = R.drawable.widget_bg_ask
                    badgeBgRes = R.drawable.widget_badge_ask
                    dotRes = R.drawable.widget_dot_ask
                    statusText = if (state.askCount > 1) "待决策 · ${state.askCount}" else "待决策"
                    statusColor = context.getColor(R.color.widget_status_ask)
                }
                "running" -> {
                    cardBgRes = R.drawable.widget_bg_running
                    badgeBgRes = R.drawable.widget_badge_running
                    dotRes = R.drawable.widget_dot_running
                    statusText = if (state.runningCount > 1) "运行中 · ${state.runningCount}" else "运行中"
                    statusColor = context.getColor(R.color.widget_status_running)
                }
                "idle" -> {
                    cardBgRes = R.drawable.widget_bg
                    badgeBgRes = R.drawable.widget_badge_idle
                    dotRes = R.drawable.widget_dot_idle
                    statusText = if (state.unreadCount > 0) "已完成 · ${state.unreadCount}" else "在线就绪"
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
                if (state.status == "running") View.VISIBLE else View.GONE,
            )

            rv.setTextViewText(R.id.widget_scope, buildScopeText(state))

            val timeLabel = formatTime(state.updatedAt)
            val ask = state.ask
            if (state.status == "ask" && ask != null) {
                rv.setTextViewText(R.id.widget_title, ask.title.ifBlank { "等待你的选择" })
                val askSub = buildAskHint(ask, state.askCount)
                if (askSub != null) {
                    rv.setViewVisibility(R.id.widget_subtitle, View.VISIBLE)
                    rv.setTextViewText(R.id.widget_subtitle, askSub)
                } else {
                    rv.setViewVisibility(R.id.widget_subtitle, View.GONE)
                }

                if (!banner.isNullOrBlank()) {
                    // 等高反馈胶囊替代选项行,卡片高度纹丝不动
                    rv.setViewVisibility(R.id.widget_options, View.GONE)
                    rv.setViewVisibility(R.id.widget_footer, View.GONE)
                    rv.setViewVisibility(R.id.widget_banner, View.VISIBLE)
                    rv.setTextViewText(R.id.widget_banner, banner)
                } else if (ask.options.isNotEmpty() && ask.reqId.isNotBlank()) {
                    rv.setViewVisibility(R.id.widget_banner, View.GONE)
                    rv.setViewVisibility(R.id.widget_footer, View.GONE)
                    rv.setViewVisibility(R.id.widget_options, View.VISIBLE)
                    bindAskOptions(context, rv, ask, openPi)
                } else {
                    rv.setViewVisibility(R.id.widget_banner, View.GONE)
                    rv.setViewVisibility(R.id.widget_options, View.GONE)
                    rv.setViewVisibility(R.id.widget_footer, View.VISIBLE)
                    rv.setTextViewText(
                        R.id.widget_meta,
                        if (timeLabel.isNotEmpty()) "点击进入查看全部选项 · $timeLabel" else "点击进入查看全部选项",
                    )
                    bindFooterAction(context, rv, "去选择 →", highlighted = true, pi = openPi)
                }
            } else {
                rv.setViewVisibility(R.id.widget_options, View.GONE)
                rv.setViewVisibility(R.id.widget_subtitle, View.VISIBLE)
                if (!banner.isNullOrBlank()) {
                    rv.setViewVisibility(R.id.widget_footer, View.GONE)
                    rv.setViewVisibility(R.id.widget_banner, View.VISIBLE)
                    rv.setTextViewText(R.id.widget_banner, banner)
                } else {
                    rv.setViewVisibility(R.id.widget_banner, View.GONE)
                    rv.setViewVisibility(R.id.widget_footer, View.VISIBLE)
                }

                when (state.status) {
                    "running" -> {
                        if (state.runningSessions.size > 1) {
                            rv.setTextViewText(
                                R.id.widget_meta,
                                if (timeLabel.isNotEmpty()) "${state.runningSessions.size} 个会话运行中 · $timeLabel" else "${state.runningSessions.size} 个会话运行中",
                            )
                            bindFooterAction(context, rv, "打开 →", highlighted = false, pi = openPi)
                            return rv
                        }
                        val (title, promptSub) = resolveTitleAndPrompt(state, "AI 任务执行中")
                        rv.setTextViewText(R.id.widget_title, title)
                        rv.setTextViewText(
                            R.id.widget_subtitle,
                            promptSub.ifBlank {
                                if (state.unreadCount > 0) {
                                    "另有 ${state.unreadCount} 条完成结果待查看"
                                } else {
                                    "正在后台持续处理，点开看实时输出"
                                }
                            },
                        )
                        val meta = when {
                            promptSub.isNotBlank() && state.unreadCount > 0 ->
                                if (timeLabel.isNotEmpty()) "另有 ${state.unreadCount} 条未读 · $timeLabel" else "另有 ${state.unreadCount} 条未读"
                            timeLabel.isNotEmpty() -> "已同步 · $timeLabel"
                            else -> "持续同步中"
                        }
                        rv.setTextViewText(R.id.widget_meta, meta)
                        bindFooterAction(context, rv, "查看进度 →", highlighted = true, pi = openPi)
                    }
                    "idle" -> {
                        if (state.unreadCount > 0) {
                            val (title, promptSub) = resolveTitleAndPrompt(
                                state,
                                "有 ${state.unreadCount} 个任务已完成",
                            )
                            rv.setTextViewText(R.id.widget_title, title)
                            rv.setTextViewText(
                                R.id.widget_subtitle,
                                promptSub.ifBlank { "${state.unreadCount} 条最新回复等待查看" },
                            )
                            rv.setTextViewText(
                                R.id.widget_meta,
                                if (timeLabel.isNotEmpty()) "更新于 $timeLabel" else "服务在线",
                            )
                            bindFooterAction(context, rv, "查看结果 →", highlighted = true, pi = openPi)
                        } else {
                            val (title, promptSub) = resolveTitleAndPrompt(state, "等待新指令")
                            rv.setTextViewText(R.id.widget_title, title)
                            rv.setTextViewText(
                                R.id.widget_subtitle,
                                promptSub.ifBlank { "服务在线 · 随时可继续对话或派发新任务" },
                            )
                            rv.setTextViewText(
                                R.id.widget_meta,
                                if (timeLabel.isNotEmpty()) "上次同步 · $timeLabel" else "服务在线",
                            )
                            bindFooterAction(context, rv, "打开 →", highlighted = false, pi = openPi)
                        }
                    }
                    "unconfigured" -> {
                        rv.setTextViewText(R.id.widget_title, "打开 PiBuddy 连接服务器")
                        rv.setTextViewText(R.id.widget_subtitle, "配置完成后自动同步运行态与决策卡")
                        rv.setTextViewText(R.id.widget_meta, "尚未配置连接")
                        bindFooterAction(context, rv, "去配置 →", highlighted = true, pi = openPi)
                    }
                    else -> {
                        rv.setTextViewText(R.id.widget_title, "暂时无法连接服务器")
                        rv.setTextViewText(R.id.widget_subtitle, "请检查网络或服务是否在线")
                        rv.setTextViewText(
                            R.id.widget_meta,
                            if (timeLabel.isNotEmpty()) "上次尝试 · $timeLabel" else "连接断开",
                        )
                        // 离线态底栏动作直接一键重试刷新,拇指直达
                        bindFooterAction(context, rv, "立即重试", highlighted = true, pi = refreshPi)
                    }
                }
            }

            return rv
        }

        /**
         * 并发会话可滚动 ListView:展示全部运行中会话(无行数截断),每行通过 FillInIntent
         * 直跳对应会话。Android 12+ 使用 RemoteCollectionItems 内联推送,避免 ROM 杀后台后
         * RemoteViewsService 绑定滞后;旧系统走 PiBuddyWidgetService 兜底。
         */
        private fun bindRunningList(
            context: Context,
            rv: RemoteViews,
            state: WidgetState,
            appWidgetId: Int,
        ) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val builder = RemoteViews.RemoteCollectionItems.Builder()
                    .setHasStableIds(true)
                    .setViewTypeCount(1)
                val used = HashSet<Long>(state.runningSessions.size)
                val showWs = PiBuddyWidgetService.showWorkspaceColumn(state.runningSessions)
                state.runningSessions.forEachIndexed { index, session ->
                    val itemId = PiBuddyWidgetService.stableId(session, index, used)
                    builder.addItem(itemId, PiBuddyWidgetService.buildSessionRow(context, session, showWs))
                }
                rv.setRemoteAdapter(R.id.widget_running_list, builder.build())
            } else {
                val svc = Intent(context, PiBuddyWidgetService::class.java).apply {
                    putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, appWidgetId)
                    data = Uri.parse(toUri(Intent.URI_INTENT_SCHEME))
                }
                @Suppress("DEPRECATION")
                rv.setRemoteAdapter(R.id.widget_running_list, svc)
            }

            // 模板必须为显式 Intent + FLAG_MUTABLE(API 31+),否则系统不会把行内的 FillInIntent 合并进去
            val templateIntent = Intent(context, MainActivity::class.java).apply {
                action = Intent.ACTION_VIEW
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
            val templatePi = PendingIntent.getActivity(context, 4001, templateIntent, flags)
            rv.setPendingIntentTemplate(R.id.widget_running_list, templatePi)
        }

        private fun bindFooterAction(
            context: Context,
            rv: RemoteViews,
            label: String,
            highlighted: Boolean,
            pi: PendingIntent,
        ) {
            rv.setTextViewText(R.id.widget_action, label)
            rv.setInt(
                R.id.widget_action,
                "setBackgroundResource",
                if (highlighted) R.drawable.widget_opt_rec_bg else R.drawable.widget_chip_bg,
            )
            rv.setTextColor(
                R.id.widget_action,
                context.getColor(
                    if (highlighted) R.color.widget_accent_ink else R.color.widget_ink,
                ),
            )
            rv.setOnClickPendingIntent(R.id.widget_action, pi)
        }

        private fun buildAskHint(ask: WidgetAskState, askCount: Int): String? {
            val now = System.currentTimeMillis()
            val deadline = ask.deadline
            if (deadline != null && deadline > now) {
                val sec = ((deadline - now + 500) / 1000).coerceAtLeast(1)
                return if (sec <= 60) "约 ${sec}s 后将自动选择推荐项" else "含自动推荐倒计时 · 点击可立即选择"
            }
            if (ask.hint.isNotBlank()) return ask.hint
            if (askCount > 1) return "当前还有 ${askCount - 1} 张决策卡排队等待"
            return null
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

            // 最多 3 颗胶囊:选项 ≤3 全部直接放上桌面;4 项时优先放推荐项 + 另一项,末颗放「更多 →」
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
            // 3 颗横排时略微收紧字号(11.5sp),降低长中文截断率;2 颗时用 12.5sp 更舒展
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
            // 多会话并发:顶栏按工作区去重汇总,不偏向某一个会话
            if (state.status == "running" && state.runningSessions.size > 1) {
                val labels = state.runningSessions
                    .map { WidgetStore.workspaceLabel(it.cwd) }
                    .filter { it.isNotBlank() && it != "工作区" }
                    .distinct()
                return when (labels.size) {
                    0 -> "${state.runningSessions.size} 个会话"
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
    }
}
