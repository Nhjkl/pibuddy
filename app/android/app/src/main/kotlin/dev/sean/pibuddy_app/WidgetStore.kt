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
    val name: String, // 会话标题(主标题)
    val cwd: String,
    val path: String,
    val lastUser: String = "", // 用户最后一条指令(副标题)
    val kind: String = KIND_RUNNING, // ask | running | recent
    val updatedAt: Long = 0L,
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

    companion object {
        const val KIND_ASK = "ask"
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
)

/**
 * 桌面小组件独立存储(`pibuddy_widget` SharedPreferences):
 * 与 Flutter SharedPreferences 解耦,避免依赖插件前缀或底层迁移细节。
 * 维护单调递增 `stateGen` 代际号,拦截慢速后台拉取反写覆盖更新的前台推送。
 */
object WidgetStore {
    private const val PREFS = "pibuddy_widget"
    private const val KEY_URL = "server_url"
    private const val KEY_TOKEN = "token"
    private const val KEY_CWD = "cwd"
    private const val KEY_SNAPSHOT = "snapshot_json"
    private const val KEY_OFFLINE_TRIES = "offline_tries"
    private const val KEY_OFFLINE_RETRY_AT = "offline_retry_at" // SystemClock.elapsedRealtime 基准
    private const val KEY_DIAG = "diag"
    private const val DIAG_MAX = 40

    /**
     * 离线自动重连阶梯:4s → 8s → 16s → 32s → 64s → 2m → 5m(封顶;手动刷新与恢复在线时归零)。
     * 亮屏后 VPN/热点通常几秒内恢复,所以前几跳排得密;Doze 下系统会把闹钟压到维护窗口,不会真的按此频率唤醒。
     */
    private val OFFLINE_RETRY_STEPS = longArrayOf(4_000L, 8_000L, 16_000L, 32_000L, 64_000L, 120_000L, 300_000L)

    private val stateGen = AtomicLong(0L)

    fun currentGen(): Long = stateGen.get()

    /**
     * 诊断环形缓冲(最新在前,最多 [DIAG_MAX] 条):手机上没有 adb 可看,小组件的后台异常、拉取失败原因
     * 都记在这里,App「设置 → 桌面小组件 → 小组件诊断」可查看复制。只记低频事件,轮询成功不记。
     */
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

    /**
     * 离线自动重连的下一跳延迟。同一轮内重复调用(每次重绘都会排闹钟)返回同一时刻,不会把闹钟越推越远;
     * 闹钟触发后由 [offlineRetryFired] 清掉本轮时刻,下次探测失败才沿阶梯推进一级。
     */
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

    /** 恢复在线或手动刷新:阶梯归零,下次掉线从 4s 起步 */
    fun resetOfflineRetry(ctx: Context) {
        prefs(ctx).edit().remove(KEY_OFFLINE_TRIES).remove(KEY_OFFLINE_RETRY_AT).apply()
    }

    /** 仅当期间无更新的本地写入时落盘(防止发消息后旧的后台拉取把 running 覆盖回 idle) */
    fun saveStateIfGenMatches(ctx: Context, expectedGen: Long, state: WidgetState): Boolean {
        if (!stateGen.compareAndSet(expectedGen, expectedGen + 1)) return false
        prefs(ctx).edit().putString(KEY_SNAPSHOT, encodeState(state)).apply()
        return true
    }

    /**
     * 合并来自 App(仅知当前会话)的快照与本地已知的多会话并发/最近列表:
     * 避免切到空闲会话时瞬间抹掉仍在后台跑的其它会话或大卡最近列表。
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
                    add(filled.copy(kind = WidgetSessionState.KIND_RUNNING))
                }
            }
            for (s in others) {
                if (none { it.id == s.id }) add(s.copy(kind = WidgetSessionState.KIND_RUNNING))
            }
        }
        val runningIds = mergedSessions.mapNotNull { it.id.ifBlank { null } }.toSet()
        // 保留已知最近会话,同时把当前非运行会话置顶进最近列表,避免大卡空闲态闪空
        val mergedRecent = buildList<WidgetSessionState> {
            if (curSid.isNotBlank() && curSid !in runningIds &&
                (incoming.sessionName.isNotBlank() || incoming.lastUser.isNotBlank())
            ) {
                add(
                    WidgetSessionState(
                        id = curSid,
                        name = incoming.sessionName,
                        cwd = incoming.cwd,
                        path = incoming.sessionPath,
                        lastUser = incoming.lastUser,
                        kind = WidgetSessionState.KIND_RECENT,
                        updatedAt = incoming.updatedAt,
                    ),
                )
            }
            for (r in prev.recentSessions) {
                if (r.id.isNotBlank() && r.id in runningIds) continue
                if (none { sameSession(it, r) }) {
                    add(r.copy(kind = WidgetSessionState.KIND_RECENT))
                }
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
        // App 仅知单张 ask 时,尽量保留本地已知的其它排队决策卡
        val mergedAsks = buildList {
            if (incoming.ask != null) add(incoming.ask)
            for (a in prev.asks) {
                if (none { it.reqId == a.reqId && it.sid == a.sid }) add(a)
            }
        }
        return incoming.copy(
            status = effectiveStatus,
            runningCount = effectiveCount,
            runningSessions = mergedSessions,
            recentSessions = mergedRecent,
            sessionId = resolvedSid,
            sessionName = if (useFirstRun) firstRun!!.name else incoming.sessionName,
            lastUser = resolvedLastUser,
            cwd = resolvedCwd,
            workspaceName = workspaceLabel(resolvedCwd),
            sessionPath = if (useFirstRun) firstRun!!.path else incoming.sessionPath,
            asks = if (incoming.ask != null) mergedAsks else emptyList(),
        )
    }

    /**
     * 乐观摘除已应答的决策卡:答完决策卡后即使后续网络刷新失败,也不会死锁在「已选择 ✓」横幅或旧卡片上。
     */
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

    /**
     * 4×4 大卡统一任务合流列表:按优先级(待决策 → 运行中 → 最近/当前会话)合并去重,最多 6 条。
     * 4×2 并发列表仍只取 `state.runningSessions`。
     */
    fun unifiedTaskItems(state: WidgetState): List<WidgetSessionState> {
        val out = mutableListOf<WidgetSessionState>()
        fun addUnique(item: WidgetSessionState) {
            if (out.size >= 6) return
            if (out.none { sameSession(it, item) }) out += item
        }
        val allAsks = if (state.asks.isNotEmpty()) state.asks else listOfNotNull(state.ask)
        for (a in allAsks) {
            addUnique(
                WidgetSessionState(
                    id = a.sid,
                    name = a.title.ifBlank { a.sessionName.ifBlank { "等待你的选择" } },
                    cwd = a.cwd,
                    path = a.path,
                    lastUser = a.sessionName.takeIf { it.isNotBlank() && it != a.title } ?: a.hint,
                    kind = WidgetSessionState.KIND_ASK,
                ),
            )
        }
        for (r in state.runningSessions) {
            addUnique(r.copy(kind = WidgetSessionState.KIND_RUNNING))
        }
        for (rec in state.recentSessions) {
            addUnique(rec.copy(kind = WidgetSessionState.KIND_RECENT))
        }
        if (out.isEmpty() && (state.sessionName.isNotBlank() || state.lastUser.isNotBlank()) &&
            state.status != "unconfigured" && state.status != "offline"
        ) {
            addUnique(
                WidgetSessionState(
                    id = state.sessionId,
                    name = state.sessionName,
                    cwd = state.cwd,
                    path = state.sessionPath,
                    lastUser = state.lastUser,
                    kind = if (state.status == "running") WidgetSessionState.KIND_RUNNING else WidgetSessionState.KIND_RECENT,
                    updatedAt = state.updatedAt,
                ),
            )
        }
        return out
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
            put("runningSessions", encodeSessions(s.runningSessions))
            if (s.recentSessions.isNotEmpty()) put("recentSessions", encodeSessions(s.recentSessions))
            put("unreadCount", s.unreadCount)
            put("askCount", s.askCount)
            put("updatedAt", s.updatedAt)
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
