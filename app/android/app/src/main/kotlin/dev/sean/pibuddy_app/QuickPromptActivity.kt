package dev.sean.pibuddy_app

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.graphics.Rect
import android.os.Bundle
import android.view.View
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.TextView
import android.widget.Toast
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
    private var targetCandidates: List<WidgetSessionState> = emptyList()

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

        wsBadge.text = WidgetStore.workspaceLabel(targetCwd)

        findViewById<View>(R.id.qp_scrim).setOnClickListener {
            if (!sending) finish()
        }
        findViewById<View>(R.id.qp_cancel).setOnClickListener {
            if (!sending) finish()
        }
        findViewById<View>(R.id.qp_open_app).setOnClickListener {
            openMainApp()
        }
        findViewById<View>(R.id.qp_target).setOnClickListener {
            if (!sending) showTargetPicker()
        }
        applyTarget()

        // 进入时顺手拉一次候选会话列表(最近活跃 + 运行中),失败则只用本地缓存
        if (cfg.configured) {
            executor.execute {
                val fresh = WidgetClient.listSessions(cfg, applicationContext, targetCwd)
                runOnUiThread {
                    if (isFinishing || isDestroyed || sending) return@runOnUiThread
                    if (fresh.isNotEmpty()) {
                        targetCandidates = fresh
                        applyTarget()
                    }
                }
            }
        }

        // 快捷芯片:点一下填入输入框,光标移至末尾方便直接发或补充细节
        val chips = listOf(R.id.qp_chip_1, R.id.qp_chip_2, R.id.qp_chip_3)
        for (id in chips) {
            val chip = findViewById<TextView>(id)
            chip.setOnClickListener {
                if (sending) return@setOnClickListener
                val text = chip.text.toString()
                inputView.setText(text)
                inputView.setSelection(text.length)
                statusView.visibility = View.GONE
            }
        }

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
                val summary = if (text.length > 40) "${text.substring(0, 40)}…" else text
                val prev = WidgetStore.loadState(appCtx)
                val newRun = WidgetSessionState(
                    id = result.sessionId,
                    name = summary,
                    cwd = result.cwd,
                    path = result.path,
                    lastUser = summary,
                    kind = WidgetSessionState.KIND_RUNNING,
                    updatedAt = System.currentTimeMillis(),
                )
                val mergedRuns = listOf(newRun) + prev.runningSessions.filterNot { it.id == result.sessionId }
                val next = prev.copy(
                    status = if (prev.ask != null) "ask" else "running",
                    cwd = result.cwd,
                    workspaceName = WidgetStore.workspaceLabel(result.cwd),
                    sessionId = result.sessionId,
                    sessionName = summary,
                    sessionPath = result.path,
                    lastUser = summary,
                    runningCount = maxOf(prev.runningCount + 1, mergedRuns.size),
                    runningSessions = mergedRuns,
                    updatedAt = System.currentTimeMillis(),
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

    private fun applyTarget() {
        val t = targetSession
        val tv = findViewById<TextView>(R.id.qp_target)
        val hint = findViewById<TextView>(R.id.qp_target_hint)
        if (t == null) {
            tv.text = "派发到：新任务"
            hint.visibility = View.GONE
        } else {
            tv.text = "派发到：${WidgetStore.workspaceLabel(t.cwd)} · ${t.primaryTitle.ifBlank { "未命名会话" }}"
            hint.text = buildString {
                if (t.lastUser.isNotBlank()) append("上次指令：").append(t.lastUser)
                if (t.kind == WidgetSessionState.KIND_RUNNING) {
                    if (isNotEmpty()) append('\n')
                    append("运行中 · 发送后会排队为 followUp")
                }
            }
            hint.visibility = if (hint.text.isNullOrBlank()) View.GONE else View.VISIBLE
        }
    }

    private fun showTargetPicker() {
        val cached = targetCandidates.ifEmpty {
            val st = WidgetStore.loadState(this)
            (st.runningSessions.filter { it.id.isNotBlank() || it.path.isNotBlank() } +
              st.recentSessions.filter { it.id.isNotBlank() || it.path.isNotBlank() })
                .distinctBy { it.id.ifBlank { it.path } }
        }
        val labels = ArrayList<String>()
        val items = ArrayList<WidgetSessionState?>()
        labels.add("＋ 新任务（${WidgetStore.workspaceLabel(targetCwd)}）")
        items.add(null)
        for (s in cached.distinctBy { it.id.ifBlank { it.path } }.take(12)) {
            val ws = WidgetStore.workspaceLabel(s.cwd)
            val title = s.primaryTitle.ifBlank { "未命名会话" }
            val tag = when (s.kind) {
                WidgetSessionState.KIND_RUNNING -> " ▶ 运行中"
                WidgetSessionState.KIND_ASK -> " ? 待决策"
                else -> ""
            }
            labels.add("[$ws] $title$tag")
            items.add(s)
        }
        android.app.AlertDialog.Builder(this)
            .setTitle("派发到哪个会话？")
            .setItems(labels.toTypedArray()) { _, which ->
                targetSession = items[which]
                applyTarget()
            }
            .setNegativeButton("取消", null)
            .show()
    }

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
        private val executor = Executors.newSingleThreadExecutor()
    }
}
