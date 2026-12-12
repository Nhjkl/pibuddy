package dev.sean.pibuddy_app

import android.app.RemoteInput
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * 小组件与通知栏内部动作接收器(`android:exported="false"`):
 * 独立于 exported=true 的 AppWidgetProvider,阻断外部应用伪造刷新/应答广播。
 */
class WidgetActionReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            ACTION_REFRESH -> handleRefresh(context)
            ACTION_ALARM_POLL -> handleAlarmPoll(context)
            // 开机完成 / 覆盖安装新版本后,系统不会再按 updatePeriodMillis 排期,主动重绘并拉取一次
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_MY_PACKAGE_REPLACED,
            -> {
                val pending = goAsync()
                PiBuddyWidgetProvider.onSystemStart(context, intent.action.orEmpty(), pending)
            }
            ACTION_ANSWER -> {
                val sid = intent.getStringExtra(EXTRA_SID)?.trim().orEmpty()
                val reqId = intent.getStringExtra(EXTRA_REQ_ID)?.trim().orEmpty()
                val value = intent.getStringExtra(EXTRA_VALUE)?.trim().orEmpty()
                val cwd = intent.getStringExtra(EXTRA_CWD)?.trim().orEmpty()
                val path = intent.getStringExtra(EXTRA_PATH)?.trim().orEmpty()
                val fromNotify = intent.getBooleanExtra(EXTRA_FROM_NOTIFY, false)
                handleAnswer(context, sid, reqId, value, cwd, path, fromNotify)
            }
            ACTION_REPLY -> {
                val sid = intent.getStringExtra(EXTRA_SID)?.trim().orEmpty()
                val reqId = intent.getStringExtra(EXTRA_REQ_ID)?.trim().orEmpty()
                val cwd = intent.getStringExtra(EXTRA_CWD)?.trim().orEmpty()
                val path = intent.getStringExtra(EXTRA_PATH)?.trim().orEmpty()
                val results = RemoteInput.getResultsFromIntent(intent)
                val value = results?.getCharSequence(AskNotifier.KEY_REMOTE_REPLY)?.toString()?.trim().orEmpty()
                handleAnswer(context, sid, reqId, value, cwd, path, fromNotify = true)
            }
        }
    }

    private fun handleRefresh(context: Context) {
        val cfg = WidgetStore.loadConfig(context)
        val cur = WidgetStore.loadState(context)
        if (!cfg.configured) {
            PiBuddyWidgetProvider.updateAll(context)
            return
        }
        WidgetStore.resetOfflineRetry(context)
        PiBuddyWidgetProvider.renderAllWithBanner(context, cur, "刷新中…")
        val pending = goAsync()
        PiBuddyWidgetProvider.runAsync(context, pending) {
            PiBuddyWidgetProvider.refreshFromServer(context, silentOffline = false)
        }
    }

    private fun handleAlarmPoll(context: Context) {
        if (!PiBuddyWidgetProvider.hasWidgets(context)) {
            PiBuddyWidgetProvider.cancelFollowUpAlarm(context)
            return
        }
        val cfg = WidgetStore.loadConfig(context)
        if (!cfg.configured) return
        WidgetStore.offlineRetryFired(context) // 本轮重连闹钟已到点,失败后由阶梯推进下一跳
        val pending = goAsync()
        PiBuddyWidgetProvider.runAsync(context, pending) {
            // 运行中/待决策的轮询失败保持静默(网络抖动不该把卡片打成本地离线态);
            // 空闲慢轮询失败则如实标成未连接,进入自动重连阶梯
            val keepQuiet = WidgetStore.loadState(context).status in setOf("running", "ask")
            PiBuddyWidgetProvider.refreshFromServer(context, silentOffline = keepQuiet)
        }
    }

    private fun handleAnswer(
        context: Context,
        sid: String,
        reqId: String,
        value: String,
        cwd: String,
        path: String,
        fromNotify: Boolean,
    ) {
        if (sid.isEmpty() || reqId.isEmpty() || value.isEmpty()) return
        val cfg = WidgetStore.loadConfig(context)
        val cur = WidgetStore.loadState(context)
        if (!fromNotify) {
            PiBuddyWidgetProvider.renderAllWithBanner(context, cur, "正在提交：$value…")
        }

        val pending = goAsync()
        PiBuddyWidgetProvider.runAsync(context, pending) {
            when (val res = WidgetClient.submitAnswer(cfg, sid, reqId, value)) {
                AnswerResult.Ok -> {
                    AskNotifier.cancelAsk(context, sid)
                    val optimistic = WidgetStore.optimisticDismissAsk(WidgetStore.loadState(context), sid, reqId)
                    WidgetStore.saveState(context, optimistic)
                    if (!fromNotify) {
                        PiBuddyWidgetProvider.renderAllWithBanner(context, optimistic, "已选择：$value ✓")
                    }
                    try { Thread.sleep(450) } catch (_: InterruptedException) {}
                    // 即使服务端拉取失败,也用 optimistic 清除横幅,避免横幅永久卡住
                    val refreshed = PiBuddyWidgetProvider.refreshFromServer(context, silentOffline = true)
                    if (!refreshed) {
                        PiBuddyWidgetProvider.renderAll(context, optimistic)
                    }
                }
                AnswerResult.Expired -> {
                    AskNotifier.cancelAsk(context, sid)
                    val optimistic = WidgetStore.optimisticDismissAsk(WidgetStore.loadState(context), sid, reqId)
                    WidgetStore.saveState(context, optimistic)
                    if (!fromNotify) {
                        PiBuddyWidgetProvider.renderAllWithBanner(context, optimistic, "该决策卡已处理，正在更新…")
                    }
                    val refreshed = PiBuddyWidgetProvider.refreshFromServer(context, silentOffline = true)
                    if (!refreshed) {
                        PiBuddyWidgetProvider.renderAll(context, optimistic)
                    }
                }
                is AnswerResult.Error -> {
                    if (fromNotify) {
                        AskNotifier.showAnswerFailed(context, sid, cwd, path, res.message)
                    } else {
                        WidgetStore.diag(context, "决策卡应答失败 ${sid.take(8)} ${res.message}")
                        PiBuddyWidgetProvider.renderAllWithBanner(context, cur, "提交失败（${res.message}），请重试")
                    }
                }
            }
        }
    }

    companion object {
        const val ACTION_REFRESH = "dev.sean.pibuddy_app.internal.WIDGET_REFRESH"
        const val ACTION_ANSWER = "dev.sean.pibuddy_app.internal.WIDGET_ANSWER"
        const val ACTION_REPLY = "dev.sean.pibuddy_app.internal.NOTIFY_REPLY"
        const val ACTION_ALARM_POLL = "dev.sean.pibuddy_app.internal.WIDGET_ALARM_POLL"

        const val EXTRA_SID = "sid"
        const val EXTRA_REQ_ID = "req_id"
        const val EXTRA_VALUE = "value"
        const val EXTRA_CWD = "cwd"
        const val EXTRA_PATH = "path"
        const val EXTRA_FROM_NOTIFY = "from_notify"
    }
}
