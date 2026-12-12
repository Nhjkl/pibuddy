package dev.sean.pibuddy_app

import android.app.Activity
import android.appwidget.AppWidgetHost
import android.appwidget.AppWidgetHostView
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Base64
import android.util.TypedValue
import android.view.Gravity
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import java.io.File

/**
 * 仅 debug 构建存在:把小组件按桌面尺寸挂到 AppWidgetHost 上,没有真机时也能截图走查。
 *
 * 用法:
 *   adb shell am start -n dev.sean.pibuddy_app/.WidgetPreviewActivity --es preset running
 *   preset: idle | running | running_think | running_beside | list | ask | ask_short | ask_long2 |
 *           ask_list | ask_many | ask_queue | done | offline_running | offline_ask | offline_auth |
 *           offline_empty | unconfigured
 *   shoot:  逗号分隔的 preset 列表,或 "all" 一键导出全部预设到 files/shots/<preset>-<宽x高>.png
 *   banner: 可选,叠一条临时横幅文案
 *   state_b64: 可选,WidgetStore 快照 JSON 的 base64,覆盖 preset
 *
 * 导出目录 files/shots/<preset>-<宽x高>.png,全部写完落一个 done 标记:
 *   adb exec-out run-as dev.sean.pibuddy_app cat files/shots/running-336x336.png > running.png
 */
class WidgetPreviewActivity : Activity() {
    private lateinit var host: AppWidgetHost
    private val slots = ArrayList<Pair<AppWidgetHostView, String>>()
    private val handler = Handler(Looper.getMainLooper())

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(16), dp(30), dp(16), dp(16))
            setBackgroundColor(0xFF15171C.toInt())
        }
        host = AppWidgetHost(this, 0x5151)
        host.startListening()
        val mgr = AppWidgetManager.getInstance(this)
        val info = mgr.installedProviders.firstOrNull {
            it.provider.className == PiBuddyWidgetProvider::class.java.name
        }
        if (info == null) {
            toast("没有找到小组件 provider")
            finish()
            return
        }
        for ((label, w, h) in SIZES) {
            root.addView(
                TextView(this).apply {
                    text = label
                    setTextColor(0xFF9AA0AA.toInt())
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
                    setPadding(0, dp(14), 0, dp(4))
                },
            )
            val id = host.allocateAppWidgetId()
            val view = host.createView(this, id, info)
            view.setAppWidget(id, info)
            mgr.updateAppWidgetOptions(
                id,
                Bundle().apply {
                    putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, w)
                    putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, w)
                    putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, h)
                    putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, h)
                },
            )
            root.addView(view, LinearLayout.LayoutParams(dp(w), dp(h)).apply { bottomMargin = dp(4) })
            slots.add(view to "${w}x$h")
        }
        setContentView(root)
        apply(intent)
        handler.postDelayed({ updateAll() }, 400)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        apply(intent)
    }

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        try {
            host.stopListening()
            host.deleteHost()
        } catch (_: Throwable) {
        }
        super.onDestroy()
    }

    private fun apply(intent: Intent) {
        val shoot = intent.getStringExtra("shoot")
        if (!shoot.isNullOrBlank()) {
            val targets = if (shoot.trim().equals("all", ignoreCase = true)) {
                ALL_PRESETS
            } else {
                shoot.split(',').map { it.trim() }.filter { it.isNotEmpty() }
            }
            shoot(targets)
            return
        }
        val raw = intent.getStringExtra("state_b64")
        val state = if (!raw.isNullOrBlank()) {
            WidgetStore.decodeState(String(Base64.decode(raw, Base64.DEFAULT), Charsets.UTF_8))
        } else {
            preset(intent.getStringExtra("preset").orEmpty())
        }
        if (state != null) {
            WidgetStore.saveState(this, state)
            handler.postDelayed({ updateAll() }, 250)
        }
        val banner = intent.getStringExtra("banner")
        if (banner != null) {
            handler.postDelayed({
                PiBuddyWidgetProvider.renderAllWithBanner(this, state ?: WidgetStore.loadState(this), banner)
            }, 500)
        }
    }

    private fun updateAll() {
        val mgr = AppWidgetManager.getInstance(this)
        val ids = mgr.getAppWidgetIds(ComponentName(this, PiBuddyWidgetProvider::class.java))
        if (ids.isEmpty()) return
        sendBroadcast(
            Intent(AppWidgetManager.ACTION_APPWIDGET_UPDATE)
                .setComponent(ComponentName(this, PiBuddyWidgetProvider::class.java))
                .putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, ids),
        )
    }

    private fun shoot(names: List<String>) {
        val dir = File(filesDir, "shots").apply {
            mkdirs()
            listFiles()?.forEach { it.delete() }
        }
        toast("开始导出 ${names.size} 组")
        val queue = ArrayDeque(names)
        fun next() {
            val name = queue.removeFirstOrNull()
            if (name == null) {
                File(dir, "done").writeText(names.joinToString(","))
                toast("导出完成")
                return@next
            }
            val state = preset(name)
            if (state == null) {
                toast("未知预设 $name")
                next()
                return@next
            }
            WidgetStore.saveState(this, state)
            updateAll()
            handler.postDelayed(
                {
                    for ((view, size) in slots) {
                        if (view.width <= 0 || view.height <= 0) continue
                        val bmp = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
                        view.draw(Canvas(bmp))
                        File(dir, "$name-$size.png").outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
                        bmp.recycle()
                    }
                    next()
                },
                1400,
            )
        }
        next()
    }

    private fun toast(msg: String) = Toast.makeText(this, msg, Toast.LENGTH_SHORT).show()

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    private companion object {
        /** 桌面列宽按 411dp 宽屏、OriginOS 4 列估:336dp;第三档是 AOSP 桌面的紧凑 4×2。 */
        val SIZES = listOf(
            Triple("4×2(高格)336×224dp", 336, 224),
            Triple("4×3 336×336dp", 336, 336),
            Triple("紧凑 4×2 250×110dp", 250, 110),
        )

        val ALL_PRESETS = listOf(
            "idle",
            "running",
            "running_think",
            "running_beside",
            "list",
            "ask",
            "ask_short",
            "ask_long2",
            "ask_list",
            "ask_many",
            "ask_queue",
            "done",
            "offline_running",
            "offline_ask",
            "offline_auth",
            "offline_empty",
            "unconfigured",
        )

        fun preset(name: String): WidgetState? {
            val now = System.currentTimeMillis()
            val cwd = "/home/sean/.local/learn/pibuddy"
            fun s(
                id: String,
                title: String,
                prompt: String,
                kind: String = WidgetSessionState.KIND_RUNNING,
                startedAgo: Long = 0,
                tool: String = "",
                updatedAgo: Long = 0,
                aborted: Boolean = false,
                snippet: String = "",
                answer: String = "",
                queued: Int = 0,
            ) = WidgetSessionState(
                id = id,
                name = title,
                cwd = cwd,
                path = "/home/sean/.pi/agent/sessions/pibuddy/$id.jsonl",
                lastUser = prompt,
                kind = kind,
                updatedAt = now - updatedAgo,
                startedAt = if (startedAgo > 0) now - startedAgo else 0,
                tool = tool,
                aborted = aborted,
                snippet = snippet,
                answer = answer,
                queued = queued,
            )
            val title = "结合 iQOO 原子组件的功能探索"
            val prompt = "把原子组件做得更好用，改完直接发版，不用问我"
            val base = WidgetState(
                status = "idle",
                cwd = cwd,
                workspaceName = "pibuddy",
                sessionId = "s1",
                sessionName = title,
                sessionPath = "/home/sean/.pi/agent/sessions/pibuddy/s1.jsonl",
                lastUser = prompt,
                runningCount = 0,
                unreadCount = 0,
                askCount = 0,
                ask = null,
                updatedAt = now,
            )
            val ask = WidgetAskState(
                sid = "s1",
                reqId = "r1",
                sessionName = title,
                cwd = cwd,
                path = "/home/sean/.pi/agent/sessions/pibuddy/s1.jsonl",
                title = "小组件离线时保留旧内容，还是直接显示离线卡？",
                hint = "影响息屏后的观感，选错可以随时在设置里改回来",
                options = listOf("保留旧内容并变灰", "直接显示离线卡", "两种都做，设置里切换"),
                recommended = 0,
                deadline = now + 45_000,
            )
            val askShort = ask.copy(
                reqId = "r_short",
                title = "测试全绿，直接发版 v1.2.113 吗？",
                hint = "会更新版本号并构建 arm64 APK",
                options = listOf("立即发版", "先不发"),
                recommended = 0,
            )
            val askLong2 = ask.copy(
                reqId = "r_long2",
                title = "4×2 卡片长选项展示方式",
                hint = "仅 2 个较长选项时的默认排版",
                options = listOf("纵向全宽展示不截断（推荐）", "维持双列横排省略尾部文字"),
                recommended = 0,
            )
            val askMany = ask.copy(
                reqId = "r_many",
                options = listOf(
                    "保留旧内容并变灰",
                    "直接显示离线卡",
                    "两种都做，设置里切换",
                    "离线时隐藏整个小组件",
                    "每次掉线都发一条通知",
                ),
                recommended = 2,
            )
            val ask2 = WidgetAskState(
                sid = "s2",
                reqId = "r2",
                sessionName = "修复登录后偶发白屏",
                cwd = cwd,
                path = "/home/sean/.pi/agent/sessions/pibuddy/s2.jsonl",
                title = "顺手清理旧版缓存迁移代码吗？",
                hint = "可删约 120 行无用分支",
                options = listOf("一起清理", "留着下次"),
                recommended = 0,
                deadline = null,
            )
            val r1 = s("s1", title, prompt, startedAgo = 185_000, tool = "flutter test", queued = 2)
            val r2 = s("s2", "修复登录后偶发白屏", "跑一下 flutter test，全绿就发版", startedAgo = 1_200_000, tool = "read app/lib/chat_controller.dart")
            val r3 = s("s3", "", "帮我把 README 里的接口表按域名分组，再补一行示例", startedAgo = 3_600_000, snippet = "已将 18 个路由按会话/工作区/脚本三组归类，正在补 curl 示例")
            val rec = listOf(
                s("s4", "整理设计 token", "把圆角和间距统一到 tokens.dart", WidgetSessionState.KIND_RECENT, updatedAgo = 1_800_000, answer = "已把 9 处散落圆角合并进 T.radius，flutter test 316/316 通过"),
                s("s5", "调研 OriginOS 小组件规范", "查一下官方文档对字号和间距的要求", WidgetSessionState.KIND_RECENT, updatedAgo = 7_200_000, answer = "4×2 建议 24dp 圆角 + 16dp 留白，标题 15sp、次要信息 12sp"),
            )
            return when (name) {
                "idle" -> base.copy(answer = "已发布 v1.2.112，APK 9.7MB，316/316 测试全绿")
                "running" -> base.copy(status = "running", runningCount = 1, runStartedAt = now - 185_000, tool = "flutter test", queuedCount = 2, runningSessions = listOf(r1))
                "running_think" -> base.copy(
                    status = "running", runningCount = 1, runStartedAt = now - 12_000, tool = "",
                    snippet = "已定位到冷启动首帧闪烁来自未缓存的主题亮度，正在改 tokens.dart",
                    runningSessions = listOf(s("s1", title, prompt, startedAgo = 12_000, snippet = "已定位到冷启动首帧闪烁来自未缓存的主题亮度，正在改 tokens.dart")),
                )
                "running_beside" -> base.copy(status = "running", runningCount = 1, runStartedAt = now - 185_000, tool = "flutter test", queuedCount = 2, runningSessions = listOf(r1), recentSessions = rec)
                "list" -> base.copy(status = "running", runningCount = 3, runningSessions = listOf(r1, r2, r3), recentSessions = rec)
                "ask" -> base.copy(status = "ask", askCount = 1, ask = ask, asks = listOf(ask))
                "ask_short" -> base.copy(status = "ask", askCount = 1, ask = askShort, asks = listOf(askShort))
                "ask_long2" -> base.copy(status = "ask", askCount = 1, ask = askLong2, asks = listOf(askLong2))
                "ask_list" -> base.copy(status = "ask", askCount = 1, ask = ask, asks = listOf(ask), runningCount = 2, runningSessions = listOf(r2, r3))
                "ask_many" -> base.copy(status = "ask", askCount = 1, ask = askMany, asks = listOf(askMany))
                "ask_queue" -> base.copy(status = "ask", askCount = 2, ask = ask, asks = listOf(ask, ask2))
                "done" -> base.copy(unreadCount = 2, answer = "已完成 4 项小组件布局优化并提交，等待发版", recentSessions = rec)
                "offline_running" -> base.copy(
                    status = "offline", offlineFrom = "running", runningCount = 1, runStartedAt = now - 185_000, tool = "flutter test", runningSessions = listOf(r1),
                    offlineReason = "连不上 192.168.201.18:8788，服务未启动或网络不通", offlineKind = "UNREACHABLE",
                )
                "offline_ask" -> base.copy(
                    status = "offline", offlineFrom = "ask", askCount = 1, ask = ask, asks = listOf(ask),
                    offlineReason = "连接超时，正在自动重试", offlineKind = "UNREACHABLE",
                )
                "offline_auth" -> base.copy(
                    status = "offline", offlineFrom = "running", runningCount = 1, runStartedAt = now - 185_000, tool = "flutter test", runningSessions = listOf(r1),
                    offlineReason = "Token 已失效，请在 App 设置里重新保存连接", offlineKind = "AUTH",
                )
                "offline_empty" -> base.copy(
                    status = "offline", offlineFrom = "idle", sessionName = "", lastUser = "", sessionId = "", recentSessions = emptyList(),
                    offlineReason = "Token 已失效，请在 App 里重新登录", offlineKind = "AUTH",
                )
                "unconfigured" -> base.copy(status = "unconfigured")
                else -> null
            }
        }
    }
}
