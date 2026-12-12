package dev.sean.pibuddy_app

import org.json.JSONArray
import org.json.JSONObject
import android.content.Context
import android.os.SystemClock
import java.io.BufferedReader
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.nio.charset.StandardCharsets

sealed interface AnswerResult {
    data object Ok : AnswerResult
    data object Expired : AnswerResult
    data class Error(val message: String) : AnswerResult
}

sealed interface QuickPromptResult {
    data class Ok(val sessionId: String, val cwd: String, val path: String) : QuickPromptResult
    data class Error(val message: String) : QuickPromptResult
}

/**
 * 桌面小组件/通知栏/快速派活共用轻量 HTTP 客户端:纯 HttpURLConnection,不启动 Flutter 引擎。
 * 优先走 `GET /api/status`;遇到尚未重启的老服务端(404)自动降级到 `/api/workspaces` +
 * `/api/sessions?cwd=` + `/api/events`(首帧 hello 即断) + `/api/sessions/:id/messages`。
 */
object WidgetClient {
    private const val CONNECT_TIMEOUT_MS = 4500
    private const val READ_TIMEOUT_MS = 5000
    /** 亮屏瞬间网络还没就绪时的快速重试:首跳超时短,失败后原地小睡再试一次,总耗时仍远小于广播 10s 预算 */
    private const val FAST_CONNECT_TIMEOUT_MS = 3000
    private const val FAST_READ_TIMEOUT_MS = 3000
    private const val FAST_RETRY_AFTER_MS = 1200L
    private const val FAST_RETRY_WINDOW_MS = 1500L

    /** 最近一次请求失败的原因(异常类名 / HTTP 状态码),只给小组件诊断日志用,不影响任何逻辑分支 */
    @Volatile
    var lastError: String = ""
        private set

    /**
     * 息屏唤醒后 Wi-Fi / VPN 常要 1~2s 才真正通,首个请求会立刻失败(连接被拒 / 不可达)。
     * 这种「秒失败」不算服务端掉线:原地等 [FAST_RETRY_AFTER_MS] 再试一次,仍失败才返回 null,
     * 避免卡片刚亮屏就被标成「未连接」、要人手点重试。
     */
    fun fetchStatus(cfg: WidgetConfig, prev: WidgetState): WidgetState? {
        if (!cfg.configured) return null
        val startedAt = SystemClock.elapsedRealtime()
        var direct = tryGetJson(cfg, "/api/status")
        if (direct == null && SystemClock.elapsedRealtime() - startedAt <= FAST_RETRY_WINDOW_MS) {
            SystemClock.sleep(FAST_RETRY_AFTER_MS)
            direct = tryGetJson(cfg, "/api/status", FAST_CONNECT_TIMEOUT_MS, FAST_READ_TIMEOUT_MS)
        }
        if (direct != null && direct.first == 200 && direct.second != null) {
            return parseStatusEndpoint(direct.second!!, cfg, prev)
        }
        // 老服务端无 /api/status(404):降级使用现有接口拼出完整运行态、并发会话与决策卡选项
        if (direct != null && direct.first == 404) {
            return fetchLegacyStatus(cfg, prev)
        }
        if (direct != null) lastError = "HTTP ${direct.first} ${direct.second?.opt("error") ?: ""}".trim()
        return null
    }

    fun submitAnswer(cfg: WidgetConfig, sid: String, reqId: String, value: String): AnswerResult {
        if (!cfg.configured) return AnswerResult.Error("未配置服务器")
        val body = JSONObject().apply {
            put("id", reqId)
            put("value", value.trim())
        }.toString()
        var conn: HttpURLConnection? = null
        return try {
            conn = openConn(cfg, "POST", "/api/sessions/$sid/ui_response")
            conn.doOutput = true
            conn.setRequestProperty("Content-Type", "application/json; charset=utf-8")
            OutputStreamWriter(conn.outputStream, StandardCharsets.UTF_8).use { it.write(body) }
            val code = conn.responseCode
            when (code) {
                in 200..299 -> AnswerResult.Ok
                410 -> AnswerResult.Expired
                else -> AnswerResult.Error("HTTP $code")
            }
        } catch (_: Throwable) {
            AnswerResult.Error("网络不可达")
        } finally {
            conn?.disconnect()
        }
    }

    /**
     * 桌面快速派活:sid/path 均为空时新建会话;否则追加到已有会话(未加载的先 POST /api/sessions {path} 加载),
     * 然后 POST /message(不冷启动 Flutter 引擎)。
     */
    fun createAndSendPrompt(
        cfg: WidgetConfig,
        cwd: String,
        text: String,
        existingSid: String? = null,
        existingPath: String? = null,
    ): QuickPromptResult {
        if (!cfg.configured) return QuickPromptResult.Error("请先打开 PiBuddy 配置服务器")
        val cleanText = text.trim()
        if (cleanText.isEmpty()) return QuickPromptResult.Error("请输入指令内容")

        var sid = existingSid?.trim().orEmpty()
        var actualCwd = ""
        var path = existingPath?.trim().orEmpty()
        if (sid.isEmpty() || !sessionLoaded(cfg, sid)) {
            // 已有会话但服务端没加载(或已回收):用 path 重新加载;没 path 就只能新建
            val createBody = JSONObject().apply {
                if (path.isNotBlank()) put("path", path)
                else if (cwd.isNotBlank()) put("cwd", cwd.trim())
            }.toString()
            val created = tryPostJson(cfg, "/api/sessions", createBody)
                ?: return QuickPromptResult.Error("无法连接服务器")
            if (created.first !in 200..299 || created.second == null) {
                val err = created.second?.optString("error", "")?.ifBlank { null }
                return QuickPromptResult.Error(err ?: "打开会话失败 (HTTP ${created.first})")
            }
            sid = created.second!!.optString("id", "").trim()
            actualCwd = created.second!!.optString("cwd", "").trim().ifBlank { cwd.trim() }
            path = created.second!!.optString("sessionFile", "").trim().ifBlank { path }
            if (sid.isEmpty()) return QuickPromptResult.Error("服务端未返回会话 ID")
        } else {
            actualCwd = cwd.trim()
        }

        // 服务端派发接口是 /message(运行中会排队为 followUp),不是 /prompt
        val msgBody = JSONObject().apply {
            put("text", cleanText)
        }.toString()
        val sent = tryPostJson(cfg, "/api/sessions/$sid/message", msgBody)
            ?: return QuickPromptResult.Error("派发失败，网络中断")
        if (sent.first !in 200..299) {
            val err = sent.second?.optString("error", "")?.ifBlank { null }
            return QuickPromptResult.Error(err ?: "派发失败 (HTTP ${sent.first})")
        }
        return QuickPromptResult.Ok(sessionId = sid, cwd = actualCwd, path = path)
    }

    private fun parseStatusEndpoint(j: JSONObject, cfg: WidgetConfig, prev: WidgetState): WidgetState {
        val now = System.currentTimeMillis()
        val sessionsArr = j.optJSONArray("sessions")
        val runningSessions = parseSessionArray(sessionsArr, WidgetSessionState.KIND_RUNNING)
        val recentSessions = parseSessionArray(j.optJSONArray("recent"), WidgetSessionState.KIND_RECENT)
            .ifEmpty { prev.recentSessions }
        val running = maxOf(j.optInt("running", 0), runningSessions.size)
        val asksArr = j.optJSONArray("asks")
        val asks = buildList {
            if (asksArr != null) {
                for (i in 0 until asksArr.length()) {
                    parseAskItem(asksArr.optJSONObject(i), cfg.cwd)?.let { add(it) }
                }
            }
        }
        val askCount = maxOf(asksArr?.length() ?: 0, asks.size)
        val ask = asks.firstOrNull()

        val firstRunning = runningSessions.firstOrNull()
        val status = when {
            ask != null -> "ask"
            running > 0 -> "running"
            else -> "idle"
        }

        val cwd = ask?.cwd?.ifBlank { null }
            ?: firstRunning?.cwd?.ifBlank { null }
            ?: prev.cwd.ifBlank { cfg.cwd }
        val sid = ask?.sid?.ifBlank { null }
            ?: firstRunning?.id?.ifBlank { null }
            ?: prev.sessionId
        val sName = ask?.sessionName?.ifBlank { null }
            ?: firstRunning?.name?.ifBlank { null }
            ?: prev.sessionName
        val sPath = ask?.path?.ifBlank { null }
            ?: firstRunning?.path?.ifBlank { null }
            ?: prev.sessionPath
        val sLastUser = when {
            ask != null -> if (ask.sid == prev.sessionId) prev.lastUser else ""
            firstRunning != null -> firstRunning.lastUser.ifBlank {
                if (firstRunning.id.isNotBlank() && firstRunning.id == prev.sessionId) prev.lastUser else ""
            }
            else -> prev.lastUser
        }

        return WidgetState(
            status = status,
            cwd = cwd,
            workspaceName = WidgetStore.workspaceLabel(cwd),
            sessionId = sid,
            sessionName = sName,
            sessionPath = sPath,
            lastUser = sLastUser,
            runningCount = running,
            runningSessions = runningSessions,
            recentSessions = recentSessions,
            unreadCount = prev.unreadCount,
            askCount = askCount,
            ask = ask,
            asks = asks,
            updatedAt = now,
        )
    }

    private fun parseSessionArray(arr: JSONArray?, kind: String): List<WidgetSessionState> = buildList {
        if (arr == null) return@buildList
        for (i in 0 until arr.length()) {
            val item = arr.optJSONObject(i) ?: continue
            val id = item.optString("id", "").trim()
            val name = item.optString("name", "").trim()
            val cwd = item.optString("cwd", "").trim()
            val path = item.optString("path", "").trim()
            val lastUser = item.optString("lastUser", "").trim()
            val updatedAt = item.optLong("updatedAt", 0L)
            if (id.isNotEmpty() || path.isNotEmpty() || cwd.isNotEmpty()) {
                add(
                    WidgetSessionState(
                        id = id,
                        name = name,
                        cwd = cwd,
                        path = path,
                        lastUser = lastUser,
                        kind = kind,
                        updatedAt = updatedAt,
                    ),
                )
            }
        }
    }

    private fun parseAskItem(item: JSONObject?, fallbackCwd: String): WidgetAskState? {
        if (item == null) return null
        val sid = item.optString("id", "")
        val req = item.optJSONObject("req") ?: return null
        val reqId = req.optString("id", "")
        val title = req.optString("title", "")
        if (sid.isBlank() || reqId.isBlank() || title.isBlank()) return null
        val cwd = item.optString("cwd", "").ifBlank { fallbackCwd }
        val name = item.optString("name", "").ifBlank { WidgetStore.workspaceLabel(cwd) }
        val path = item.optString("path", "")
        val opts = parseStringList(req.optJSONArray("options"))
        val rec = req.optInt("recommended", 0).coerceAtLeast(0)
        val deadline = if (req.has("deadline") && !req.isNull("deadline")) {
            req.optLong("deadline")
        } else null
        return WidgetAskState(
            sid = sid,
            reqId = reqId,
            sessionName = name,
            cwd = cwd,
            path = path,
            title = title,
            hint = req.optString("message", "").trim(),
            options = opts,
            recommended = rec,
            deadline = deadline,
        )
    }

    /** 老服务端兜底:workspaces 拿运行工作区 + /api/sessions?cwd= 拿全部运行中与最近会话 + events 首帧拿 asks */
    private fun fetchLegacyStatus(cfg: WidgetConfig, prev: WidgetState): WidgetState? {
        val now = System.currentTimeMillis()
        val wsResp = tryGetJson(cfg, "/api/workspaces") ?: return null
        if (wsResp.first !in 200..299 || wsResp.second == null) return null

        var runningTotal = 0
        val runningCwds = mutableListOf<Pair<String, Int>>()
        var activeCwd = prev.cwd.ifBlank { cfg.cwd }
        val wsArr = wsResp.second!!.optJSONArray("workspaces")
        if (wsArr != null) {
            for (i in 0 until wsArr.length()) {
                val w = wsArr.optJSONObject(i) ?: continue
                val r = w.optInt("running", 0)
                if (r > 0) {
                    val c = w.optString("cwd", "").trim()
                    if (runningTotal == 0 && c.isNotEmpty()) activeCwd = c
                    if (c.isNotEmpty()) runningCwds += c to r
                    runningTotal += r
                }
            }
        }

        val runningSessions = mutableListOf<WidgetSessionState>()
        val recentSessions = mutableListOf<WidgetSessionState>()
        val queriedCwds = mutableSetOf<String>()
        for ((cwd, countInWs) in runningCwds.take(6)) {
            queriedCwds += cwd
            val (runs, recs) = fetchSessionsInWorkspace(cfg, cwd)
            if (runs.isNotEmpty()) {
                for (s in runs) {
                    if (runningSessions.none { it.id == s.id && s.id.isNotEmpty() }) runningSessions += s
                }
            } else {
                repeat(countInWs) {
                    runningSessions += WidgetSessionState(
                        id = "",
                        name = "${WidgetStore.workspaceLabel(cwd)} 运行中",
                        cwd = cwd,
                        path = "",
                        kind = WidgetSessionState.KIND_RUNNING,
                    )
                }
            }
            for (r in recs) {
                if (recentSessions.size < 6 && recentSessions.none { it.id == r.id && r.id.isNotEmpty() }) {
                    recentSessions += r
                }
            }
        }
        // 空闲态也给当前工作区补几条最近会话,让 4×4 大卡在老服务端下也能展示最近任务流
        if (recentSessions.isEmpty() && activeCwd.isNotBlank() && activeCwd !in queriedCwds) {
            val (_, recs) = fetchSessionsInWorkspace(cfg, activeCwd)
            recentSessions += recs.take(5)
        }

        val helloAsks = fetchHelloAsks(cfg)
        val askCount = helloAsks?.length() ?: 0
        val asks = mutableListOf<WidgetAskState>()
        if (helloAsks != null && helloAsks.length() > 0) {
            val first = helloAsks.optJSONObject(0)
            if (first != null) {
                val sid = first.optString("id", "")
                val reqId = first.optString("reqId", "")
                val title = first.optString("title", "")
                val askCwd = first.optString("cwd", "").ifBlank { activeCwd }
                val askPath = first.optString("path", "")
                val detail = if (sid.isNotBlank()) fetchPendingUi(cfg, sid) else null
                if (sid.isNotBlank() && title.isNotBlank()) {
                    asks += WidgetAskState(
                        sid = sid,
                        reqId = detail?.optString("id", "")?.ifBlank { reqId } ?: reqId,
                        sessionName = WidgetStore.workspaceLabel(askCwd),
                        cwd = askCwd,
                        path = askPath,
                        title = detail?.optString("title", "")?.ifBlank { title } ?: title,
                        hint = detail?.optString("message", "")?.trim() ?: "",
                        options = parseStringList(detail?.optJSONArray("options")),
                        recommended = detail?.optInt("recommended", 0)?.coerceAtLeast(0) ?: 0,
                        deadline = if (detail != null && detail.has("deadline") && !detail.isNull("deadline")) {
                            detail.optLong("deadline")
                        } else null,
                    )
                }
            }
        }

        val ask = asks.firstOrNull()
        val effectiveRunning = maxOf(runningTotal, runningSessions.size)
        val firstRun = runningSessions.firstOrNull()
        val status = when {
            ask != null -> "ask"
            effectiveRunning > 0 -> "running"
            else -> "idle"
        }
        val finalCwd = ask?.cwd?.ifBlank { null }
            ?: firstRun?.cwd?.ifBlank { null }
            ?: activeCwd
        val finalSid = ask?.sid ?: firstRun?.id ?: prev.sessionId
        return WidgetState(
            status = status,
            cwd = finalCwd,
            workspaceName = WidgetStore.workspaceLabel(finalCwd),
            sessionId = finalSid,
            sessionName = ask?.sessionName ?: firstRun?.name ?: prev.sessionName,
            sessionPath = ask?.path ?: firstRun?.path ?: prev.sessionPath,
            lastUser = if (finalSid.isNotBlank() && finalSid == prev.sessionId) prev.lastUser else "",
            runningCount = effectiveRunning,
            runningSessions = runningSessions,
            recentSessions = recentSessions.ifEmpty { prev.recentSessions },
            unreadCount = prev.unreadCount,
            askCount = askCount,
            ask = ask,
            asks = asks,
            updatedAt = now,
        )
    }

    private fun fetchSessionsInWorkspace(
        cfg: WidgetConfig,
        cwd: String,
    ): Pair<List<WidgetSessionState>, List<WidgetSessionState>> {
        val q = URLEncoder.encode(cwd, "UTF-8")
        val resp = tryGetJson(cfg, "/api/sessions?cwd=$q") ?: return emptyList<WidgetSessionState>() to emptyList()
        if (resp.first !in 200..299 || resp.second == null) return emptyList<WidgetSessionState>() to emptyList()
        val arr = resp.second!!.optJSONArray("sessions") ?: return emptyList<WidgetSessionState>() to emptyList()
        val running = mutableListOf<WidgetSessionState>()
        val recent = mutableListOf<WidgetSessionState>()
        for (i in 0 until arr.length()) {
            val s = arr.optJSONObject(i) ?: continue
            val isRun = s.optBoolean("running", false)
            val id = s.optString("id", "").trim()
            val name = s.optString("name", "").trim()
            val firstMsg = s.optString("firstMessage", "").trim()
            val itemCwd = s.optString("cwd", "").trim().ifBlank { cwd }
            val path = s.optString("path", "").trim()
            if (isRun) {
                running += WidgetSessionState(
                    id = id,
                    name = name.ifBlank { firstMsg },
                    cwd = itemCwd,
                    path = path,
                    kind = WidgetSessionState.KIND_RUNNING,
                )
            } else if (recent.size < 5 && (name.isNotBlank() || firstMsg.isNotBlank())) {
                recent += WidgetSessionState(
                    id = id,
                    name = name.ifBlank { firstMsg },
                    lastUser = if (name.isNotBlank() && firstMsg.isNotBlank()) firstMsg else "",
                    cwd = itemCwd,
                    path = path,
                    kind = WidgetSessionState.KIND_RECENT,
                )
            }
        }
        return running to recent
    }

    /** 短连 /api/events 读完首帧 hello 后立即关闭,不占常驻连接 */
    private fun fetchHelloAsks(cfg: WidgetConfig): JSONArray? {
        var conn: HttpURLConnection? = null
        return try {
            conn = openConn(cfg, "GET", "/api/events")
            conn.setRequestProperty("Accept", "text/event-stream")
            if (conn.responseCode !in 200..299) return null
            BufferedReader(InputStreamReader(conn.inputStream, StandardCharsets.UTF_8)).use { br ->
                var lines = 0
                while (lines < 16) {
                    val line = br.readLine() ?: break
                    lines++
                    if (line.startsWith("data:")) {
                        val payload = line.removePrefix("data:").trim()
                        val j = JSONObject(payload)
                        if (j.optString("t") == "hello") {
                            return j.optJSONArray("asks")
                        }
                        break
                    }
                }
            }
            null
        } catch (e: Throwable) {
            lastError = "${e.javaClass.simpleName}: ${e.message}".take(160)
            null
        } finally {
            conn?.disconnect()
        }
    }

    private fun fetchPendingUi(cfg: WidgetConfig, sid: String): JSONObject? {
        val resp = tryGetJson(cfg, "/api/sessions/$sid/messages") ?: return null
        if (resp.first !in 200..299 || resp.second == null) return null
        val pu = resp.second!!.optJSONArray("pendingUi") ?: return null
        return if (pu.length() > 0) pu.optJSONObject(0) else null
    }

    /** 会话是否仍在服务端内存里(已加载);网络异常按已加载处理,让 /message 报真实错误 */
    private fun sessionLoaded(cfg: WidgetConfig, sid: String): Boolean {
        val resp = tryGetJson(cfg, "/api/sessions/$sid/model") ?: return true
        return resp.first in 200..299
    }

    /** 派活浮层候选会话:运行中优先,其后按最近活跃;只用于选目标,不渲染 */
    fun listSessions(cfg: WidgetConfig, ctx: Context, cwd: String): List<WidgetSessionState> {
        val st = fetchStatus(cfg, WidgetStore.loadState(ctx))
        val running = st?.runningSessions.orEmpty()
        val recent = st?.recentSessions.orEmpty()
        val out = ArrayList<WidgetSessionState>()
        for (s in running + recent) {
            if (s.id.isBlank() && s.path.isBlank()) continue
            if (out.any { it.id == s.id && it.id.isNotBlank() }) continue
            out += s.copy(kind = if (running.any { r -> r.id == s.id && s.id.isNotBlank() }) WidgetSessionState.KIND_RUNNING else WidgetSessionState.KIND_RECENT)
        }
        if (out.isNotEmpty()) return out
        // 老服务端没有 /api/status.recent:退回 /api/sessions?cwd=
        val q = URLEncoder.encode(cwd, "UTF-8")
        val resp = tryGetJson(cfg, "/api/sessions?cwd=$q") ?: return emptyList()
        if (resp.first !in 200..299 || resp.second == null) return emptyList()
        val arr = resp.second!!.optJSONArray("sessions") ?: return emptyList()
        val list = ArrayList<WidgetSessionState>()
        for (i in 0 until arr.length()) {
            val s = arr.optJSONObject(i) ?: continue
            val id = s.optString("id", "").trim()
            if (id.isEmpty()) continue
            list += WidgetSessionState(
                id = id,
                name = s.optString("name", "").trim().ifBlank { s.optString("firstMessage", "").trim() },
                cwd = s.optString("cwd", "").trim().ifBlank { cwd },
                path = s.optString("path", "").trim(),
                lastUser = s.optString("preview", "").trim(),
                kind = if (s.optBoolean("running", false)) WidgetSessionState.KIND_RUNNING else WidgetSessionState.KIND_RECENT,
            )
        }
        return list
    }

    private fun tryGetJson(
        cfg: WidgetConfig,
        path: String,
        connectTimeoutMs: Int = CONNECT_TIMEOUT_MS,
        readTimeoutMs: Int = READ_TIMEOUT_MS,
    ): Pair<Int, JSONObject?>? {
        var conn: HttpURLConnection? = null
        return try {
            conn = openConn(cfg, "GET", path, connectTimeoutMs, readTimeoutMs)
            readJsonResponse(conn)
        } catch (e: Throwable) {
            lastError = "${e.javaClass.simpleName}: ${e.message}".take(160)
            null
        } finally {
            conn?.disconnect()
        }
    }

    private fun tryPostJson(cfg: WidgetConfig, path: String, body: String): Pair<Int, JSONObject?>? {
        var conn: HttpURLConnection? = null
        return try {
            conn = openConn(cfg, "POST", path)
            conn.doOutput = true
            conn.setRequestProperty("Content-Type", "application/json; charset=utf-8")
            OutputStreamWriter(conn.outputStream, StandardCharsets.UTF_8).use { it.write(body) }
            readJsonResponse(conn)
        } catch (e: Throwable) {
            lastError = "${e.javaClass.simpleName}: ${e.message}".take(160)
            null
        } finally {
            conn?.disconnect()
        }
    }

    private fun readJsonResponse(conn: HttpURLConnection): Pair<Int, JSONObject?> {
        val code = conn.responseCode
        val stream = if (code in 200..299) conn.inputStream else conn.errorStream
        val text = stream?.bufferedReader(StandardCharsets.UTF_8)?.use { it.readText() } ?: ""
        val json = if (text.isNotBlank()) try { JSONObject(text) } catch (_: Throwable) { null } else null
        return code to json
    }

    private fun openConn(
        cfg: WidgetConfig,
        method: String,
        path: String,
        connectTimeoutMs: Int = CONNECT_TIMEOUT_MS,
        readTimeoutMs: Int = READ_TIMEOUT_MS,
    ): HttpURLConnection {
        val base = cfg.serverUrl.trimEnd('/')
        val conn = (URL("$base$path").openConnection() as HttpURLConnection)
        conn.requestMethod = method
        conn.connectTimeout = connectTimeoutMs
        conn.readTimeout = readTimeoutMs
        conn.setRequestProperty("Authorization", "Bearer ${cfg.token}")
        conn.setRequestProperty("Accept", "application/json")
        return conn
    }

    private fun parseStringList(arr: JSONArray?): List<String> = buildList {
        if (arr == null) return@buildList
        for (i in 0 until arr.length()) {
            val s = arr.optString(i, "").trim()
            if (s.isNotEmpty()) add(s)
        }
    }
}
