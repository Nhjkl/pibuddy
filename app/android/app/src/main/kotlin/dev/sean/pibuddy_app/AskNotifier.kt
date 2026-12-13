package dev.sean.pibuddy_app

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.RemoteInput
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.app.Activity

/**
 * 原生后台通知,两条通道各管一类卡片,都按会话 sid 精准展示与替换:
 * - 决策卡(channel "ask"):最多 2 个选项按钮(优先推荐项) + 1 个 RemoteInput「自定义回复」;
 * - 任务完成(channel "done",不高优鸣响):1 个 RemoteInput「追问」,直接往原会话续一条消息,
 *   发送后原地改写成「追问已发送」/「追问未发出」(后者保留重试入口)。
 * 通知 ID 用确定性 FNV-1a(多张卡片互不误清);都不需要打开 App,点击主体才进会话。
 */
object AskNotifier {
    const val CHANNEL_ID = "ask"
    const val KEY_REMOTE_REPLY = "pibuddy_ask_reply"
    private const val TAG = "pibuddy_ask"

    /** 任务完成提醒:独立通道(默认重要性,不像决策卡那样高优先鸣响),tag 也分开以便精准替换 */
    private const val DONE_CHANNEL_ID = "done"
    private const val DONE_TAG = "pibuddy_done"

    /** 项目快捷按钮结果提醒:与任务完成同刻度,但语义不同(不跳会话、只开 App),通道/Tag 也分开 */
    private const val RUN_CHANNEL_ID = "runs"
    private const val RUN_TAG = "pibuddy_runs"

    /** 任务完成通知的「追问」内联输入 */
    const val KEY_DONE_REPLY = "pibuddy_done_reply"

    /** 「追问已发送」占位通知自己消失的时刻:新一轮跑完前不该一直占着通知栏(桌面卡片已在显示运行态) */
    private const val SENT_AUTO_HIDE_MS = 45_000L

    /** 确定性 32-bit FNV-1a 正整数通知 ID(不依赖语言内置 hashCode) */
    fun notifyId(sid: String): Int {
        var h = 0x811c9dc5.toInt()
        for (b in sid.toByteArray(Charsets.UTF_8)) {
            h = h xor (b.toInt() and 0xff)
            h *= 0x01000193
        }
        return (h and 0x7fffffff).coerceAtLeast(1)
    }

    fun showAsk(
        context: Context,
        sid: String,
        reqId: String,
        title: String,
        hint: String,
        cwd: String,
        path: String,
        options: List<String>,
        recommended: Int,
    ) {
        if (sid.isBlank() || title.isBlank()) return
        if (!canNotify(context)) return
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        ensureChannel(nm)

        val nid = notifyId(sid)
        val openPi = buildOpenPendingIntent(context, sid, cwd, path, nid)
        val ws = WidgetStore.workspaceLabel(cwd)
        val header = if (ws.isNotBlank() && ws != "工作区") "PiBuddy · $ws 等待选择" else "PiBuddy 等待你的选择"

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context).setPriority(Notification.PRIORITY_HIGH)
        }

        builder
            .setSmallIcon(R.drawable.ic_stat_pibuddy)
            .setContentTitle(header)
            .setContentText(title)
            .setAutoCancel(true)
            .setContentIntent(openPi)
            .setCategory(Notification.CATEGORY_MESSAGE)

        val detail = if (hint.isNotBlank()) "$title\n$hint" else title
        builder.setStyle(Notification.BigTextStyle().bigText(detail))

        // 仅当有 reqId 且已配置服务器时附加直选/直回按钮(无 reqId 时点击本体进入 App 回答)
        val cfg = WidgetStore.loadConfig(context)
        if (reqId.isNotBlank() && cfg.configured) {
            // 最多 2 个直选按钮(推荐项排首位) + 1 个自定义输入(共 3 个,契合 Android 通知按钮上限)
            val cleanOpts = options.map { it.trim() }.filter { it.isNotEmpty() }
            if (cleanOpts.isNotEmpty()) {
                val recIdx = recommended.coerceIn(0, cleanOpts.size - 1)
                val chosen = LinkedHashSet<Int>()
                chosen.add(recIdx)
                for (i in cleanOpts.indices) {
                    if (chosen.size >= 2) break
                    chosen.add(i)
                }
                var slot = 0
                for (idx in chosen) {
                    val value = cleanOpts[idx]
                    val label = if (idx == recIdx) "★ $value" else value
                    val ansIntent = Intent(context, WidgetActionReceiver::class.java).apply {
                        action = WidgetActionReceiver.ACTION_ANSWER
                        data = Uri.parse("pibuddy-notify://answer/$sid/$reqId/$slot")
                        putExtra(WidgetActionReceiver.EXTRA_SID, sid)
                        putExtra(WidgetActionReceiver.EXTRA_REQ_ID, reqId)
                        putExtra(WidgetActionReceiver.EXTRA_VALUE, value)
                        putExtra(WidgetActionReceiver.EXTRA_CWD, cwd)
                        putExtra(WidgetActionReceiver.EXTRA_PATH, path)
                        putExtra(WidgetActionReceiver.EXTRA_FROM_NOTIFY, true)
                    }
                    val pi = PendingIntent.getBroadcast(
                        context,
                        (nid * 7 + slot) and 0x7fffffff,
                        ansIntent,
                        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                    )
                    @Suppress("DEPRECATION")
                    val action = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        Notification.Action.Builder(null, label, pi).build()
                    } else {
                        Notification.Action.Builder(0, label, pi).build()
                    }
                    builder.addAction(action)
                    slot++
                }
            }

            // RemoteInput: 通知栏直接打字自定义回复
            val remoteInput = RemoteInput.Builder(KEY_REMOTE_REPLY)
                .setLabel("输入自定义回复…")
                .build()
            val replyIntent = Intent(context, WidgetActionReceiver::class.java).apply {
                action = WidgetActionReceiver.ACTION_REPLY
                data = Uri.parse("pibuddy-notify://reply/$sid/$reqId")
                putExtra(WidgetActionReceiver.EXTRA_SID, sid)
                putExtra(WidgetActionReceiver.EXTRA_REQ_ID, reqId)
                putExtra(WidgetActionReceiver.EXTRA_CWD, cwd)
                putExtra(WidgetActionReceiver.EXTRA_PATH, path)
            }
            val replyFlags = PendingIntent.FLAG_UPDATE_CURRENT or
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
            val replyPi = PendingIntent.getBroadcast(
                context,
                (nid * 7 + 5) and 0x7fffffff,
                replyIntent,
                replyFlags,
            )
            @Suppress("DEPRECATION")
            val replyAction = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                Notification.Action.Builder(null, "自定义回复", replyPi)
                    .addRemoteInput(remoteInput)
                    .build()
            } else {
                Notification.Action.Builder(0, "自定义回复", replyPi)
                    .addRemoteInput(remoteInput)
                    .build()
            }
            builder.addAction(replyAction)
        }

        try {
            nm.notify(TAG, nid, builder.build())
        } catch (_: Throwable) {}
    }

    /** 通知栏直答失败时原地提示,保留点击进入会话能力,不静默丢失用户输入 */
    fun showAnswerFailed(
        context: Context,
        sid: String,
        cwd: String,
        path: String,
        reason: String,
    ) {
        if (sid.isBlank()) return
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        ensureChannel(nm)
        val nid = notifyId(sid)
        val openPi = buildOpenPendingIntent(context, sid, cwd, path, nid)
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context).setPriority(Notification.PRIORITY_HIGH)
        }
        builder
            .setSmallIcon(R.drawable.ic_stat_pibuddy)
            .setContentTitle("决策卡提交失败")
            .setContentText("$reason，点击进入会话回答")
            .setAutoCancel(true)
            .setContentIntent(openPi)
        try {
            nm.notify(TAG, nid, builder.build())
        } catch (_: Throwable) {}
    }

    /** Android 13+ 未授权通知时静默跳过(小组件轮询补发的通知同样要过这道门) */
    private fun canNotify(context: Context): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED

    /**
     * App 不在前台时由小组件轮询补发的「任务完成」通知(App 在前台时界面自己会提示,不重复打扰)。
     * 同一会话只保留最新一条:通知 id 按 sid 派生;点击直跳该会话。
     */
    fun showDone(context: Context, r: WidgetSessionState) {
        if (r.id.isBlank() || !canNotify(context)) return
        try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            ensureDoneChannel(nm)
            val nid = notifyId("done|${r.id}")
            val ws = WidgetStore.workspaceLabel(r.cwd)
            val title = if (r.aborted) "任务已中止 · $ws" else "任务完成 · $ws"
            val task = r.lastUser.ifBlank { r.primaryTitle }
            val answer = r.answer.trim()
            val summary = answer.ifBlank { task.ifBlank { "会话已结束，点开查看结果" } }
            val expanded = when {
                answer.isNotBlank() && task.isNotBlank() -> "$task\n\n$answer"
                else -> summary
            }
            val builder = doneBuilder(context)
            builder
                .setSmallIcon(R.drawable.ic_stat_pibuddy)
                .setContentTitle(title)
                .setContentText(summary)
                .setStyle(Notification.BigTextStyle().bigText(expanded))
                .setAutoCancel(true)
                .setContentIntent(buildOpenPendingIntent(context, r.id, r.cwd, r.path, nid))
                .setCategory(Notification.CATEGORY_STATUS)
            // 已配置服务器时附带「追问」:通知栏直接打字续聊,不用切回 App
            if (WidgetStore.loadConfig(context).configured) {
                builder.addAction(followUpAction(context, r.id, r.cwd, r.path, nid))
            }
            nm.notify(DONE_TAG, nid, builder.build())
        } catch (_: Throwable) {}
    }

    /**
     * 追问已发出:原地替换完成通知——既收掉系统在回复按钮上的转圈,也留一个点击直达会话的入口。
     * 新一轮跑完后 showDone 按同一通知 id 换成新的完成通知;没等到就到点自己消失。
     */
    fun showFollowUpSent(
        context: Context,
        sid: String,
        cwd: String,
        path: String,
        text: String,
        queued: Boolean,
    ) {
        if (sid.isBlank() || !canNotify(context)) return
        try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            ensureDoneChannel(nm)
            val nid = notifyId("done|$sid")
            val ws = WidgetStore.workspaceLabel(cwd)
            val state = if (queued) "已排队，当前任务结束后接着处理" else "正在处理，完成后再次提醒"
            val builder = doneBuilder(context)
            builder
                .setSmallIcon(R.drawable.ic_stat_pibuddy)
                .setContentTitle("追问已发送 · $ws")
                .setContentText(state)
                .setStyle(Notification.BigTextStyle().bigText("「${text.take(200)}」$state"))
                .setAutoCancel(true)
                .setContentIntent(buildOpenPendingIntent(context, sid, cwd, path, nid))
                .setCategory(Notification.CATEGORY_MESSAGE)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) builder.setTimeoutAfter(SENT_AUTO_HIDE_MS)
            nm.notify(DONE_TAG, nid, builder.build())
        } catch (_: Throwable) {}
    }

    /** 追问没发出:保留输入内容与「追问」按钮供重试,点击本体仍可进入会话 */
    fun showFollowUpFailed(
        context: Context,
        sid: String,
        cwd: String,
        path: String,
        text: String,
        reason: String,
    ) {
        if (sid.isBlank() || !canNotify(context)) return
        try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            ensureDoneChannel(nm)
            val nid = notifyId("done|$sid")
            val ws = WidgetStore.workspaceLabel(cwd)
            val builder = doneBuilder(context)
            builder
                .setSmallIcon(R.drawable.ic_stat_pibuddy)
                .setContentTitle("追问未发出 · $ws")
                .setContentText("发送失败：${reason.take(60)}")
                .setStyle(
                    Notification.BigTextStyle().bigText("「${text.take(300)}」\n\n发送失败：$reason\n点「追问」重试，或点开进入会话")
                )
                .setAutoCancel(true)
                .setContentIntent(buildOpenPendingIntent(context, sid, cwd, path, nid))
                .setCategory(Notification.CATEGORY_MESSAGE)
            if (WidgetStore.loadConfig(context).configured) {
                builder.addAction(followUpAction(context, sid, cwd, path, nid))
            }
            nm.notify(DONE_TAG, nid, builder.build())
        } catch (_: Throwable) {}
    }

    private fun doneBuilder(context: Context): Notification.Builder {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) return Notification.Builder(context, DONE_CHANNEL_ID)
        @Suppress("DEPRECATION")
        return Notification.Builder(context).setPriority(Notification.PRIORITY_DEFAULT)
    }

    /** 「追问」按钮:通知栏内联输入(RemoteInput 的 PendingIntent 必须可变,系统要往里写结果) */
    private fun followUpAction(context: Context, sid: String, cwd: String, path: String, nid: Int): Notification.Action {
        val remoteInput = RemoteInput.Builder(KEY_DONE_REPLY)
            .setLabel("输入追问…")
            .build()
        val intent = Intent(context, WidgetActionReceiver::class.java).apply {
            action = WidgetActionReceiver.ACTION_FOLLOW_UP
            data = Uri.parse("pibuddy-notify://followup/$sid")
            putExtra(WidgetActionReceiver.EXTRA_SID, sid)
            putExtra(WidgetActionReceiver.EXTRA_CWD, cwd)
            putExtra(WidgetActionReceiver.EXTRA_PATH, path)
        }
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
        val pi = PendingIntent.getBroadcast(context, (nid * 7 + 8) and 0x7fffffff, intent, flags)
        @Suppress("DEPRECATION")
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            Notification.Action.Builder(null, "追问", pi)
        } else {
            Notification.Action.Builder(0, "追问", pi)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            builder.setSemanticAction(Notification.Action.SEMANTIC_ACTION_REPLY)
        }
        return builder.addRemoteInput(remoteInput).build()
    }

    private fun ensureDoneChannel(nm: NotificationManager) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        if (nm.getNotificationChannel(DONE_CHANNEL_ID) != null) return
        val ch = NotificationChannel(
            DONE_CHANNEL_ID,
            "任务完成",
            NotificationManager.IMPORTANCE_DEFAULT,
        ).apply {
            description = "后台任务跑完(或被中止)时提醒，点开直达对应会话"
        }
        nm.createNotificationChannel(ch)
    }

    private fun ensureRunsChannel(nm: NotificationManager) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        if (nm.getNotificationChannel(RUN_CHANNEL_ID) != null) return
        val ch = NotificationChannel(
            RUN_CHANNEL_ID,
            "快捷按钮结果",
            NotificationManager.IMPORTANCE_DEFAULT,
        ).apply {
            description = "项目快捷按钮(发版/构建等)运行结束的结果提醒"
        }
        nm.createNotificationChannel(ch)
    }

    /**
     * 项目快捷按钮运行结束的后台提醒(此前走 flutter_local_notifications,现统一到原生,
     * App 内通知只剩一条产线);不路由会话,点击主体普通拉起 App,结果在顶部浮条/运行卡里看。
     * 同名按钮只保留最新一条(通知 id 按按钮名派生)。
     */
    fun showRunDone(context: Context, title: String, body: String) {
        if (!canNotify(context)) return
        try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            ensureRunsChannel(nm)
            val nid = notifyId("run|$title")
            val text = body.ifBlank { title }
            val launch = Intent(context, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
            val pin = PendingIntent.getActivity(
                context,
                nid,
                launch,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(context, RUN_CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context).setPriority(Notification.PRIORITY_DEFAULT)
            }
            builder
                .setSmallIcon(R.drawable.ic_stat_pibuddy)
                .setContentTitle("项目快捷按钮")
                .setContentText(title)
                .setStyle(Notification.BigTextStyle().bigText("$title\n$text"))
                .setAutoCancel(true)
                .setContentIntent(pin)
            nm.notify(RUN_TAG, nid, builder.build())
        } catch (_: Throwable) {}
    }

    /** 通知运行时权限(Android 13+):须由 Activity 发起,小组件进程调不到;重复调系统自己幂等 */
    fun requestPermission(activity: Activity) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        if (activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) return
        activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 4101)
    }

    /** 按会话 sid 精准取消单条决策卡通知(不误伤其他会话) */
    fun cancelAsk(context: Context, sid: String) {
        if (sid.isBlank()) return
        try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            nm.cancel(TAG, notifyId(sid))
        } catch (_: Throwable) {}
    }

    private fun ensureChannel(nm: NotificationManager) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        if (nm.getNotificationChannel(CHANNEL_ID) != null) return
        val ch = NotificationChannel(
            CHANNEL_ID,
            "决策卡提醒",
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = "其他会话的 ask_user 提问待回答时提醒，可在通知栏直接选择或回复"
        }
        nm.createNotificationChannel(ch)
    }

    private fun buildOpenPendingIntent(
        context: Context,
        sid: String,
        cwd: String,
        path: String,
        nid: Int,
    ): PendingIntent {
        val intent = if (cwd.isNotBlank() && (sid.isNotBlank() || path.isNotBlank())) {
            val uri = Uri.Builder()
                .scheme("pibuddy")
                .authority("open")
                .appendQueryParameter("sid", sid)
                .appendQueryParameter("cwd", cwd)
                .appendQueryParameter("path", path)
                .build()
            Intent(Intent.ACTION_VIEW, uri, context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
                putExtra(MainActivity.EXTRA_WIDGET_LINK, uri.toString())
            }
        } else {
            Intent(context, MainActivity::class.java).apply {
                action = Intent.ACTION_MAIN
                addCategory(Intent.CATEGORY_LAUNCHER)
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
        }
        return PendingIntent.getActivity(
            context,
            (nid * 7 + 6) and 0x7fffffff,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }
}
