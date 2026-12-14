package dev.sean.pibuddy_app

import android.content.Context
import android.os.SystemClock
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.atomic.AtomicLong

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
    val name: String,
    val cwd: String,
    val path: String,
    val lastUser: String = "",
    val kind: String = KIND_RUNNING, // ask | running | recent
    val updatedAt: Long = 0L,
    val startedAt: Long = 0L,
    val tool: String = "",
    val aborted: Boolean = false,
    val snippet: String = "",
    val answer: String = "",
    val queued: Int = 0,
) {
    val primaryTitle: String
        get() = if (name.isBlank()) lastUser else name

    companion object {
        const val KIND_RUNNING = "running"
        const val KIND_RECENT = "recent"
    }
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
    val recentSessions: List<WidgetSessionState> = emptyList(),
    val unreadCount: Int,
    val askCount: Int,
    val ask: WidgetAskState?,
    val asks: List<WidgetAskState> = emptyList(),
    val updatedAt: Long,
    val runStartedAt: Long = 0L,
    val tool: String = "",
    val snippet: String = "",
    val answer: String = "",
    val queuedCount: Int = 0,
    val offlineFrom: String = "",
    val offlineReason: String = "",
    val offlineKind: String = "",
)

/**
 * 桌面小组件与后台通知独立存储(`pibuddy_widget` SharedPreferences):
 * 与 Flutter SharedPreferences 解耦,维护单调递增 `stateGen` 代际号拦截旧后台拉取覆盖新前台推送。
 */
object WidgetStore {
    private const val PREFS = "pibuddy_widget"
    private const val KEY_URL = "server_url"
    private const val KEY_TOKEN = "token"
    private const val KEY_CWD = "cwd"
    private const val KEY_SNAPSHOT = "snapshot_json"
    private const val KEY_OFFLINE_TRIES = "offline_tries"
    private const val KEY_OFFLINE_RETRY_AT = "offline_retry_at"
    private const val KEY_DIAG = "diag"
    private const val DIAG_MAX = 40
    private const val KEY_SEEN_DONE = "seen_done"
    private const val KEY_SEEN_ASKS = "seen_asks"
    private const val SEEN_MAX = 120
    private const val KEY_VERIFY_AT = "verify_at"

    /** 离线自动重连阶梯:4s → 8s → 16s → 32s → 64s → 2m → 5m(封顶;手动刷新与恢复在线时归零) */
    private val OFFLINE_RETRY_STEPS = longArrayOf(4_000L, 8_000L, 16_000L, 32_000L, 64_000L, 120_000L, 300_000L)

    private val stateGen = AtomicLong(0L)

    fun currentGen(): Long = stateGen.get()

    fun diag(ctx: Context, msg: String) {
        try {
            val p = prefs(ctx)
            val arr = try {
                JSONArray(p.getString(KEY_DIAG, "[]") ?: "[]")
            } catch (_: Throwable) {
                JSONArray()
            }
            val line = SimpleDateFormat("MM-dd HH:mm:ss", Locale.getDefault()).format(Date()) + " " + msg.take(200)
            val next = JSONArray().put(line)
            for (i in 0 until arr.length()) {
                if (next.length() >= DIAG_MAX) break
                next.put(arr.optString(i))
            }
            p.edit().putString(KEY_DIAG, next.toString()).apply()
        } catch (_: Throwable) {}
    }

    fun diagText(ctx: Context): String {
        val arr = try {
            JSONArray(prefs(ctx).getString(KEY_DIAG, "[]") ?: "[]")
        } catch (_: Throwable) {
            return ""
        }
        return (0 until arr.length()).map { arr.optString(it) }.joinToString("\n")
    }

    private fun prefs(ctx: Context) =
        ctx.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun markSeenIfNew(ctx: Context, key: String, rawKey: String): Boolean {
        val p = prefs(ctx)
        val arr = try {
            JSONArray(p.getString(rawKey, "[]") ?: "[]")
        } catch (_: Throwable) {
            JSONArray()
        }
        for (i in 0 until arr.length()) {
            if (arr.optString(i) == key) return false
        }
        val next = JSONArray().put(key)
        for (i in 0 until arr.length()) {
            if (next.length() >= SEEN_MAX) break
            next.put(arr.optString(i))
        }
        p.edit().putString(rawKey, next.toString()).apply()
        return true
    }

    fun markDoneSeenIfNew(ctx: Context, sid: String, settledAt: Long): Boolean =
        markSeenIfNew(ctx, "$sid@$settledAt", KEY_SEEN_DONE)

    fun markAskSeenIfNew(ctx: Context, sid: String, reqId: String): Boolean =
        markSeenIfNew(ctx, "$sid|$reqId", KEY_SEEN_ASKS)

    fun setVerifyAt(ctx: Context, atElapsed: Long) {
        prefs(ctx).edit().putLong(KEY_VERIFY_AT, atElapsed).apply()
    }

    fun clearVerifyAt(ctx: Context) {
        prefs(ctx).edit().remove(KEY_VERIFY_AT).apply()
    }

    fun verifyInMs(ctx: Context): Long {
        val at = prefs(ctx).getLong(KEY_VERIFY_AT, 0L)
        if (at <= 0L) return Long.MAX_VALUE
        return at - SystemClock.elapsedRealtime()
    }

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
        stateGen.incrementAndGet()
        prefs(ctx).edit().putString(KEY_SNAPSHOT, rawJson).apply()
    }

    fun saveState(ctx: Context, state: WidgetState) {
        saveSnapshotJson(ctx, encodeState(state))
    }

    fun offlineRetryDelayMs(ctx: Context): Long {
        val p = prefs(ctx)
        val now = SystemClock.elapsedRealtime()
        var at = p.getLong(KEY_OFFLINE_RETRY_AT, 0L)
        if (at < now) {
            val tries = p.getInt(KEY_OFFLINE_TRIES, 0).coerceIn(0, OFFLINE_RETRY_STEPS.lastIndex)
            at = now + OFFLINE_RETRY_STEPS[tries]
            p.edit()
                .putLong(KEY_OFFLINE_RETRY_AT, at)
                .putInt(KEY_OFFLINE_TRIES, (tries + 1).coerceAtMost(OFFLINE_RETRY_STEPS.lastIndex))
                .apply()
        }
        return (at - now).coerceAtLeast(1_000L)
    }

    fun offlineRetryFired(ctx: Context) {
        prefs(ctx).edit().remove(KEY_OFFLINE_RETRY_AT).apply()
    }

    fun resetOfflineRetry(ctx: Context) {
        prefs(ctx).edit().remove(KEY_OFFLINE_TRIES).remove(KEY_OFFLINE_RETRY_AT).apply()
    }

    fun saveStateIfGenMatches(ctx: Context, expectedGen: Long, state: WidgetState): Boolean {
        if (!stateGen.compareAndSet(expectedGen, expectedGen + 1)) return false
        prefs(ctx).edit().putString(KEY_SNAPSHOT, encodeState(state)).apply()
        return true
    }

    /** 合并来自 App(仅知当前会话)的快照与本地已知的多会话并发/最近列表 */
    fun mergeFromApp(prev: WidgetState, incoming: WidgetState): WidgetState {
        if (incoming.status == "unconfigured") return incoming
        if (incoming.status == "offline") {
            return incoming.copy(
                offlineFrom = prev.offlineFrom,
                offlineReason = prev.offlineReason,
                offlineKind = prev.offlineKind,
                runningSessions = prev.runningSessions,
                recentSessions = prev.recentSessions,
                unreadCount = prev.unreadCount,
                ask = prev.ask,
                asks = prev.asks,
                askCount = prev.askCount,
                sessionName = incoming.sessionName.ifBlank { prev.sessionName },
                sessionPath = incoming.sessionPath.ifBlank { prev.sessionPath },
                lastUser = incoming.lastUser.ifBlank { prev.lastUser },
                runStartedAt = prev.runStartedAt,
                tool = prev.tool,
                snippet = prev.snippet,
                answer = prev.answer,
                queuedCount = prev.queuedCount,
            )
        }
        val curSid = incoming.sessionId
        val others = prev.runningSessions.filter { it.id.isNotBlank() && it.id != curSid }
        val prevById = prev.runningSessions.associateBy { it.id }
        val mergedSessions = buildList<WidgetSessionState> {
            for (s in incoming.runningSessions) {
                if (none { it.id == s.id && s.id.isNotBlank() }) {
                    var filled = if (s.lastUser.isBlank() && s.id.isNotBlank()) {
                        val old = prevById[s.id]
                        if (old != null && old.lastUser.isNotBlank()) s.copy(lastUser = old.lastUser) else s
                    } else s
                    val old = if (s.id.isNotBlank()) prevById[s.id] else null
                    if (old != null) {
                        filled = filled.copy(
                            startedAt = if (filled.startedAt > 0L) filled.startedAt else old.startedAt,
                            tool = filled.tool.ifBlank { old.tool },
                            snippet = filled.snippet.ifBlank { old.snippet },
                        )
                    }
                    add(filled.copy(kind = WidgetSessionState.KIND_RUNNING))
                }
            }
            for (s in others) {
                if (none { it.id == s.id }) add(s.copy(kind = WidgetSessionState.KIND_RUNNING))
            }
        }
        val runningIds = mergedSessions.mapNotNull { it.id.ifBlank { null } }.toSet()
        val prevRecentById = prev.recentSessions.associateBy { it.id }
        val mergedRecent = buildList<WidgetSessionState> {
            if (curSid.isNotBlank() && curSid !in runningIds &&
                (incoming.sessionName.isNotBlank() || incoming.lastUser.isNotBlank())
            ) {
                val oldRec = prevRecentById[curSid]
                add(
                    WidgetSessionState(
                        id = curSid,
                        name = incoming.sessionName,
                        cwd = incoming.cwd,
                        path = incoming.sessionPath,
                        lastUser = incoming.lastUser,
                        kind = WidgetSessionState.KIND_RECENT,
                        updatedAt = incoming.updatedAt,
                        aborted = oldRec?.aborted ?: false,
                        answer = incoming.answer.ifBlank {
                            oldRec?.answer ?: if (curSid == prev.sessionId) prev.answer else ""
                        },
                    ),
                )
            }
            for (r in prev.recentSessions) {
                if (r.id.isNotBlank() && r.id in runningIds) continue
                if (none { sameSession(it, r) }) add(r.copy(kind = WidgetSessionState.KIND_RECENT))
                if (size >= 6) break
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
        val mergedAsks = buildList {
            if (incoming.ask != null) add(incoming.ask)
            for (a in prev.asks) {
                if (none { it.reqId == a.reqId && it.sid == a.sid }) add(a)
            }
        }
        val curRun = if (resolvedSid.isBlank()) null else mergedSessions.firstOrNull { it.id == resolvedSid }
        val curRec = if (resolvedSid.isBlank()) null else mergedRecent.firstOrNull { it.id == resolvedSid }
        return incoming.copy(
            status = effectiveStatus,
            runningCount = effectiveCount,
            // 未读由原生 reconcileEdges 累加;App 回到前台(会触发本次同步)即清零
            unreadCount = if (MainActivity.isForeground) 0 else prev.unreadCount,
            runningSessions = mergedSessions,
            recentSessions = mergedRecent,
            sessionId = resolvedSid,
            sessionName = if (useFirstRun) firstRun!!.name else incoming.sessionName,
            lastUser = resolvedLastUser,
            cwd = resolvedCwd,
            workspaceName = workspaceLabel(resolvedCwd),
            sessionPath = if (useFirstRun) firstRun!!.path else incoming.sessionPath,
            asks = if (incoming.ask != null) mergedAsks else emptyList(),
            runStartedAt = curRun?.startedAt ?: 0L,
            tool = curRun?.tool ?: "",
            snippet = curRun?.snippet ?: "",
            queuedCount = curRun?.queued ?: 0,
            answer = if (effectiveStatus == "idle") {
                incoming.answer.ifBlank {
                    curRec?.answer ?: if (resolvedSid.isNotBlank() && resolvedSid == prev.sessionId) prev.answer else ""
                }
            } else "",
        )
    }

    /** 通知栏直答后乐观摘除已应答决策卡 */
    fun optimisticDismissAsk(prev: WidgetState, sid: String, reqId: String): WidgetState {
        val remaining = prev.asks.filterNot { it.sid == sid && (reqId.isBlank() || it.reqId == reqId) }
        val nextAsk = remaining.firstOrNull()
        val nextStatus = when {
            nextAsk != null -> "ask"
            prev.runningCount > 0 || prev.runningSessions.isNotEmpty() -> "running"
            else -> "idle"
        }
        return prev.copy(
            status = nextStatus,
            ask = nextAsk,
            asks = remaining,
            askCount = remaining.size,
            updatedAt = System.currentTimeMillis(),
        )
    }

    private fun sameSession(a: WidgetSessionState, b: WidgetSessionState): Boolean {
        if (a.id.isNotBlank() && b.id.isNotBlank()) return a.id == b.id
        if (a.path.isNotBlank() && b.path.isNotBlank()) return a.path == b.path
        return false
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
            recentSessions = emptyList(),
            unreadCount = 0,
            askCount = 0,
            ask = null,
            asks = emptyList(),
            updatedAt = 0L,
        )
    }

    fun workspaceLabel(cwd: String): String {
        val trimmed = cwd.trimEnd('/')
        if (trimmed.isEmpty()) return "工作区"
        val i = trimmed.lastIndexOf('/')
        return if (i >= 0 && i < trimmed.length - 1) trimmed.substring(i + 1) else trimmed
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
            put("runningSessions", encodeSessions(s.runningSessions))
            if (s.recentSessions.isNotEmpty()) put("recentSessions", encodeSessions(s.recentSessions))
            put("unreadCount", s.unreadCount)
            put("askCount", s.askCount)
            put("updatedAt", s.updatedAt)
            if (s.runStartedAt > 0L) put("runStartedAt", s.runStartedAt)
            if (s.tool.isNotEmpty()) put("tool", s.tool)
            if (s.snippet.isNotEmpty()) put("snippet", s.snippet)
            if (s.answer.isNotEmpty()) put("answer", s.answer)
            if (s.queuedCount > 0) put("queuedCount", s.queuedCount)
            if (s.offlineFrom.isNotEmpty()) put("offlineFrom", s.offlineFrom)
            if (s.offlineReason.isNotEmpty()) put("offlineReason", s.offlineReason)
            if (s.offlineKind.isNotEmpty()) put("offlineKind", s.offlineKind)
            if (s.ask != null) put("ask", encodeAsk(s.ask))
            if (s.asks.isNotEmpty()) {
                put("asks", JSONArray().apply {
                    for (a in s.asks) put(encodeAsk(a))
                })
            }
        }
        return obj.toString()
    }

    private fun encodeSessions(list: List<WidgetSessionState>): JSONArray = JSONArray().apply {
        for (r in list) {
            put(JSONObject().apply {
                put("id", r.id)
                put("name", r.name)
                put("cwd", r.cwd)
                put("path", r.path)
                if (r.lastUser.isNotEmpty()) put("lastUser", r.lastUser)
                if (r.kind != WidgetSessionState.KIND_RUNNING) put("kind", r.kind)
                if (r.updatedAt > 0L) put("updatedAt", r.updatedAt)
                if (r.startedAt > 0L) put("startedAt", r.startedAt)
                if (r.tool.isNotEmpty()) put("tool", r.tool)
                if (r.aborted) put("aborted", true)
                if (r.snippet.isNotEmpty()) put("snippet", r.snippet)
                if (r.answer.isNotEmpty()) put("answer", r.answer)
                if (r.queued > 0) put("queued", r.queued)
            })
        }
    }

    private fun encodeAsk(a: WidgetAskState): JSONObject = JSONObject().apply {
        put("sid", a.sid)
        put("reqId", a.reqId)
        put("sessionName", a.sessionName)
        put("cwd", a.cwd)
        put("path", a.path)
        put("title", a.title)
        if (a.hint.isNotEmpty()) put("hint", a.hint)
        put("options", JSONArray(a.options))
        put("recommended", a.recommended)
        if (a.deadline != null) put("deadline", a.deadline)
    }

    fun decodeState(raw: String): WidgetState? = try {
        val j = JSONObject(raw)
        val ask = decodeAsk(j.optJSONObject("ask"))
        val asksArr = j.optJSONArray("asks")
        val asks = buildList {
            if (asksArr != null) {
                for (i in 0 until asksArr.length()) {
                    decodeAsk(asksArr.optJSONObject(i))?.let { add(it) }
                }
            }
            if (isEmpty() && ask != null) add(ask)
        }
        val runningSessions = decodeSessions(j.optJSONArray("runningSessions"), WidgetSessionState.KIND_RUNNING)
        val recentSessions = decodeSessions(j.optJSONArray("recentSessions"), WidgetSessionState.KIND_RECENT)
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
            recentSessions = recentSessions,
            unreadCount = j.optInt("unreadCount", 0),
            askCount = maxOf(j.optInt("askCount", if (ask != null) 1 else 0), asks.size),
            ask = ask ?: asks.firstOrNull(),
            asks = asks,
            updatedAt = j.optLong("updatedAt", 0L),
            runStartedAt = j.optLong("runStartedAt", 0L),
            tool = j.optString("tool", "").trim(),
            snippet = j.optString("snippet", "").trim(),
            answer = j.optString("answer", "").trim(),
            queuedCount = j.optInt("queuedCount", 0).coerceAtLeast(0),
            offlineFrom = j.optString("offlineFrom", ""),
            offlineReason = j.optString("offlineReason", ""),
            offlineKind = j.optString("offlineKind", ""),
        )
    } catch (_: Throwable) {
        null
    }

    private fun decodeSessions(arr: JSONArray?, defaultKind: String): List<WidgetSessionState> = buildList {
        if (arr == null) return@buildList
        for (i in 0 until arr.length()) {
            val item = arr.optJSONObject(i) ?: continue
            val id = item.optString("id", "").trim()
            val name = item.optString("name", "").trim()
            val rCwd = item.optString("cwd", "").trim()
            val path = item.optString("path", "").trim()
            val lastUser = item.optString("lastUser", "").trim()
            val kind = item.optString("kind", defaultKind).ifBlank { defaultKind }
            val updatedAt = item.optLong("updatedAt", 0L)
            if (id.isNotEmpty() || path.isNotEmpty() || rCwd.isNotEmpty()) {
                add(
                    WidgetSessionState(
                        id = id,
                        name = name,
                        cwd = rCwd,
                        path = path,
                        lastUser = lastUser,
                        kind = kind,
                        updatedAt = updatedAt,
                        startedAt = item.optLong("startedAt", 0L),
                        tool = item.optString("tool", "").trim(),
                        aborted = item.optBoolean("aborted", false),
                        snippet = item.optString("snippet", "").trim(),
                        answer = item.optString("answer", "").trim(),
                        queued = item.optInt("queued", 0).coerceAtLeast(0),
                    ),
                )
            }
        }
    }

    private fun decodeAsk(askObj: JSONObject?): WidgetAskState? {
        if (askObj == null) return null
        val optsArr = askObj.optJSONArray("options")
        val opts = buildList {
            if (optsArr != null) {
                for (i in 0 until optsArr.length()) {
                    val v = optsArr.optString(i, "").trim()
                    if (v.isNotEmpty()) add(v)
                }
            }
        }
        return WidgetAskState(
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
    }
}
