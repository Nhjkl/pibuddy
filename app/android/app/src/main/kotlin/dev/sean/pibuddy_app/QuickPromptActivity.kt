package dev.sean.pibuddy_app

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.ArrayAdapter
import android.widget.EditText
import android.widget.ListPopupWindow
import android.widget.TextView
import android.widget.Toast
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * 桌面小组件「+」秒开原生派活浮层:
 * 不加载 Flutter 引擎,毫秒级拉起键盘输入指令,直接 POST /api/sessions + /message 后退出,
 * 并立即把桌面小组件切入运行态实时跟踪进度。
 */
class QuickPromptActivity : Activity() {
    private lateinit var inputView: EditText
    private lateinit var sendBtn: TextView
    private lateinit var statusView: TextView
    private lateinit var wsBadge: TextView

    private var sending = false
    private var targetCwd = ""
    private lateinit var sheet: View

    // 派发目标:null = 新任务(POST /api/sessions 新建会话);非 null = 追加到已有会话(POST /api/sessions {path} 加载后 /message)
    private var targetSession: WidgetSessionState? = null

    // 目标工作区的候选会话:null = 还没拉到(先用本地缓存),空列表 = 拉到了但该工作区没有会话
    private var targetCandidates: List<WidgetSessionState>? = null
    private var workspaces: List<WorkspaceInfo>? = null
    private var picker: ListPopupWindow? = null

    // 查询走独立线程:避免慢查询排在提交前面拖住「派发中…」;随浮层实例关闭而关闭
    private val lookupExecutor: ExecutorService = Executors.newSingleThreadExecutor()

    // 半透明窗口(translucent)下 adjustResize 不生效:键盘会直接盖住浮层。
    // API 30+ 直接取 IME inset 把浮层顶起;更老系统退回比较根布局可见高度变化。
    private var rootHeight = 0
    private val insetListener = View.OnApplyWindowInsetsListener { _, insets ->
        if (android.os.Build.VERSION.SDK_INT >= 30) {
            val ime = insets.getInsets(android.view.WindowInsets.Type.ime()).bottom
            val nav = insets.getInsets(android.view.WindowInsets.Type.navigationBars()).bottom
            applyKeyboardInset(ime - nav)
        }
        insets
    }

    private val layoutListener = View.OnLayoutChangeListener { _, _, _, _, bottom, _, _, _, oldBottom ->
        if (android.os.Build.VERSION.SDK_INT < 30) {
            if (rootHeight == 0) rootHeight = bottom
            applyKeyboardInset(rootHeight - bottom)
        }
    }

    private fun applyKeyboardInset(keyboardPx: Int) {
        val lift = keyboardPx.coerceAtLeast(0)
        if (sheet.translationY == -lift.toFloat()) return
        sheet.animate().translationY(-lift.toFloat()).setDuration(200).start()
        if (lift == 0) rootHeight = 0
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // 浮层是桌面唯一的「无反馈即失败」入口:任何初始化异常都要显示出来,不能闪退成「点了没反应」
        try {
            setup()
        } catch (e: Throwable) {
            showFatal(e)
        }
    }

    override fun onDestroy() {
        picker?.dismiss()
        picker = null
        lookupExecutor.shutdown()
        super.onDestroy()
    }

    private fun showFatal(e: Throwable) {
        val wrap = android.widget.LinearLayout(this).apply {
            orientation = android.widget.LinearLayout.VERTICAL
            setPadding(40, 120, 40, 120)
            setBackgroundColor(0xEE161E38.toInt())
        }
        wrap.addView(android.widget.TextView(this).apply {
            text = "派活浮层初始化失败"
            setTextColor(0xFFEEF2FF.toInt())
            textSize = 18f
            setPadding(0, 0, 0, 24)
        })
        wrap.addView(android.widget.TextView(this).apply {
            text = "${e.javaClass.simpleName}: ${e.message}\n\n点任意处关闭，并发一条消息给 PiBuddy 附上这段文字即可定位修复。"
            setTextColor(0xFFA5B1CC.toInt())
            textSize = 13f
        })
        wrap.setOnClickListener { finish() }
        setContentView(wrap)
    }

    private fun setup() {
        setContentView(R.layout.activity_quick_prompt)

        val cfg = WidgetStore.loadConfig(this)
        val state = WidgetStore.loadState(this)
        sheet = findViewById(R.id.qp_sheet)
        (sheet.parent as View).addOnLayoutChangeListener(layoutListener)
        (sheet.parent as View).setOnApplyWindowInsetsListener(insetListener)
        targetCwd = intent.getStringExtra(EXTRA_CWD)?.trim().orEmpty()
            .ifBlank { state.cwd.ifBlank { cfg.cwd } }

        inputView = findViewById(R.id.qp_input)
        sendBtn = findViewById(R.id.qp_send)
        statusView = findViewById(R.id.qp_status)
        wsBadge = findViewById(R.id.qp_workspace)

        showWorkspaceLabel()
        wsBadge.setOnClickListener { showWorkspacePicker() }

        findViewById<View>(R.id.qp_scrim).setOnClickListener {
            if (!sending) finish()
        }
        findViewById<View>(R.id.qp_cancel).setOnClickListener {
            if (!sending) finish()
        }
        findViewById<View>(R.id.qp_open_app).setOnClickListener {
            openMainApp()
        }

        renderTargets()
        renderChips()
        if (cfg.configured) loadCandidates()

        if (!cfg.configured) {
            showError("尚未配置服务器，请先点右上角「完整对话」完成连接")
            sendBtn.isEnabled = false
        }

        inputView.setOnFocusChangeListener { v, hasFocus ->
            if (!hasFocus && !sending) {
                // 失焦即收起键盘,同步撤掉顶起偏移,避免浮层悬空
                val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
                imm.hideSoftInputFromWindow(v.windowToken, 0)
                applyKeyboardInset(0)
            }
        }

        sendBtn.setOnClickListener { submit() }
        inputView.setOnEditorActionListener { _, actionId, _ ->
            if (actionId == EditorInfo.IME_ACTION_SEND) {
                submit()
                true
            } else false
        }

        inputView.requestFocus()
        inputView.postDelayed({
            val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
            imm?.showSoftInput(inputView, InputMethodManager.SHOW_IMPLICIT)
        }, 60)
    }

    private fun showWorkspaceLabel() {
        wsBadge.text = "${WidgetStore.workspaceLabel(targetCwd)} ˅"
    }

    /** 点顶栏工作区胶囊切换派发目标:列表一次拉取后缓存在本实例,切换后候选会话与快捷指令都跟着换 */
    private fun showWorkspacePicker() {
        if (sending) return
        val cfg = WidgetStore.loadConfig(this)
        if (!cfg.configured) {
            openMainApp()
            return
        }
        val cached = workspaces
        if (cached != null) {
            presentWorkspacePicker(cached)
            return
        }
        wsBadge.text = "${WidgetStore.workspaceLabel(targetCwd)} …"
        lookupExecutor.execute {
            val list = WidgetClient.listWorkspaces(cfg)
            runOnUiThread {
                if (isFinishing || isDestroyed || sending) return@runOnUiThread
                showWorkspaceLabel()
                if (list.isNullOrEmpty()) {
                    showError("工作区列表拉取失败，请确认服务在线后重试")
                } else {
                    workspaces = list
                    presentWorkspacePicker(list)
                }
            }
        }
    }

    private fun presentWorkspacePicker(list: List<WorkspaceInfo>) {
        val labels = list.map { "${it.name}  ${it.cwd}" }
        val popup = ListPopupWindow(this).apply {
            setAdapter(ArrayAdapter(this@QuickPromptActivity, R.layout.qp_ws_item, android.R.id.text1, labels))
            anchorView = wsBadge
            width = minOf(dp(320), resources.displayMetrics.widthPixels - dp(48))
            height = ViewGroup.LayoutParams.WRAP_CONTENT
            isModal = false
            setOnItemClickListener { _, _, position, _ ->
                dismiss()
                picker = null
                pickWorkspace(list[position])
            }
        }
        picker = popup
        popup.show()
    }

    private fun pickWorkspace(w: WorkspaceInfo) {
        if (w.cwd == targetCwd) return
        targetCwd = w.cwd
        targetSession = null
        targetCandidates = null
        showWorkspaceLabel()
        renderTargets()
        renderChips()
        loadCandidates()
        inputView.requestFocus()
    }

    /** 候选会话按目标工作区拉:失败或为空就只剩本地缓存里同工作区的会话 */
    private fun loadCandidates() {
        val cfg = WidgetStore.loadConfig(this)
        if (!cfg.configured) return
        val cwd = targetCwd
        lookupExecutor.execute {
            val fresh = WidgetClient.listSessions(cfg, applicationContext, cwd)
            runOnUiThread {
                if (isFinishing || isDestroyed || sending || cwd != targetCwd) return@runOnUiThread
                targetCandidates = fresh
                renderTargets()
            }
        }
    }

    private fun cachedCandidates(): List<WidgetSessionState> {
        val st = WidgetStore.loadState(this)
        return (st.runningSessions + st.recentSessions)
            .filter { s -> (s.id.isNotBlank() || s.path.isNotBlank()) && (s.cwd.isBlank() || s.cwd == targetCwd) }
    }

    /**
     * 快捷指令芯片:最近在这个工作区派发过的指令(最多 3 条,长按删除);没有历史时退回三条常用模板。
     * 派活是高频重复动作,同一工作区要发的指令往往大同小异,历史比固定模板更省打字。
     */
    private fun renderChips() {
        val row = findViewById<WrapRow>(R.id.qp_chips)
        row.removeAllViews()
        val history = WidgetStore.recentPrompts(this, targetCwd).take(3)
        if (history.isEmpty()) {
            for (t in DEFAULT_CHIPS) row.addView(promptChip(t, removable = false))
            return
        }
        for (t in history) row.addView(promptChip(t, removable = true))
        val prefs = getPreferences(MODE_PRIVATE)
        if (!prefs.getBoolean(KEY_CHIP_HINT_SHOWN, false)) {
            prefs.edit().putBoolean(KEY_CHIP_HINT_SHOWN, true).apply()
            Toast.makeText(this, "长按指令芯片可删除", Toast.LENGTH_SHORT).show()
        }
    }

    private fun promptChip(text: String, removable: Boolean): TextView {
        val tv = TextView(this)
        tv.text = if (text.length > 16) text.take(16) + "…" else text
        tv.setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
        tv.setTextColor(getColor(R.color.widget_ink_muted))
        tv.setBackgroundResource(R.drawable.widget_chip_bg)
        tv.maxLines = 1
        tv.ellipsize = android.text.TextUtils.TruncateAt.END
        tv.maxWidth = dp(220)
        tv.minimumHeight = dp(28)
        tv.gravity = Gravity.CENTER
        tv.setPadding(dp(10), 0, dp(10), 0)
        tv.setOnClickListener { fillInput(text) }
        if (removable) {
            tv.setOnLongClickListener {
                if (sending) return@setOnLongClickListener true
                WidgetStore.removeRecentPrompt(this, targetCwd, text)
                renderChips()
                true
            }
        }
        return tv
    }

    private fun fillInput(text: String) {
        if (sending) return
        inputView.setText(text)
        inputView.setSelection(text.length)
        statusView.visibility = View.GONE
    }

    private fun submit() {
        if (sending) return
        val cfg = WidgetStore.loadConfig(this)
        if (!cfg.configured) {
            openMainApp()
            return
        }
        val text = inputView.text?.toString()?.trim().orEmpty()
        if (text.isEmpty()) {
            showError("请输入要派发给 PiBuddy 的内容")
            return
        }

        sending = true
        picker?.dismiss()
        picker = null
        statusView.visibility = View.GONE
        sendBtn.isEnabled = false
        sendBtn.text = "派发中…"
        inputView.isEnabled = false

        val appCtx = applicationContext
        val cwd = targetCwd
        val target = targetSession
        executor.execute {
            val result = WidgetClient.createAndSendPrompt(cfg, cwd, text, target?.id?.ifBlank { null }, target?.path?.ifBlank { null })
            if (result is QuickPromptResult.Ok) {
                WidgetStore.addRecentPrompt(appCtx, result.cwd, text)
                val summary = if (text.length > 40) "${text.substring(0, 40)}…" else text
                val prev = WidgetStore.loadState(appCtx)
                val now = System.currentTimeMillis()
                val newRun = WidgetSessionState(
                    id = result.sessionId,
                    name = target?.name?.takeIf { it.isNotBlank() } ?: summary,
                    cwd = result.cwd,
                    path = result.path,
                    lastUser = summary,
                    kind = WidgetSessionState.KIND_RUNNING,
                    startedAt = now,
                    updatedAt = now,
                )
                val mergedRuns = listOf(newRun) + prev.runningSessions.filterNot { it.id == result.sessionId }
                val next = prev.copy(
                    status = if (prev.ask != null) "ask" else "running",
                    cwd = result.cwd,
                    workspaceName = WidgetStore.workspaceLabel(result.cwd),
                    sessionId = result.sessionId,
                    // 已有会话保留原标题,新会话才用指令首句当标题
                    sessionName = target?.name?.takeIf { it.isNotBlank() } ?: summary,
                    sessionPath = result.path,
                    lastUser = summary,
                    runStartedAt = now,
                    tool = "",
                    runningCount = maxOf(prev.runningCount + 1, mergedRuns.size),
                    runningSessions = mergedRuns,
                    updatedAt = now,
                )
                WidgetStore.saveState(appCtx, next)
                PiBuddyWidgetProvider.renderAll(appCtx, next)
            }
            runOnUiThread {
                when (result) {
                    is QuickPromptResult.Ok -> {
                        Toast.makeText(appCtx, "已派发给 PiBuddy", Toast.LENGTH_SHORT).show()
                        if (!isFinishing && !isDestroyed) finish()
                    }
                    is QuickPromptResult.Error -> {
                        if (isFinishing || isDestroyed) return@runOnUiThread
                        sending = false
                        sendBtn.isEnabled = true
                        sendBtn.text = "发送"
                        inputView.isEnabled = true
                        showError(result.message)
                    }
                }
            }
        }
    }

    /** 目标胶囊:首枚「＋ 新任务」,其后运行中(带圆点)→最近会话;单选,选中即高亮 */
    private fun renderTargets() {
        val row = findViewById<WrapRow>(R.id.qp_targets)
        row.removeAllViews()
        val cur = targetSession
        val candidates = (targetCandidates ?: cachedCandidates())
            .distinctBy { it.id.ifBlank { it.path } }
            .take(5)

        row.addView(targetChip("＋ 新任务", null, cur == null))
        for (s in candidates) {
            val label = s.primaryTitle.ifBlank { "未命名会话" }
            val selected = cur != null && (cur.id.ifBlank { cur.path }) == s.id.ifBlank { s.path }
            row.addView(targetChip(label, s, selected))
        }

        val hint = findViewById<TextView>(R.id.qp_target_hint)
        val t = targetSession
        if (t == null) {
            hint.visibility = View.GONE
            inputView.hint = "给 PiBuddy 派发新任务，发送后在后台执行…"
        } else {
            hint.text = buildString {
                append(WidgetStore.workspaceLabel(t.cwd))
                if (t.lastUser.isNotBlank()) append(" · 上次：").append(t.lastUser)
                if (t.kind == WidgetSessionState.KIND_RUNNING) append(" · 运行中，发送后排队为 followUp")
            }
            hint.visibility = View.VISIBLE
            inputView.hint = "追加指令到「${t.primaryTitle.ifBlank { "该会话" }}」…"
        }
    }

    private fun targetChip(label: String, s: WidgetSessionState?, selected: Boolean): TextView {
        val tv = TextView(this)
        tv.text = if (s != null && s.kind == WidgetSessionState.KIND_RUNNING) "▶ $label" else label
        tv.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
        tv.setTextColor(if (selected) getColor(R.color.widget_accent_ink) else getColor(R.color.widget_ink_muted))
        tv.setBackgroundResource(R.drawable.widget_target_bg)
        tv.isSelected = selected
        tv.maxLines = 1
        tv.ellipsize = android.text.TextUtils.TruncateAt.END
        tv.maxWidth = dp(200)
        tv.setPadding(dp(12), dp(7), dp(12), dp(7))
        tv.setOnClickListener {
            if (sending) return@setOnClickListener
            targetSession = s
            renderTargets()
        }
        return tv
    }

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    private fun showError(msg: String) {
        statusView.text = msg
        statusView.visibility = View.VISIBLE
    }

    private fun openMainApp() {
        val intent = Intent(this, MainActivity::class.java).apply {
            action = Intent.ACTION_MAIN
            addCategory(Intent.CATEGORY_LAUNCHER)
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        startActivity(intent)
        finish()
    }

    companion object {
        const val EXTRA_CWD = "cwd"
        private const val KEY_CHIP_HINT_SHOWN = "chip_hint_shown"
        private val DEFAULT_CHIPS = listOf("查一下项目状态", "跑一下测试", "看最近改动")

        /** 提交专用线程(与实例级的 [lookupExecutor] 分开) */
        private val executor = Executors.newSingleThreadExecutor()
    }
}
