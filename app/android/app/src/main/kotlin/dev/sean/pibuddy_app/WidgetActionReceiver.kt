package dev.sean.pibuddy_app

import android.app.RemoteInput
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * 小组件与通知栏的内部动作接收器(exported=false,阻断外部应用伪造刷新/应答广播;系统广播不受此限制)。
 *
 * 广播回调有约 10s 的存活预算(goAsync 也只是延后 finish),所以这里只做「一次短超时请求 + 立即重绘」,
 * 提交后的核实刷新、失败横幅的自动消失都交给 AlarmManager 排到广播结束之后(见 scheduleVerifyRefresh)。
 */
class WidgetActionReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            ACTION_REFRESH -> handleRefresh(context)
            ACTION_ALARM_POLL -> handleAlarmPoll(context)
            ACTION_ABORT -> {
                val sid = intent.getStringExtra(EXTRA_SID).orEmpty()
                handleAbort(context, sid)
            }
            Intent.ACTION_BOOT_COMPLETED, Intent.ACTION_MY_PACKAGE_REPLACED -> {
                val pending = goAsync()
                PiBuddyWidgetProvider.onSystemStart(context, intent.action.orEmpty(), pending)
            }
            ACTION_ANSWER, ACTION_REPLY -> {
                val sid = intent.getStringExtra(EXTRA_SID).orEmpty()
                val reqId = intent.getStringExtra(EXTRA_REQ_ID).orEmpty()
                val cwd = intent.getStringExtra(EXTRA_CWD).orEmpty()
                val path = intent.getStringExtra(EXTRA_PATH).orEmpty()
                val fromNotify = intent.getBooleanExtra(EXTRA_FROM_NOTIFY, false)
                val value = if (intent.action == ACTION_REPLY) {
                    RemoteInput.getResultsFromIntent(intent)?.getCharSequence(AskNotifier.KEY_REMOTE_REPLY)?.toString().orEmpty()
                } else {
                    intent.getStringExtra(EXTRA_VALUE).orEmpty()
                }
                handleAnswer(context, sid, reqId, value, cwd, path, fromNotify)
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

    /** 手动刷新:清掉离线重连阶梯(人在卡片前,立刻按首跳节奏来),显示「刷新中…」后拉取 */
    private fun handleRefresh(context: Context) {
        val cfg = WidgetStore.loadConfig(context)
        if (!cfg.configured) {
            PiBuddyWidgetProvider.updateAll(context)
            return
        }
        WidgetStore.resetOfflineRetry(context)
        WidgetStore.clearVerifyAt(context)
        val cur = WidgetStore.loadState(context)
        PiBuddyWidgetProvider.renderAllWithBanner(context, cur, "刷新中…")
        val pending = goAsync()
        PiBuddyWidgetProvider.runAsync(context, pending) {
            PiBuddyWidgetProvider.refreshFromServer(context, silentOffline = false)
        }
    }

    /**
     * AlarmManager 轮询:运行中/待决策时静默刷新(失败不打扰,等下一跳),其余状态失败则标离线进入重连。
     * 核实刷新也走这里:拉不到新快照时也要重绘一次,把「已选择 ✓」横幅清掉、过期的「确认停止?」还原。
     */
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
            // 核实刷新没拿到新快照:也要按当前快照重绘一次,清掉「已选择 ✓」横幅 / 过期的「确认停止?」
            if (!refreshed && verifying) PiBuddyWidgetProvider.updateAll(context)
        }
    }

    /**
     * 「停止」按钮:首次点击只把按钮变成「确认停止?」(8s 内再点才真的 abort),
     * 桌面上误触的代价太高,不能一次点击就终止一个跑了半小时的任务。
     */
    private fun handleAbort(context: Context, sid: String) {
        if (sid.isBlank()) return
        val cfg = WidgetStore.loadConfig(context)
        val (pendingSid, pendingAt) = WidgetStore.pendingAbort(context)
        val confirming = pendingSid == sid && pendingAt > 0L
        if (!confirming) {
            WidgetStore.setPendingAbort(context, sid, android.os.SystemClock.elapsedRealtime())
            PiBuddyWidgetProvider.renderAll(context, WidgetStore.loadState(context))
            // 确认窗口过期后按钮要自己变回「停止」
            PiBuddyWidgetProvider.scheduleVerifyRefresh(context, ABORT_CONFIRM_MS + 600L)
            return
        }
        WidgetStore.clearPendingAbort(context)
        WidgetStore.clearVerifyAt(context)
        if (!cfg.configured) return
        PiBuddyWidgetProvider.renderAllWithBanner(context, WidgetStore.loadState(context), "正在停止任务…")
        val pending = goAsync()
        PiBuddyWidgetProvider.runAsync(context, pending) {
            val (ok, reason) = WidgetClient.abortSession(cfg, sid)
            if (ok) {
                WidgetStore.diag(context, "已请求中止会话 ${sid.take(8)}")
                PiBuddyWidgetProvider.refreshFromServer(context, silentOffline = false)
            } else {
                WidgetStore.diag(context, "中止失败 ${sid.take(8)} $reason")
                PiBuddyWidgetProvider.renderAllWithBanner(context, WidgetStore.loadState(context), "停止失败：${reason.take(40)}")
                PiBuddyWidgetProvider.scheduleVerifyRefresh(context, 4_000L)
            }
        }
    }

    /**
     * 决策卡直答:先按乐观结果重绘(「已选择 ✓」),再用一次短超时提交;
     * 提交后的核实刷新排到广播之外,避免在广播里 sleep + 再发一次请求把 10s 预算撑爆。
     */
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
        if (!fromNotify) {
            PiBuddyWidgetProvider.renderAllWithBanner(context, WidgetStore.loadState(context), "正在提交：$value…")
        }
        val pending = goAsync()
        PiBuddyWidgetProvider.runAsync(context, pending) {
            val res = WidgetClient.submitAnswer(cfg, sid, reqId, value, connectTimeoutMs = 3_000, readTimeoutMs = 4_000)
            when (res) {
                is AnswerResult.Ok, is AnswerResult.Expired -> {
                    WidgetStore.markAskSeenIfNew(context, sid, reqId) // 这张卡自己答过了:轮询补通知时不要再弹
                    AskNotifier.cancelAsk(context, sid)
                    val optimistic = WidgetStore.optimisticDismissAsk(WidgetStore.loadState(context), sid, reqId)
                    WidgetStore.saveState(context, optimistic)
                    val banner = if (res is AnswerResult.Ok) "已选择：$value ✓" else "该决策卡已处理，正在更新…"
                    PiBuddyWidgetProvider.renderAllWithBanner(context, optimistic, banner)
                    PiBuddyWidgetProvider.scheduleVerifyRefresh(context, 1_200L)
                }
                is AnswerResult.Error -> {
                    WidgetStore.diag(context, "决策卡应答失败 ${sid.take(8)} ${res.message}")
                    if (fromNotify) {
                        AskNotifier.showAnswerFailed(context, sid, cwd, path, res.message)
                    } else {
                        PiBuddyWidgetProvider.renderAllWithBanner(
                            context,
                            WidgetStore.loadState(context),
                            "提交失败（${res.message.take(40)}），请重试",
                        )
                        PiBuddyWidgetProvider.scheduleVerifyRefresh(context, 4_000L)
                    }
                }
            }
        }
    }

    /**
     * 完成通知里的「追问」:追加到原会话(上一轮还在跑就排队),发送后原地改写通知并立刻刷新桌面卡片。
     * 不做乐观重绘——这条消息要等服务端确认已入队才算发出,失败了得让用户看见原因并保留重试入口。
     */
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
        const val ACTION_ABORT = "dev.sean.pibuddy_app.internal.WIDGET_ABORT"
        const val EXTRA_SID = "sid"
        const val EXTRA_REQ_ID = "req_id"
        const val EXTRA_VALUE = "value"
        const val EXTRA_CWD = "cwd"
        const val EXTRA_PATH = "path"
        const val EXTRA_FROM_NOTIFY = "from_notify"

        /** 与 PiBuddyWidgetProvider 的确认窗口一致(8s) */
        private const val ABORT_CONFIRM_MS = 8_000L
    }
}
