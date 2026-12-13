package dev.sean.pibuddy_app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Bundle
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * 触感反馈原生通道 `pibuddy/haptics`,直接调 Vibrator。
 * 不用 Flutter 内置 HapticFeedback:它在 Android 上映射成最弱档系统常量(发送=CLOCK_TICK),
 * 且被系统「触摸反馈」开关整体静默。这里用预置 CLICK / HEAVY_CLICK,只听 App 内开关;
 * 强度仍跟随系统「触感强度」。
 */
class MainActivity : FlutterActivity() {
    /// 外部派活通道 `pibuddy/links`:冷启动 Dart 侧调 initial 拿当前 intent,
    /// 运行中 onNewIntent 经 onLink 推给 Dart(app/lib/deeplink.dart 解析派发)
    private var links: MethodChannel? = null

    /// 亮屏 / 解锁时让桌面小组件自检一次(快照超过 1 分钟才真的拉取):
    /// App 常驻前台期间不会收到这两个广播,只在息屏再亮的那一刻触发,所以不用防抖;
    /// 息屏期间的自动重连走 AlarmManager,不依赖这里。App 进程不在时由亮屏后的首个轮询兜底。
    private val unlockReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            PiBuddyWidgetProvider.onScreenOn(context.applicationContext)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        isAlive = true
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_USER_PRESENT)
        }
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(unlockReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(unlockReceiver, filter)
        }
    }

    override fun onDestroy() {
        isAlive = false
        isForeground = false
        try {
            unregisterReceiver(unlockReceiver)
        } catch (_: IllegalArgumentException) {}
        super.onDestroy()
    }

    override fun onResume() {
        super.onResume()
        isForeground = true
    }

    override fun onPause() {
        isForeground = false
        super.onPause()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pibuddy/haptics")
            .setMethodCallHandler { call, result ->
                if (call.method != "vibrate") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val vib = vibrator()
                if (vib == null || !vib.hasVibrator()) {
                    result.success(false)
                    return@setMethodCallHandler
                }
                play(vib, call.argument<String>("effect"))
                result.success(true)
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pibuddy/links")
            .also { ch ->
                ch.setMethodCallHandler { call, result ->
                    if (call.method == "initial") {
                        val p = payloadOf(intent)
                        // 消费完冷启动 deep link 后清空 intent,避免横竖屏/Activity 重建反复重放旧跳转
                        if (p != null) setIntent(Intent(this, MainActivity::class.java))
                        result.success(p)
                    } else {
                        result.notImplemented()
                    }
                }
                links = ch
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pibuddy/widget")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "syncConfig" -> {
                        val url = call.argument<String>("serverUrl") ?: ""
                        val token = call.argument<String>("token") ?: ""
                        val cwd = call.argument<String>("cwd") ?: ""
                        WidgetStore.saveConfig(applicationContext, url, token, cwd)
                        PiBuddyWidgetProvider.updateAll(applicationContext)
                        result.success(null)
                    }
                    "syncTheme" -> {
                        val colorTheme = call.argument<String>("colorTheme") ?: "deep_space"
                        val themeMode = call.argument<String>("themeMode") ?: "dark"
                        WidgetStore.saveTheme(applicationContext, colorTheme, themeMode)
                        PiBuddyWidgetProvider.updateAll(applicationContext)
                        result.success(null)
                    }
                    "syncSnapshot" -> {
                        val raw = call.arguments as? String
                        if (!raw.isNullOrBlank()) {
                            PiBuddyWidgetProvider.syncFromApp(applicationContext, raw)
                        }
                        result.success(null)
                    }
                    "refreshNow" -> {
                        PiBuddyWidgetProvider.refreshIfHasWidgets(applicationContext)
                        result.success(null)
                    }
                    "widgetCount" -> {
                        result.success(PiBuddyWidgetProvider.widgetCount(applicationContext))
                    }
                    "diag" -> {
                        result.success(WidgetStore.diagText(applicationContext))
                    }
                    "requestPin" -> {
                        val (supported, requested) = PiBuddyWidgetProvider.requestPin(applicationContext)
                        result.success(mapOf("supported" to supported, "requested" to requested))
                    }
                    "showAskNotification" -> {
                        val sid = call.argument<String>("sid") ?: ""
                        val reqId = call.argument<String>("reqId") ?: ""
                        val title = call.argument<String>("title") ?: ""
                        val hint = call.argument<String>("hint") ?: ""
                        val cwd = call.argument<String>("cwd") ?: ""
                        val path = call.argument<String>("path") ?: ""
                        val opts = (call.argument<List<*>>("options") ?: emptyList<Any>())
                            .mapNotNull { it?.toString()?.trim() }
                            .filter { it.isNotEmpty() }
                        val rec = (call.argument<Number>("recommended")?.toInt() ?: 0)
                        if (sid.isNotBlank()) {
                            // 先登记:小组件轮询补通知时据此去重,同一条决策卡不弹两次
                            WidgetStore.markAskSeenIfNew(applicationContext, sid, reqId)
                            AskNotifier.showAsk(
                                context = applicationContext,
                                sid = sid,
                                reqId = reqId,
                                title = title,
                                hint = hint,
                                cwd = cwd,
                                path = path,
                                options = opts,
                                recommended = rec,
                            )
                        }
                        result.success(null)
                    }
                    "cancelAskNotification" -> {
                        val sid = call.arguments as? String
                        if (!sid.isNullOrBlank()) {
                            AskNotifier.cancelAsk(applicationContext, sid)
                        }
                        result.success(null)
                    }
                    "showRunDone" -> {
                        val title = call.argument<String>("title") ?: ""
                        val body = call.argument<String>("body") ?: ""
                        if (title.isNotBlank()) AskNotifier.showRunDone(applicationContext, title, body)
                        result.success(null)
                    }
                    "requestNotifPermission" -> {
                        AskNotifier.requestPermission(this)
                        result.success(null) // 授权弹窗异步回条,不阻塞 Flutter 侧等待(main.dart 首帧前 await 这里,不回会黑屏)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /// singleTop:已在栈顶时新 intent 走这里而非重建 Activity
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val p = payloadOf(intent) ?: return
        links?.invokeMethod("onLink", p)
    }

    /// ACTION_VIEW(pibuddy:// 链接)→ dataString(兜底读 EXTRA_WIDGET_LINK,兼容部分 ROM ListView FillInIntent 剥离 data);
    /// SEND/PROCESS_TEXT(分享/选中文字)→ "share:<文本>";其余(普通启动)→ null
    private fun payloadOf(intent: Intent?): String? = when (intent?.action) {
        Intent.ACTION_VIEW -> intent.dataString ?: intent.getStringExtra(EXTRA_WIDGET_LINK)
        Intent.ACTION_SEND -> intent.getStringExtra(Intent.EXTRA_TEXT)?.let { "share:$it" }
        Intent.ACTION_PROCESS_TEXT -> intent.getStringExtra(Intent.EXTRA_PROCESS_TEXT)?.let { "share:$it" }
        else -> intent?.getStringExtra(EXTRA_WIDGET_LINK)
    }

    companion object {
        const val EXTRA_WIDGET_LINK = "dev.sean.pibuddy_app.WIDGET_LINK"

        /// App(Activity)是否存活:不存活时 Dart 侧没人记未读,由小组件轮询自己累加「已完成」计数
        @Volatile
        var isAlive: Boolean = false
            private set

        /// App 是否在前台:前台时通知由界面与 Dart 事件流负责,小组件轮询不重复弹
        @Volatile
        var isForeground: Boolean = false
            private set
    }

    /// effect: light(发送/轻交互) | medium(重要到达) | heavy(告警,双击)
    private fun play(vib: Vibrator, kind: String?) {
        val medium = kind == "medium"
        val heavy = kind == "heavy"
        val sdk = Build.VERSION.SDK_INT
        when {
            sdk >= Build.VERSION_CODES.Q -> vib.vibrate(
                when {
                    // 预置效果只有单击,告警用「停-震-停-震」凑双击
                    heavy -> VibrationEffect.createWaveform(longArrayOf(0, 40, 80, 40), -1)
                    medium -> VibrationEffect.createPredefined(VibrationEffect.EFFECT_HEAVY_CLICK)
                    else -> VibrationEffect.createPredefined(VibrationEffect.EFFECT_CLICK)
                }
            )
            // API 26-28 没有预置效果,用短波形近似
            sdk >= Build.VERSION_CODES.O ->
                vib.vibrate(VibrationEffect.createWaveform(longArrayOf(0, if (medium || heavy) 40 else 15), -1))
            else -> {
                @Suppress("DEPRECATION")
                vib.vibrate(if (medium || heavy) 40L else 15L)
            }
        }
    }

    private fun vibrator(): Vibrator? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            (getSystemService(VIBRATOR_MANAGER_SERVICE) as? VibratorManager)?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            getSystemService(VIBRATOR_SERVICE) as? Vibrator
        }
}
