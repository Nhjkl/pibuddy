package dev.sean.pibuddy_app

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.text.Editable
import android.text.TextWatcher
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * 桌面小组件「+」秒开原生派活浮层:
 * 不加载 Flutter 引擎,毫秒级拉起键盘输入指令,直接 POST /api/sessions + /message 后退出,
 * 并立即把桌面小组件切入运行态实时跟踪进度。
 *
 * 布局定高不挤键盘:工作区/目标会话/历史指令均为单行横向滑动胶囊,工作区切换内联展开不抢焦点。
 */
class QuickPromptActivity : Activity() {
    private lateinit var inputView: EditText
    private lateinit var sendBtn: TextView
    private lateinit var statusView: TextView
    private lateinit var wsBadge: TextView
    private lateinit var wsScroll: View
    private lateinit var wsRow: LinearLayout

    private var sending = false
    private var configured = false
    private var targetCwd = ""
    private var wsExpanded = false
    private lateinit var sheet: View

    // 派发目标:null = 新任务(POST /api/sessions 新建会话);非 null = 追加到已有会话(POST /api/sessions {path} 加载后 /message)
    private var targetSession: WidgetSessionState? = null

    // 目标工作区的候选会话:null = 还没拉到(先用本地缓存),空列表 = 拉到了但该工作区没有会话
    private var targetCandidates: List<WidgetSessionState>? = null
    private var workspaces: List<WorkspaceInfo>? = null

    // 查询走独立线程:避免慢查询排在提交前面拖住「派发中…」;随浮层实例关闭而关闭
    private val lookupExecutor: ExecutorService = Executors.newSingleThreadExecutor()

    // 半透明窗口(translucent)下 adjustResize 不生效:键盘会直接盖住浮层。
    // API 30+ 直接取 IME inset 把浮层顶起;更老系统退回比较根布局可见高度变化。
    private var rootHeight = 0
    private var currentTheme: WidgetThemePack = WidgetTheme.defaultPack
    private val insetListener = View.OnApplyWindowInsetsListener { _, insets ->
        if (android.os.Build.VERSION.SDK_INT >= 30) {
            val ime = insets.getInsets(android.view.WindowInsets.Type.ime()).bottom
            val nav = insets.getInsets(android.view.WindowInsets.Type.navigationBars()).bottom
            applyKeyboardInset(ime - nav)
        }
        insets
    }

    private val layoutListener = View.OnLayoutChangeListener { _, _, _, _, bottom, _, _, _, _ ->
        if (android.os.Build.VERSION.SDK_INT < 30) {
            if (rootHeight == 0) rootHeight = bottom
            applyKeyboardInset(rootHeight - bottom)
        }
    }

    private fun applyKeyboardInset(keyboardPx: Int) {
        val lift = keyboardPx.coerceAtLeast(0)
        if (sheet.translationY == -lift.toFloat()) return
        sheet.animate().translationY(-lift.toFloat()).setDuration(180).start()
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
        lookupExecutor.shutdown()
        super.onDestroy()
    }

    private fun showFatal(e: Throwable) {
        val wrap = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(40, 120, 40, 120)
            setBackgroundColor(0xEE161E38.toInt())
        }
        wrap.addView(TextView(this).apply {
            text = "派活浮层初始化失败"
            setTextColor(0xFFEEF2FF.toInt())
            textSize = 18f
            setPadding(0, 0, 0, 24)
        })
        wrap.addView(TextView(this).apply {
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
        configured = cfg.configured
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
        wsScroll = findViewById(R.id.qp_ws_scroll)
        wsRow = findViewById(R.id.qp_ws_row)
        applyTheme()

        showWorkspaceLabel()
        wsBadge.setOnClickListener { toggleWorkspaceDrawer() }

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
        if (configured) loadCandidates()

        if (!configured) {
            showError("尚未配置服务器，请先点右上角「完整对话」完成连接")
        }

        inputView.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
            override fun afterTextChanged(s: Editable?) {
                syncSendButton()
            }
        })
        syncSendButton()

        inputView.setOnFocusChangeListener { v, hasFocus ->
            if (!hasFocus && !sending) {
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

    /** 浮层色板跟随桌面小组件主题(与卡片本体同一套 WidgetThemePack) */
    private fun applyTheme() {
        val t = WidgetTheme.resolve(this)
        currentTheme = t
        sheet.setBackgroundResource(t.quickCardBg)
        findViewById<View>(R.id.qp_handle).setBackgroundResource(t.handleBg)
        findViewById<TextView>(R.id.qp_title).apply {
            setTextColor(getColor(t.ink))
        }
        wsBadge.setTextColor(getColor(t.statusRunning))
        wsBadge.setBackgroundResource(t.badgeRunning)
        inputView.setTextColor(getColor(t.ink))
        inputView.setHintTextColor(getColor(t.inkFaint))
        inputView.setBackgroundResource(t.inputBg)
        sendBtn.setTextColor(getColor(t.accentInk))
        sendBtn.setBackgroundResource(t.sendBg)
        statusView.setTextColor(getColor(t.statusAsk))
        findViewById<TextView>(R.id.qp_cancel).apply {
            setTextColor(getColor(t.inkMuted))
            setBackgroundResource(t.chipBg)
        }
        findViewById<TextView>(R.id.qp_open_app).apply {
            setTextColor(getColor(t.inkMuted))
            setBackgroundResource(t.chipBg)
        }
        findViewById<TextView>(R.id.qp_hint).setTextColor(getColor(t.inkFaint))
        findViewById<TextView>(R.id.qp_target_hint).setTextColor(getColor(t.inkFaint))
    }

    private fun syncSendButton() {
        val hasText = !inputView.text?.toString()?.trim().isNullOrEmpty()
        sendBtn.isEnabled = configured && !sending && hasText
        sendBtn.alpha = if (sendBtn.isEnabled) 1f else 0.45f
    }

    private fun showWorkspaceLabel() {
        val arrow = if (wsExpanded) "˄" else "˅"
        wsBadge.text = "${WidgetStore.workspaceLabel(targetCwd)} $arrow"
    }

    /** 内联展开/收起工作区横向胶囊栏,不弹系统弹窗也不抢输入框焦点 */
    private fun toggleWorkspaceDrawer() {
        if (sending) return
        if (!configured) {
            openMainApp()
            return
        }
        if (wsExpanded) {
            wsExpanded = false
            wsScroll.visibility = View.GONE
            showWorkspaceLabel()
            return
        }
        val cached = workspaces
        if (cached != null) {
            wsExpanded = true
            renderWorkspacePills(cached)
            wsScroll.visibility = View.VISIBLE
            showWorkspaceLabel()
            return
        }
        wsBadge.text = "${WidgetStore.workspaceLabel(targetCwd)} …"
        val cfg = WidgetStore.loadConfig(this)
        lookupExecutor.execute {
            val list = WidgetClient.listWorkspaces(cfg)
            runOnUiThread {
                if (isFinishing || isDestroyed || sending) return@runOnUiThread
                if (list.isNullOrEmpty()) {
                    showWorkspaceLabel()
                    showError("工作区列表拉取失败，请确认服务在线后重试")
                } else {
                    workspaces = list
                    wsExpanded = true
                    renderWorkspacePills(list)
                    wsScroll.visibility = View.VISIBLE
                    showWorkspaceLabel()
                }
            }
        }
    }

    private fun renderWorkspacePills(list: List<WorkspaceInfo>) {
        wsRow.removeAllViews()
        list.forEachIndexed { idx, w ->
            val selected = w.cwd == targetCwd
            val tv = TextView(this).apply {
                text = w.name.ifBlank { WidgetStore.workspaceLabel(w.cwd) }
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
                setTextColor(getColor(if (selected) currentTheme.accentInk else currentTheme.inkMuted))
                setBackgroundResource(currentTheme.targetBg)
                isSelected = selected
                maxLines = 1
                ellipsize = android.text.TextUtils.TruncateAt.END
                maxWidth = dp(180)
                minimumHeight = dp(30)
                gravity = Gravity.CENTER
                setPadding(dp(11), dp(5), dp(11), dp(5))
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                ).apply {
                    if (idx > 0) marginStart = dp(7)
                }
                setOnClickListener { pickWorkspace(w) }
            }
            wsRow.addView(tv)
        }
    }

    private fun pickWorkspace(w: WorkspaceInfo) {
        wsExpanded = false
        wsScroll.visibility = View.GONE
        if (w.cwd == targetCwd) {
            showWorkspaceLabel()
            return
        }
        targetCwd = w.cwd
        targetSession = null
        targetCandidates = null
        statusView.visibility = View.GONE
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
     * 快捷指令芯片:单行横向滑动,最近在本工作区派发过的指令(最多 5 条,长按删除);
     * 没有历史时退回三条常用模板。
     */
    private fun renderChips() {
        val row = findViewById<LinearLayout>(R.id.qp_chips)
        row.removeAllViews()
        val history = WidgetStore.recentPrompts(this, targetCwd).take(5)
        if (history.isEmpty()) {
            DEFAULT_CHIPS.forEachIndexed { idx, t ->
                row.addView(promptChip(t, removable = false, leftGap = idx > 0))
            }
            return
        }
        history.forEachIndexed { idx, t ->
            row.addView(promptChip(t, removable = true, leftGap = idx > 0))
        }
        val prefs = getPreferences(MODE_PRIVATE)
        if (!prefs.getBoolean(KEY_CHIP_HINT_SHOWN, false)) {
            prefs.edit().putBoolean(KEY_CHIP_HINT_SHOWN, true).apply()
            Toast.makeText(this, "长按历史指令芯片可删除", Toast.LENGTH_SHORT).show()
        }
    }

    private fun promptChip(text: String, removable: Boolean, leftGap: Boolean): TextView =
        TextView(this).apply {
            this.text = if (text.length > 16) text.take(16) + "…" else text
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
            setTextColor(getColor(currentTheme.inkMuted))
            setBackgroundResource(currentTheme.chipBg)
            maxLines = 1
            ellipsize = android.text.TextUtils.TruncateAt.END
            maxWidth = dp(200)
            minimumHeight = dp(28)
            gravity = Gravity.CENTER
            setPadding(dp(10), 0, dp(10), 0)
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply {
                if (leftGap) marginStart = dp(7)
            }
            setOnClickListener { fillInput(text) }
            if (removable) {
                setOnLongClickListener {
                    if (sending) return@setOnLongClickListener true
                    WidgetStore.removeRecentPrompt(this@QuickPromptActivity, targetCwd, text)
                    renderChips()
                    true
                }
            }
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
        wsExpanded = false
        wsScroll.visibility = View.GONE
        showWorkspaceLabel()
        statusView.visibility = View.GONE
        sendBtn.text = "派发中…"
        inputView.isEnabled = false
        syncSendButton()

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
                        sendBtn.text = "发送"
                        inputView.isEnabled = true
                        syncSendButton()
                        showError(result.message)
                    }
                }
            }
        }
    }

    /** 目标胶囊:单行横向滑动,首枚「＋ 新任务」,其后运行中(带 ▶)→最近会话;单选,选中即高亮 */
    private fun renderTargets() {
        val row = findViewById<LinearLayout>(R.id.qp_targets)
        row.removeAllViews()
        val cur = targetSession
        val candidates = (targetCandidates ?: cachedCandidates())
            .distinctBy { it.id.ifBlank { it.path } }
            .take(6)

        row.addView(targetChip("＋ 新任务", null, cur == null, leftGap = false))
        for (s in candidates) {
            val label = s.primaryTitle.ifBlank { "未命名会话" }
            val selected = cur != null && (cur.id.ifBlank { cur.path }) == s.id.ifBlank { s.path }
            row.addView(targetChip(label, s, selected, leftGap = true))
        }

        val hint = findViewById<TextView>(R.id.qp_target_hint)
        val t = targetSession
        if (t == null) {
            hint.visibility = View.GONE
            inputView.hint = "给 PiBuddy 派发新任务，发送后在后台执行…"
        } else {
            hint.text = buildString {
                if (t.kind == WidgetSessionState.KIND_RUNNING) append("运行中(排队为 followUp)") else append("追问该会话")
                if (t.lastUser.isNotBlank()) append(" · 上次：").append(t.lastUser)
            }
            hint.visibility = View.VISIBLE
            inputView.hint = "追加指令到「${t.primaryTitle.ifBlank { "该会话" }}」…"
        }
    }

    private fun targetChip(label: String, s: WidgetSessionState?, selected: Boolean, leftGap: Boolean): TextView =
        TextView(this).apply {
            text = if (s != null && s.kind == WidgetSessionState.KIND_RUNNING) "▶ $label" else label
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            setTextColor(if (selected) getColor(currentTheme.accentInk) else getColor(currentTheme.inkMuted))
            setBackgroundResource(currentTheme.targetBg)
            isSelected = selected
            maxLines = 1
            ellipsize = android.text.TextUtils.TruncateAt.END
            maxWidth = dp(180)
            minimumHeight = dp(32)
            gravity = Gravity.CENTER
            setPadding(dp(12), dp(6), dp(12), dp(6))
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply {
                if (leftGap) marginStart = dp(7)
            }
            setOnClickListener {
                if (sending) return@setOnClickListener
                targetSession = s
                renderTargets()
            }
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
