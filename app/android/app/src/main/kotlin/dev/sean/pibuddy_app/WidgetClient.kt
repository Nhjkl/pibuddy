package dev.sean.pibuddy_app

import android.os.SystemClock
import org.json.JSONArray
import org.json.JSONObject
import java.io.OutputStreamWriter
import java.net.ConnectException
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
import java.net.URI
import java.net.URL
import java.net.UnknownHostException
import java.nio.charset.StandardCharsets
import javax.net.ssl.SSLException

sealed interface AnswerResult {
    data object Ok : AnswerResult
    data object Expired : AnswerResult
    data class Error(val message: String) : AnswerResult
}

/** 通知栏追问的结果:成功时区分「已在跑」与「已排队(上一轮还没结束)」 */
sealed interface FollowUpResult {
    data class Ok(val queued: Boolean) : FollowUpResult
    data class Error(val message: String) : FollowUpResult
}

/** 拉取失败的分类:决定离线状态给用户看的原因与提示 */
enum class FailKind { UNREACHABLE, AUTH, OUTDATED, SERVER, BAD_RESPONSE }

data class FetchFailure(val kind: FailKind, val detail: String)

/**
 * 桌面小组件与后台通知栏共用轻量 HTTP 客户端:纯 HttpURLConnection,不启动 Flutter 引擎。
 * 运行态只走 `GET /api/status`;通知栏直答走 `/ui_response`,完成通知追问走 `/message`。
 */
object WidgetClient {
    private const val CONNECT_TIMEOUT_MS = 4500
    private const val READ_TIMEOUT_MS = 5000

    /** 亮屏瞬间网络还没就绪时的快速重试:首跳超时短,失败后原地小睡再试一次,总耗时仍远小于广播 10s 预算 */
    private const val FAST_CONNECT_TIMEOUT_MS = 3000
    private const val FAST_READ_TIMEOUT_MS = 3000
    private const val FAST_RETRY_AFTER_MS = 1200L
    private const val FAST_RETRY_WINDOW_MS = 1500L

    /** 最近一次请求失败的原始原因(异常类名 / HTTP 状态码),只给小组件诊断日志用 */
    @Volatile
    var lastError: String = ""
        private set

    /** 最近一次拉取失败的分类与人话原因,离线卡片据此提示 */
    @Volatile
    var lastFailure: FetchFailure? = null
        private set

    private fun fail(kind: FailKind, detail: String): Nothing? {
        lastFailure = FetchFailure(kind, detail)
        lastError = detail
        return null
    }

    /**
     * 息屏唤醒后 Wi-Fi / VPN 常要 1~2s 才真正通,首个请求会立刻失败(连接被拒 / 不可达)。
     * 这种「秒失败」不算服务端掉线:原地等 [FAST_RETRY_AFTER_MS] 再试一次,仍失败才返回 null。
     */
    fun fetchStatus(cfg: WidgetConfig, prev: WidgetState): WidgetState? {
        if (!cfg.configured) return null
        val startedAt = SystemClock.elapsedRealtime()
        var direct = tryGetJson(cfg, "/api/status")
        if (direct == null && SystemClock.elapsedRealtime() - startedAt <= FAST_RETRY_WINDOW_MS) {
            SystemClock.sleep(FAST_RETRY_AFTER_MS)
            direct = tryGetJson(cfg, "/api/status", FAST_CONNECT_TIMEOUT_MS, FAST_READ_TIMEOUT_MS)
        }
        if (direct == null) return null
        val code = direct.first
        val body = direct.second
        if (code == 200 && body != null) {
            return try {
                parseStatusEndpoint(body, cfg, prev)
            } catch (e: Throwable) {
                fail(FailKind.BAD_RESPONSE, "服务端响应无法解析（${e.javaClass.simpleName}）")
            }
        }
        val err = body?.optString("error", "")?.trim().orEmpty()
        return when (code) {
            401, 403 -> fail(FailKind.AUTH, "Token 已失效或被修改（HTTP $code），请在 App 里重新保存连接")
            404 -> fail(FailKind.OUTDATED, "服务端版本过旧（没有 /api/status），请在电脑上重启 pibuddy 服务")
            in 500..599 -> fail(FailKind.SERVER, "服务端出错（HTTP $code${if (err.isNotEmpty()) " $err" else ""}）")
            else -> fail(FailKind.SERVER, "HTTP $code${if (err.isNotEmpty()) " $err" else ""}")
        }
    }

    fun submitAnswer(
        cfg: WidgetConfig,
        sid: String,
        reqId: String,
        value: String,
        connectTimeoutMs: Int = CONNECT_TIMEOUT_MS,
        readTimeoutMs: Int = READ_TIMEOUT_MS,
    ): AnswerResult {
        if (!cfg.configured) return AnswerResult.Error("未配置服务器")
        val body = JSONObject().apply {
            put("id", reqId)
            put("value", value.trim())
        }.toString()
        val resp = tryPostJson(cfg, "/api/sessions/$sid/ui_response", body, connectTimeoutMs, readTimeoutMs)
            ?: return AnswerResult.Error(lastFailure?.detail ?: "网络不可达")
        return when (resp.first) {
            in 200..299 -> AnswerResult.Ok
            410 -> AnswerResult.Expired
            else -> AnswerResult.Error(resp.second?.optString("error", "")?.ifBlank { null } ?: "HTTP ${resp.first}")
        }
    }

    /**
     * 任务完成通知里的「追问」:向原会话追加一条消息(上一轮还在跑则排队为 followUp)。
     * 会话已被服务端回收(闲置 30 分钟或服务重启)时按会话文件重新加载再发;没有 path 就直接报错。
     */
    fun sendFollowUp(cfg: WidgetConfig, sid: String, path: String, text: String): FollowUpResult {
        if (!cfg.configured) return FollowUpResult.Error("未配置服务器")
        if (sid.isBlank()) return FollowUpResult.Error("没有可追问的会话")
        val cleanText = text.trim()
        if (cleanText.isEmpty()) return FollowUpResult.Error("请输入追问内容")

        val msgBody = JSONObject().apply { put("text", cleanText) }.toString()
        var target = sid
        var sent = tryPostJson(cfg, "/api/sessions/$target/message", msgBody, 3_000, 5_000)
            ?: return FollowUpResult.Error(lastFailure?.detail ?: "网络不可达")
        if (sent.first == 404 && path.isNotBlank()) {
            val loadBody = JSONObject().apply { put("path", path) }.toString()
            val loaded = tryPostJson(cfg, "/api/sessions", loadBody, 3_000, 5_000)
                ?: return FollowUpResult.Error(lastFailure?.detail ?: "网络不可达")
            if (loaded.first !in 200..299 || loaded.second == null) {
                val err = loaded.second?.optString("error", "")?.ifBlank { null }
                return FollowUpResult.Error(err ?: "重新加载会话失败 (HTTP ${loaded.first})")
            }
            target = loaded.second!!.optString("id", "").trim().ifBlank { sid }
            sent = tryPostJson(cfg, "/api/sessions/$target/message", msgBody, 3_000, 5_000)
                ?: return FollowUpResult.Error(lastFailure?.detail ?: "网络不可达")
        }
        if (sent.first !in 200..299) {
            if (sent.first == 404) return FollowUpResult.Error("会话已不在服务端，请点开 PiBuddy 追问")
            val err = sent.second?.optString("error", "")?.ifBlank { null }
            return FollowUpResult.Error(err ?: "HTTP ${sent.first}")
        }
        return FollowUpResult.Ok(queued = sent.second?.optBoolean("queued", false) == true)
    }

    private fun parseStatusEndpoint(j: JSONObject, cfg: WidgetConfig, prev: WidgetState): WidgetState {
        val now = System.currentTimeMillis()
        val runningSessions = parseSessionArray(j.optJSONArray("sessions"), WidgetSessionState.KIND_RUNNING)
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

        val sAnswer = if (status == "idle") {
            recentSessions.firstOrNull { sid.isNotBlank() && it.id == sid }?.answer?.ifBlank { null }
                ?: recentSessions.firstOrNull()?.answer?.ifBlank { null }
                ?: if (sid.isNotBlank() && sid == prev.sessionId) prev.answer else ""
        } else ""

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
            runStartedAt = firstRunning?.startedAt ?: 0L,
            tool = firstRunning?.tool ?: "",
            snippet = firstRunning?.snippet ?: "",
            answer = sAnswer,
            queuedCount = firstRunning?.queued ?: 0,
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
            fail(FailKind.UNREACHABLE, describeNetworkError(cfg, e))
            null
        } finally {
            conn?.disconnect()
        }
    }

    private fun tryPostJson(
        cfg: WidgetConfig,
        path: String,
        body: String,
        connectTimeoutMs: Int = CONNECT_TIMEOUT_MS,
        readTimeoutMs: Int = READ_TIMEOUT_MS,
    ): Pair<Int, JSONObject?>? {
        var conn: HttpURLConnection? = null
        return try {
            conn = openConn(cfg, "POST", path, connectTimeoutMs, readTimeoutMs)
            conn.doOutput = true
            if (body.isNotEmpty()) conn.setRequestProperty("Content-Type", "application/json; charset=utf-8")
            OutputStreamWriter(conn.outputStream, StandardCharsets.UTF_8).use { it.write(body) }
            readJsonResponse(conn)
        } catch (e: Throwable) {
            fail(FailKind.UNREACHABLE, describeNetworkError(cfg, e))
            null
        } finally {
            conn?.disconnect()
        }
    }

    private fun describeNetworkError(cfg: WidgetConfig, e: Throwable): String {
        val host = try {
            val u = URI(cfg.serverUrl.trim())
            if (u.port > 0) "${u.host}:${u.port}" else u.host
        } catch (_: Throwable) {
            cfg.serverUrl.trim()
        }.orEmpty().ifBlank { "服务器" }
        return when (e) {
            is UnknownHostException -> "服务器地址无法解析：${e.message?.substringBefore(':') ?: host}"
            is ConnectException -> "连不上 $host，服务未启动或网络不通"
            is SocketTimeoutException -> "连接 $host 超时，网络或 VPN 未就绪"
            is SSLException -> "TLS 握手失败：${e.message?.take(60) ?: host}"
            else -> "${e.javaClass.simpleName}: ${e.message}".take(160)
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
