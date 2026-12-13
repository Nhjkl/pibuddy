package dev.sean.pibuddy_app

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.view.View
import android.widget.RemoteViews
import android.widget.RemoteViewsService

/**
 * 桌面小组件任务合流列表适配器(待决策 / 运行中 / 最近):
 * - Android 12+ 直接由 PiBuddyWidgetProvider 用 RemoteCollectionItems 内联推送,避免 ROM 杀后台后绑定失败;
 * - Android 12 以下走此 RemoteViewsService + RemoteViewsFactory 驱动可滚动 ListView。
 */
class PiBuddyWidgetService : RemoteViewsService() {
    override fun onGetViewFactory(intent: Intent): RemoteViewsFactory =
        RunningSessionsFactory(applicationContext, intent.getStringExtra(EXTRA_MODE) ?: MODE_RUNNING)

    companion object {
        /** 列表形态(与 PiBuddyWidgetProvider.listModeFor 一致):决定工厂从快照里取哪一组条目 */
        const val EXTRA_MODE = "mode"
        const val MODE_RUNNING = "running"
        const val MODE_UNIFIED = "unified"
        const val MODE_BESIDE_ASK = "beside_ask"
        const val MODE_BESIDE_RUNNING = "beside_running"

        /**
         * 列表行不再逐行标工作区时把宽度全让给文本:全部同一工作区时顶栏已显示。
         * 跨工作区时每行右侧保留工作区短名以示区分
         */
        fun showWorkspaceColumn(sessions: List<WidgetSessionState>): Boolean {
            val labels = sessions.map { WidgetStore.workspaceLabel(it.cwd) }.filter { it.isNotBlank() }.toSet()
            return labels.size > 1
        }

        /** 行尾状态标签:待决策 / 已运行时长(+排队数) / 相对时间 */
        fun kindLabel(item: WidgetSessionState, now: Long): String = when (item.kind) {
            WidgetSessionState.KIND_ASK -> "待决策"
            WidgetSessionState.KIND_RUNNING -> {
                val elapsed = WidgetStore.elapsedLabel(item.startedAt, now)
                when {
                    elapsed.isNotEmpty() && item.queued > 0 -> "已跑 $elapsed · +${item.queued}"
                    elapsed.isNotEmpty() -> "已跑 $elapsed"
                    item.queued > 0 -> "排队 ${item.queued}"
                    else -> "运行中"
                }
            }
            WidgetSessionState.KIND_RECENT -> if (item.aborted) "已中止" else relativeTime(item.updatedAt, now)
            else -> relativeTime(item.updatedAt, now)
        }

        fun relativeTime(ts: Long, now: Long): String {
            if (ts <= 0L) return "最近"
            val diff = now - ts
            return when {
                diff < 45_000L -> "刚刚"
                diff < 3_600_000L -> "${(diff / 60_000L).coerceAtLeast(1)}分钟前"
                diff < 86_400_000L -> "${diff / 3_600_000L}小时前"
                else -> "最近"
            }
        }

        fun buildSessionRow(context: Context, session: WidgetSessionState, showWs: Boolean): RemoteViews {
            val now = System.currentTimeMillis()
            val row = RemoteViews(context.packageName, R.layout.widget_session_item)
            val theme = WidgetTheme.resolve(context)
            val rowBg = when (session.kind) {
                WidgetSessionState.KIND_ASK -> theme.rowAskBg
                WidgetSessionState.KIND_RUNNING -> theme.rowRunBg
                else -> theme.rowRecentBg
            }
            row.setInt(R.id.widget_run_item_root, "setBackgroundResource", rowBg)

            val title = when {
                session.kind == WidgetSessionState.KIND_ASK -> session.name.ifBlank { "等待你的选择" }
                else -> session.primaryTitle.ifBlank { if (session.kind == WidgetSessionState.KIND_RECENT) "最近会话" else "未命名会话" }
            }
            row.setTextViewText(R.id.widget_run_item_name, title)

            val activeTool = if (session.kind == WidgetSessionState.KIND_RUNNING) session.tool.trim() else ""
            val activeSnippet = if (session.kind == WidgetSessionState.KIND_RUNNING) session.snippet.trim() else ""
            val recentAnswer = if (session.kind == WidgetSessionState.KIND_RECENT) session.answer.trim() else ""
            val sub = when {
                activeTool.isNotEmpty() -> "⚡ ${activeTool.take(36)}"
                activeSnippet.isNotEmpty() -> "✎ $activeSnippet"
                session.kind == WidgetSessionState.KIND_ASK -> session.lastUser
                recentAnswer.isNotEmpty() -> (if (session.aborted) "⏹ " else "✓ ") + recentAnswer
                else -> session.secondaryText
            }
            if (sub.isNotBlank()) {
                row.setViewVisibility(R.id.widget_run_item_sub, View.VISIBLE)
                row.setTextViewText(R.id.widget_run_item_sub, sub)
                WidgetTheme.setTextColorRes(
                    context,
                    row,
                    R.id.widget_run_item_sub,
                    if (activeTool.isNotEmpty()) theme.toolInk else theme.inkMuted,
                )
            } else {
                row.setViewVisibility(R.id.widget_run_item_sub, View.GONE)
            }
            val ws = WidgetStore.workspaceLabel(session.cwd)
            if (showWs && ws.isNotBlank() && ws != "工作区") {
                row.setViewVisibility(R.id.widget_run_item_ws, View.VISIBLE)
                row.setTextViewText(R.id.widget_run_item_ws, ws)
            } else {
                row.setViewVisibility(R.id.widget_run_item_ws, View.GONE)
            }
            val tag = kindLabel(session, now)
            if (tag.isNotBlank()) {
                row.setViewVisibility(R.id.widget_run_item_tag, View.VISIBLE)
                row.setTextViewText(R.id.widget_run_item_tag, tag)
                WidgetTheme.setTextColorRes(
                    context,
                    row,
                    R.id.widget_run_item_tag,
                    when (session.kind) {
                        WidgetSessionState.KIND_ASK -> theme.statusAsk
                        WidgetSessionState.KIND_RUNNING -> theme.statusRunning
                        else -> theme.inkFaint
                    },
                )
            } else {
                row.setViewVisibility(R.id.widget_run_item_tag, View.GONE)
            }
            row.setImageViewResource(
                R.id.widget_run_item_dot,
                when (session.kind) {
                    WidgetSessionState.KIND_ASK -> theme.dotAsk
                    WidgetSessionState.KIND_RUNNING -> theme.dotRunning
                    else -> theme.dotIdle
                },
            )
            WidgetTheme.setTextColorRes(context, row, R.id.widget_run_item_name, theme.ink)
            WidgetTheme.setTextColorRes(context, row, R.id.widget_run_item_ws, theme.inkFaint)
            WidgetTheme.setTextColorRes(context, row, R.id.widget_run_item_chevron, theme.inkFaint)

            // 填充到 PendingIntentTemplate 的目标会话直跳链接;无 id/path 的兜底项仅拉起 App
            val fillIn = Intent().apply {
                if (session.cwd.isNotBlank() && (session.id.isNotBlank() || session.path.isNotBlank())) {
                    val uri = Uri.Builder()
                        .scheme("pibuddy")
                        .authority("open")
                        .appendQueryParameter("sid", session.id)
                        .appendQueryParameter("cwd", session.cwd)
                        .appendQueryParameter("path", session.path)
                        .build()
                    data = uri
                    putExtra(MainActivity.EXTRA_WIDGET_LINK, uri.toString())
                }
            }
            row.setOnClickFillInIntent(R.id.widget_run_item_root, fillIn)
            return row
        }

        fun stableId(session: WidgetSessionState, index: Int, used: MutableSet<Long>): Long {
            val key = session.id.ifBlank { session.path.ifBlank { "${session.cwd}#${session.kind}#$index" } }
            var id = (key.hashCode().toLong() and 0xFFFFFFFFL) + 1L
            while (!used.add(id)) {
                id++
            }
            return id
        }
    }
}

private class RunningSessionsFactory(
    private val context: Context,
    private val mode: String,
) : RemoteViewsService.RemoteViewsFactory {
    private var items: List<WidgetSessionState> = emptyList()
    private var ids: LongArray = LongArray(0)

    override fun onCreate() {
        reload()
    }

    override fun onDataSetChanged() {
        reload()
    }

    private fun reload() {
        val state = WidgetStore.loadState(context)
        val list = when (mode) {
            PiBuddyWidgetService.MODE_UNIFIED -> WidgetStore.unifiedTaskItems(state)
            PiBuddyWidgetService.MODE_BESIDE_ASK -> state.ask?.let { WidgetStore.itemsBesideAsk(state, it) } ?: emptyList()
            PiBuddyWidgetService.MODE_BESIDE_RUNNING -> {
                val primarySid = state.runningSessions.firstOrNull()?.id?.ifBlank { null } ?: state.sessionId
                WidgetStore.itemsBesideRunning(state, primarySid)
            }
            else -> state.runningSessions
        }
        val used = HashSet<Long>(list.size)
        items = list
        ids = LongArray(list.size) { i -> PiBuddyWidgetService.stableId(list[i], i, used) }
    }

    override fun onDestroy() {
        items = emptyList()
        ids = LongArray(0)
    }

    override fun getCount(): Int = items.size

    override fun getViewAt(position: Int): RemoteViews {
        val s = items.getOrNull(position)
            ?: return RemoteViews(context.packageName, R.layout.widget_session_item)
        return PiBuddyWidgetService.buildSessionRow(
            context,
            s,
            PiBuddyWidgetService.showWorkspaceColumn(items),
        )
    }

    override fun getLoadingView(): RemoteViews? = null

    override fun getViewTypeCount(): Int = 1

    override fun getItemId(position: Int): Long = ids.getOrElse(position) { position.toLong() }

    override fun hasStableIds(): Boolean = true
}
