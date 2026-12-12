package dev.sean.pibuddy_app

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

data class WidgetConfig(
    val serverUrl: String,
    val token: String,
    val cwd: String,
) {
    val configured: Boolean
        get() = serverUrl.isNotBlank() && token.isNotBlank()
}

data class WidgetSessionState(
    val id: String,
    val name: String, // 会话标题(主标题)
    val cwd: String,
    val path: String,
    val lastUser: String = "", // 用户最后一条指令(副标题)
) {
    /** 列表行主标题:优先会话标题,未命名或与更长指令为同句截断时用指令 */
    val primaryTitle: String
        get() = when {
            name.isBlank() -> lastUser
            lastUser.isNotBlank() && WidgetStore.isSamePrompt(name, lastUser) && lastUser.length > name.length -> lastUser
            else -> name
        }

    /** 列表行副标题:用户最后一条指令;与主标题实质相同时省略,避免重复 */
    val secondaryText: String
        get() = if (lastUser.isBlank() || WidgetStore.isSamePrompt(primaryTitle, lastUser)) "" else lastUser
}

data class WidgetAskState(
    val sid: String,
    val reqId: String,
    val sessionName: String,
    val cwd: String,
    val path: String,
    val title: String,
    val hint: String = "",
    val options: List<String>,
    val recommended: Int,
    val deadline: Long?,
)

data class WidgetState(
    val status: String, // unconfigured | ask | running | idle | offline
    val cwd: String,
    val workspaceName: String,
    val sessionId: String,
    val sessionName: String,
    val sessionPath: String,
    val lastUser: String = "",
    val runningCount: Int,
    val runningSessions: List<WidgetSessionState> = emptyList(),
    val unreadCount: Int,
    val askCount: Int,
    val ask: WidgetAskState?,
    val updatedAt: Long,
)

/**
 * 桌面小组件独立存储(`pibuddy_widget` SharedPreferences):
 * 与 Flutter SharedPreferences 解耦,避免依赖插件前缀或底层迁移细节。
 */
object WidgetStore {
    private const val PREFS = "pibuddy_widget"
    private const val KEY_URL = "server_url"
    private const val KEY_TOKEN = "token"
    private const val KEY_CWD = "cwd"
    private const val KEY_SNAPSHOT = "snapshot_json"

    private fun prefs(ctx: Context) =
        ctx.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun saveConfig(ctx: Context, url: String, token: String, cwd: String) {
        prefs(ctx).edit()
            .putString(KEY_URL, url.trim().trimEnd('/'))
            .putString(KEY_TOKEN, token.trim())
            .putString(KEY_CWD, cwd.trim())
            .apply()
    }

    fun loadConfig(ctx: Context): WidgetConfig {
        val p = prefs(ctx)
        return WidgetConfig(
            serverUrl = p.getString(KEY_URL, "") ?: "",
            token = p.getString(KEY_TOKEN, "") ?: "",
            cwd = p.getString(KEY_CWD, "") ?: "",
        )
    }

    fun saveSnapshotJson(ctx: Context, rawJson: String) {
        prefs(ctx).edit().putString(KEY_SNAPSHOT, rawJson).apply()
    }

    fun saveState(ctx: Context, state: WidgetState) {
        saveSnapshotJson(ctx, encodeState(state))
    }

    /**
     * 合并来自 App(仅知当前会话)的快照与本地已知的多会话并发列表:
     * 避免切到空闲会话时瞬间抹掉仍在后台跑的其它会话(随后由后台刷新向服务端对齐真实列表)。
     */
    fun mergeFromApp(prev: WidgetState, incoming: WidgetState): WidgetState {
        if (incoming.status == "unconfigured" || incoming.status == "offline") {
            return incoming
        }
        val curSid = incoming.sessionId
        val others = prev.runningSessions.filter { s ->
            s.id.isNotBlank() && s.id != curSid
        }
        val prevById = prev.runningSessions.associateBy { it.id }
        val mergedSessions = buildList<WidgetSessionState> {
            for (s in incoming.runningSessions) {
                if (none { it.id == s.id && s.id.isNotBlank() }) {
                    val filled = if (s.lastUser.isBlank() && s.id.isNotBlank()) {
                        val old = prevById[s.id]
                        if (old != null && old.lastUser.isNotBlank()) s.copy(lastUser = old.lastUser) else s
                    } else s
                    add(filled)
                }
            }
            for (s in others) {
                if (none { it.id == s.id }) add(s)
            }
        }
        val effectiveCount = maxOf(incoming.runningCount, mergedSessions.size)
        val effectiveStatus = when {
            incoming.status == "ask" -> "ask"
            effectiveCount > 0 -> "running"
            else -> incoming.status
        }
        val firstRun = mergedSessions.firstOrNull()
        val useFirstRun = effectiveStatus == "running" && incoming.runningSessions.isEmpty() && firstRun != null
        val resolvedSid = if (useFirstRun) firstRun!!.id else incoming.sessionId
        val resolvedCwd = if (useFirstRun && firstRun!!.cwd.isNotBlank()) firstRun.cwd else incoming.cwd
        val resolvedLastUser = when {
            useFirstRun -> firstRun!!.lastUser
            incoming.lastUser.isNotBlank() -> incoming.lastUser
            resolvedSid.isNotBlank() && resolvedSid == prev.sessionId -> prev.lastUser
            else -> ""
        }
        return incoming.copy(
            status = effectiveStatus,
            runningCount = effectiveCount,
            runningSessions = mergedSessions,
            sessionId = resolvedSid,
            sessionName = if (useFirstRun) firstRun!!.name else incoming.sessionName,
            lastUser = resolvedLastUser,
            cwd = resolvedCwd,
            workspaceName = workspaceLabel(resolvedCwd),
            sessionPath = if (useFirstRun) firstRun!!.path else incoming.sessionPath,
        )
    }

    fun loadState(ctx: Context): WidgetState {
        val raw = prefs(ctx).getString(KEY_SNAPSHOT, null)
        if (!raw.isNullOrBlank()) {
            decodeState(raw)?.let { return it }
        }
        val cfg = loadConfig(ctx)
        return WidgetState(
            status = if (cfg.configured) "idle" else "unconfigured",
            cwd = cfg.cwd,
            workspaceName = workspaceLabel(cfg.cwd),
            sessionId = "",
            sessionName = "",
            sessionPath = "",
            runningCount = 0,
            runningSessions = emptyList(),
            unreadCount = 0,
            askCount = 0,
            ask = null,
            updatedAt = 0L,
        )
    }

    fun workspaceLabel(cwd: String): String {
        val trimmed = cwd.trimEnd('/')
        if (trimmed.isEmpty()) return "工作区"
        val i = trimmed.lastIndexOf('/')
        return if (i >= 0 && i < trimmed.length - 1) trimmed.substring(i + 1) else trimmed
    }

    /** 判断两段文案是否实质相同(完全一致,或其中一段以省略号截断且为另一段的前缀) */
    fun isSamePrompt(a: String, b: String): Boolean {
        val x = a.trim()
        val y = b.trim()
        if (x.isEmpty() || y.isEmpty()) return false
        if (x == y) return true
        if (x.endsWith("…")) {
            val prefix = x.dropLast(1).trimEnd()
            if (prefix.isNotEmpty() && y.startsWith(prefix)) return true
        }
        if (y.endsWith("…")) {
            val prefix = y.dropLast(1).trimEnd()
            if (prefix.isNotEmpty() && x.startsWith(prefix)) return true
        }
        return false
    }

    fun encodeState(s: WidgetState): String {
        val obj = JSONObject().apply {
            put("status", s.status)
            put("cwd", s.cwd)
            put("workspaceName", s.workspaceName)
            put("sessionId", s.sessionId)
            put("sessionName", s.sessionName)
            put("sessionPath", s.sessionPath)
            if (s.lastUser.isNotEmpty()) put("lastUser", s.lastUser)
            put("runningCount", s.runningCount)
            put("runningSessions", JSONArray().apply {
                for (r in s.runningSessions) {
                    put(JSONObject().apply {
                        put("id", r.id)
                        put("name", r.name)
                        put("cwd", r.cwd)
                        put("path", r.path)
                        if (r.lastUser.isNotEmpty()) put("lastUser", r.lastUser)
                    })
                }
            })
            put("unreadCount", s.unreadCount)
            put("askCount", s.askCount)
            put("updatedAt", s.updatedAt)
            if (s.ask != null) {
                put("ask", JSONObject().apply {
                    put("sid", s.ask.sid)
                    put("reqId", s.ask.reqId)
                    put("sessionName", s.ask.sessionName)
                    put("cwd", s.ask.cwd)
                    put("path", s.ask.path)
                    put("title", s.ask.title)
                    if (s.ask.hint.isNotEmpty()) put("hint", s.ask.hint)
                    put("options", JSONArray(s.ask.options))
                    put("recommended", s.ask.recommended)
                    if (s.ask.deadline != null) put("deadline", s.ask.deadline)
                })
            }
        }
        return obj.toString()
    }

    fun decodeState(raw: String): WidgetState? = try {
        val j = JSONObject(raw)
        val askObj = j.optJSONObject("ask")
        val ask = if (askObj != null) {
            val optsArr = askObj.optJSONArray("options")
            val opts = buildList {
                if (optsArr != null) {
                    for (i in 0 until optsArr.length()) {
                        val v = optsArr.optString(i, "").trim()
                        if (v.isNotEmpty()) add(v)
                    }
                }
            }
            WidgetAskState(
                sid = askObj.optString("sid", ""),
                reqId = askObj.optString("reqId", ""),
                sessionName = askObj.optString("sessionName", ""),
                cwd = askObj.optString("cwd", ""),
                path = askObj.optString("path", ""),
                title = askObj.optString("title", ""),
                hint = askObj.optString("hint", ""),
                options = opts,
                recommended = askObj.optInt("recommended", 0).coerceAtLeast(0),
                deadline = if (askObj.has("deadline") && !askObj.isNull("deadline")) {
                    askObj.optLong("deadline")
                } else null,
            )
        } else null

        val runArr = j.optJSONArray("runningSessions")
        val runningSessions = buildList<WidgetSessionState> {
            if (runArr != null) {
                for (i in 0 until runArr.length()) {
                    val item = runArr.optJSONObject(i) ?: continue
                    val id = item.optString("id", "").trim()
                    val name = item.optString("name", "").trim()
                    val rCwd = item.optString("cwd", "").trim()
                    val path = item.optString("path", "").trim()
                    val lastUser = item.optString("lastUser", "").trim()
                    if (id.isNotEmpty() || path.isNotEmpty() || rCwd.isNotEmpty()) {
                        add(WidgetSessionState(id = id, name = name, cwd = rCwd, path = path, lastUser = lastUser))
                    }
                }
            }
        }

        val cwd = j.optString("cwd", "")
        val rc = maxOf(j.optInt("runningCount", 0), runningSessions.size)
        WidgetState(
            status = j.optString("status", "idle"),
            cwd = cwd,
            workspaceName = j.optString("workspaceName", "").ifBlank { workspaceLabel(cwd) },
            sessionId = j.optString("sessionId", ""),
            sessionName = j.optString("sessionName", ""),
            sessionPath = j.optString("sessionPath", ""),
            lastUser = j.optString("lastUser", "").trim(),
            runningCount = rc,
            runningSessions = runningSessions,
            unreadCount = j.optInt("unreadCount", 0),
            askCount = j.optInt("askCount", if (ask != null) 1 else 0),
            ask = ask,
            updatedAt = j.optLong("updatedAt", 0L),
        )
    } catch (_: Throwable) {
        null
    }
}
