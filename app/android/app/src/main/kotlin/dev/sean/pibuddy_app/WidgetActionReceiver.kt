package dev.sean.pibuddy_app

import android.app.RemoteInput
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * 小组件刷新、Alarm 轮询与通知栏直答/追问接收器(exported=false,阻断外部伪造;系统广播不受限)。
 */
class WidgetActionReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            ACTION_REFRESH -> handleRefresh(context)
            ACTION_ALARM_POLL -> handleAlarmPoll(context)
            Intent.ACTION_BOOT_COMPLETED, Intent.ACTION_MY_PACKAGE_REPLACED -> {
                val pending = goAsync()
                PiBuddyWidgetProvider.onSystemStart(context, intent.action.orEmpty(), pending)
            }
            ACTION_ANSWER, ACTION_REPLY -> {
                val sid = intent.getStringExtra(EXTRA_SID).orEmpty()
                val reqId = intent.getStringExtra(EXTRA_REQ_ID).orEmpty()
                val cwd = intent.getStringExtra(EXTRA_CWD).orEmpty()
                val path = intent.getStringExtra(EXTRA_PATH).orEmpty()
                val value = if (intent.action == ACTION_REPLY) {
                    RemoteInput.getResultsFromIntent(intent)?.getCharSequence(AskNotifier.KEY_REMOTE_REPLY)?.toString().orEmpty()
                } else {
                    intent.getStringExtra(EXTRA_VALUE).orEmpty()
                }
                handleAnswer(context, sid, reqId, value, cwd, path)
            }
            ACTION_FOLLOW_UP -> {
                val sid = intent.getStringExtra(EXTRA_SID).orEmpty()
                val cwd = intent.getStringExtra(EXTRA_CWD).orEmpty()
                val path = intent.getStringExtra(EXTRA_PATH).orEmpty()
                val text = RemoteInput.getResultsFromIntent(intent)
                    ?.getCharSequence(AskNotifier.KEY_DONE_REPLY)?.toString().orEmpty()
                handleFollowUp(context, sid, cwd, path, text)
            }
        }
    }

    private fun handleRefresh(context: Context) {
        val cfg = WidgetStore.loadConfig(context)
        if (!cfg.configured) {
            PiBuddyWidgetProvider.updateAll(context)
            return
        }
        WidgetStore.resetOfflineRetry(context)
        WidgetStore.clearVerifyAt(context)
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
        WidgetStore.offlineRetryFired(context)
        val verifying = WidgetStore.verifyInMs(context) <= 0L
        WidgetStore.clearVerifyAt(context)
        val keepQuiet = WidgetStore.loadState(context).status in setOf("running", "ask")
        val pending = goAsync()
        PiBuddyWidgetProvider.runAsync(context, pending) {
            val refreshed = PiBuddyWidgetProvider.refreshFromServer(context, silentOffline = keepQuiet)
            if (!refreshed && verifying) PiBuddyWidgetProvider.updateAll(context)
        }
    }

    /** 通知栏直答(点选推荐/次选按钮或 RemoteInput 自定义回复) */
    private fun handleAnswer(
        context: Context,
        sid: String,
        reqId: String,
        value: String,
        cwd: String,
        path: String,
    ) {
        if (sid.isEmpty() || reqId.isEmpty() || value.isEmpty()) return
        val cfg = WidgetStore.loadConfig(context)
        val pending = goAsync()
        PiBuddyWidgetProvider.runAsync(context, pending) {
            when (val res = WidgetClient.submitAnswer(cfg, sid, reqId, value, connectTimeoutMs = 3_000, readTimeoutMs = 4_000)) {
                is AnswerResult.Ok, is AnswerResult.Expired -> {
                    WidgetStore.markAskSeenIfNew(context, sid, reqId)
                    AskNotifier.cancelAsk(context, sid)
                    val optimistic = WidgetStore.optimisticDismissAsk(WidgetStore.loadState(context), sid, reqId)
                    WidgetStore.saveState(context, optimistic)
                    PiBuddyWidgetProvider.renderAll(context, optimistic)
                    PiBuddyWidgetProvider.scheduleVerifyRefresh(context, 1_200L)
                }
                is AnswerResult.Error -> {
                    WidgetStore.diag(context, "决策卡应答失败 ${sid.take(8)} ${res.message}")
                    AskNotifier.showAnswerFailed(context, sid, cwd, path, res.message)
                }
            }
        }
    }

    /** 任务完成通知里的「追问」:追加到原会话,发送后原地改写通知并刷新状态条 */
    private fun handleFollowUp(context: Context, sid: String, cwd: String, path: String, text: String) {
        if (sid.isEmpty() || text.isBlank()) return
        val cfg = WidgetStore.loadConfig(context)
        val pending = goAsync()
        PiBuddyWidgetProvider.runAsync(context, pending) {
            when (val res = WidgetClient.sendFollowUp(cfg, sid, path, text)) {
                is FollowUpResult.Ok -> {
                    WidgetStore.diag(context, "通知栏追问已发送 ${sid.take(8)} queued=${res.queued}")
                    AskNotifier.showFollowUpSent(context, sid, cwd, path, text.trim(), res.queued)
                    PiBuddyWidgetProvider.refreshFromServer(context, silentOffline = false)
                }
                is FollowUpResult.Error -> {
                    WidgetStore.diag(context, "通知栏追问失败 ${sid.take(8)} ${res.message}")
                    AskNotifier.showFollowUpFailed(context, sid, cwd, path, text.trim(), res.message)
                }
            }
        }
    }

    companion object {
        const val ACTION_REFRESH = "dev.sean.pibuddy_app.internal.WIDGET_REFRESH"
        const val ACTION_ANSWER = "dev.sean.pibuddy_app.internal.WIDGET_ANSWER"
        const val ACTION_REPLY = "dev.sean.pibuddy_app.internal.NOTIFY_REPLY"
        const val ACTION_FOLLOW_UP = "dev.sean.pibuddy_app.internal.NOTIFY_FOLLOW_UP"
        const val ACTION_ALARM_POLL = "dev.sean.pibuddy_app.internal.WIDGET_ALARM_POLL"
        const val EXTRA_SID = "sid"
        const val EXTRA_REQ_ID = "req_id"
        const val EXTRA_VALUE = "value"
        const val EXTRA_CWD = "cwd"
        const val EXTRA_PATH = "path"
        const val EXTRA_FROM_NOTIFY = "from_notify"
    }
}
