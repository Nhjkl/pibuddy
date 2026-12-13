package dev.sean.pibuddy_app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.text.Editable
import android.text.TextWatcher
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import java.util.concurrent.Executors

/**
 * 桌面小组件决策卡原生完整浮层:
 * 当决策卡选项文案较长、选项数超过 3 个、或用户想输入自定义回复时秒开(不冷启动 Flutter 引擎),
 * 完整展示问题、补充说明、实时倒计时与全部选项,一键点选或自定义回复后自动同步小组件;
 * 有多张排队决策卡时答完自动衔接下一张。
 */
class QuickAskActivity : Activity() {
    private lateinit var sheet: View
    private lateinit var badgeView: TextView
    private lateinit var scopeView: TextView
    private lateinit var countdownView: TextView
    private lateinit var titleView: TextView
    private lateinit var hintView: TextView
    private lateinit var optionsContainer: LinearLayout
    private lateinit var statusView: TextView
    private lateinit var inputView: EditText
    private lateinit var sendBtn: TextView

    private val handler = Handler(Looper.getMainLooper())
    private var currentAsk: WidgetAskState? = null
    private var totalAsks = 1
    private var submitting = false
    private var rootHeight = 0
    private var currentTheme: WidgetThemePack = WidgetTheme.defaultPack

    private val tickRunnable = object : Runnable {
        override fun run() {
            updateCountdown()
            handler.postDelayed(this, 1000L)
        }
    }

    private val insetListener = View.OnApplyWindowInsetsListener { _, insets ->
        if (Build.VERSION.SDK_INT >= 30) {
            val ime = insets.getInsets(android.view.WindowInsets.Type.ime()).bottom
            val nav = insets.getInsets(android.view.WindowInsets.Type.navigationBars()).bottom
            applyKeyboardInset(ime - nav)
        }
        insets
    }

    private val layoutListener = View.OnLayoutChangeListener { _, _, _, _, bottom, _, _, _, _ ->
        if (Build.VERSION.SDK_INT < 30) {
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
        try {
            setup()
        } catch (e: Throwable) {
            Toast.makeText(this, "决策卡加载失败: ${e.message}", Toast.LENGTH_SHORT).show()
            finish()
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        bindFromStore()
    }

    override fun onDestroy() {
        handler.removeCallbacks(tickRunnable)
        super.onDestroy()
    }

    private fun setup() {
        setContentView(R.layout.activity_quick_ask)

        sheet = findViewById(R.id.qa_sheet)
        (sheet.parent as View).addOnLayoutChangeListener(layoutListener)
        (sheet.parent as View).setOnApplyWindowInsetsListener(insetListener)

        badgeView = findViewById(R.id.qa_badge)
        scopeView = findViewById(R.id.qa_scope)
        countdownView = findViewById(R.id.qa_countdown)
        titleView = findViewById(R.id.qa_title)
        hintView = findViewById(R.id.qa_hint)
        optionsContainer = findViewById(R.id.qa_options_container)
        statusView = findViewById(R.id.qa_status)
        inputView = findViewById(R.id.qa_input)
        sendBtn = findViewById(R.id.qa_send)

        findViewById<View>(R.id.qa_scrim).setOnClickListener {
            if (!submitting) finish()
        }
        findViewById<View>(R.id.qa_open_app).setOnClickListener { openSessionInApp() }

        inputView.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
            override fun afterTextChanged(s: Editable?) {
                syncSendButton()
            }
        })
        inputView.setOnEditorActionListener { _, actionId, _ ->
            if (actionId == EditorInfo.IME_ACTION_SEND) {
                submitCustom()
                true
            } else false
        }
        sendBtn.setOnClickListener { submitCustom() }

        applyTheme()
        bindFromStore()
    }

    /** 浮层色板跟随桌面小组件主题(与卡片本体同一套 WidgetThemePack) */
    private fun applyTheme() {
        val t = WidgetTheme.resolve(this)
        sheet.setBackgroundResource(t.quickCardBg)
        findViewById<View>(R.id.qa_handle).setBackgroundResource(t.handleBg)
        findViewById<View>(R.id.qa_badge_wrap).setBackgroundResource(t.badgeAsk)
        findViewById<ImageView>(R.id.qa_badge_dot).setImageResource(t.dotAsk)
        badgeView.setTextColor(getColor(t.statusAsk))
        scopeView.setTextColor(getColor(t.inkMuted))
        countdownView.setTextColor(getColor(t.statusAsk))
        titleView.setTextColor(getColor(t.ink))
        hintView.setTextColor(getColor(t.inkMuted))
        statusView.setTextColor(getColor(t.statusAsk))
        inputView.setTextColor(getColor(t.ink))
        inputView.setHintTextColor(getColor(t.inkFaint))
        inputView.setBackgroundResource(t.inputBg)
        sendBtn.setTextColor(getColor(t.accentInk))
        sendBtn.setBackgroundResource(t.sendBg)
        findViewById<TextView>(R.id.qa_open_app).apply {
            setTextColor(getColor(t.inkMuted))
            setBackgroundResource(t.chipBg)
        }
        currentTheme = t
    }

    private fun bindFromStore() {
        val state = WidgetStore.loadState(this)
        val wantSid = intent.getStringExtra(EXTRA_SID).orEmpty()
        val wantReqId = intent.getStringExtra(EXTRA_REQ_ID).orEmpty()
        val allAsks = if (state.asks.isNotEmpty()) state.asks else listOfNotNull(state.ask)
        val ask = allAsks.firstOrNull {
            (wantReqId.isNotBlank() && it.reqId == wantReqId) ||
                (wantSid.isNotBlank() && it.sid == wantSid)
        } ?: state.ask

        if (ask == null || ask.reqId.isBlank()) {
            Toast.makeText(this, "当前没有待处理的决策卡", Toast.LENGTH_SHORT).show()
            finish()
            return
        }
        totalAsks = maxOf(state.askCount, allAsks.size, 1)
        renderAsk(ask)
    }

    private fun renderAsk(ask: WidgetAskState) {
        currentAsk = ask
        submitting = false
        statusView.visibility = View.GONE
        inputView.setText("")
        inputView.isEnabled = true
        syncSendButton()

        badgeView.text = if (totalAsks > 1) "待决策 · 剩余 $totalAsks" else "待决策"
        val ws = WidgetStore.workspaceLabel(ask.cwd)
        scopeView.text = if (ask.sessionName.isNotBlank() && ask.sessionName != ws) {
            "$ws · ${ask.sessionName}"
        } else ws

        titleView.text = ask.title.ifBlank { "等待你的选择" }
        if (ask.hint.isNotBlank()) {
            hintView.text = ask.hint
            hintView.visibility = View.VISIBLE
        } else {
            hintView.visibility = View.GONE
        }

        optionsContainer.removeAllViews()
        val recIdx = ask.recommended.coerceIn(0, (ask.options.size - 1).coerceAtLeast(0))
        ask.options.forEachIndexed { idx, opt ->
            optionsContainer.addView(buildOptionButton(opt, idx == recIdx, idx > 0))
        }

        handler.removeCallbacks(tickRunnable)
        updateCountdown()
        if (ask.deadline != null && ask.deadline > System.currentTimeMillis()) {
            handler.postDelayed(tickRunnable, 1000L)
        }
    }

    private fun buildOptionButton(label: String, recommended: Boolean, topGap: Boolean): View {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setBackgroundResource(if (recommended) currentTheme.optRecBg else currentTheme.optBg)
            setPadding(dp(14), dp(11), dp(14), dp(11))
            minimumHeight = dp(44)
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply {
                if (topGap) topMargin = dp(8)
            }
            setOnClickListener { submitAnswer(label) }
        }

        val textView = TextView(this).apply {
            text = label
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            setTextColor(getColor(if (recommended) currentTheme.accentInk else currentTheme.ink))
            if (recommended) setTypeface(typeface, android.graphics.Typeface.BOLD)
            setLineSpacing(dp(2).toFloat(), 1f)
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        }
        row.addView(textView)

        if (recommended) {
            val tag = TextView(this).apply {
                text = "推荐"
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 10.5f)
                setTextColor(getColor(currentTheme.accent))
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                setPadding(dp(8), 0, 0, 0)
            }
            row.addView(tag)
        }
        return row
    }

    private fun updateCountdown() {
        val ask = currentAsk
        val deadline = ask?.deadline
        if (deadline == null) {
            countdownView.visibility = View.GONE
            return
        }
        val remainMs = deadline - System.currentTimeMillis()
        if (remainMs <= 0L) {
            countdownView.text = "倒计时已结束，正在同步结果…"
            countdownView.visibility = View.VISIBLE
            handler.removeCallbacks(tickRunnable)
            return
        }
        val sec = ((remainMs + 500L) / 1000L).coerceAtLeast(1L)
        countdownView.text = "${sec}s 后将自动选择推荐项（点击任意项或输入回复立即生效）"
        countdownView.visibility = View.VISIBLE
    }

    private fun syncSendButton() {
        val hasText = !inputView.text?.toString()?.trim().isNullOrEmpty()
        sendBtn.isEnabled = !submitting && hasText
        sendBtn.alpha = if (sendBtn.isEnabled) 1f else 0.45f
    }

    private fun submitCustom() {
        val text = inputView.text?.toString()?.trim().orEmpty()
        if (text.isEmpty()) return
        submitAnswer(text)
    }

    private fun submitAnswer(value: String) {
        if (submitting) return
        val ask = currentAsk ?: return
        val cfg = WidgetStore.loadConfig(this)
        if (!cfg.configured) {
            showError("尚未配置服务器，请点右上角进入完整对话")
            return
        }

        submitting = true
        setOptionsEnabled(false)
        inputView.isEnabled = false
        syncSendButton()
        statusView.text = "正在提交：$value…"
        statusView.visibility = View.VISIBLE

        val appCtx = applicationContext
        executor.execute {
            val res = WidgetClient.submitAnswer(cfg, ask.sid, ask.reqId, value)
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                when (res) {
                    is AnswerResult.Ok, is AnswerResult.Expired -> {
                        WidgetStore.markAskSeenIfNew(appCtx, ask.sid, ask.reqId)
                        AskNotifier.cancelAsk(appCtx, ask.sid)
                        val next = WidgetStore.optimisticDismissAsk(WidgetStore.loadState(appCtx), ask.sid, ask.reqId)
                        WidgetStore.saveState(appCtx, next)
                        val banner = if (res is AnswerResult.Ok) "已选择：$value ✓" else "该决策卡已处理，正在更新…"
                        PiBuddyWidgetProvider.renderAllWithBanner(appCtx, next, banner)
                        PiBuddyWidgetProvider.scheduleVerifyRefresh(appCtx, 1_200L)

                        val nextAsk = next.ask
                        if (nextAsk != null && nextAsk.reqId.isNotBlank()) {
                            Toast.makeText(appCtx, if (res is AnswerResult.Ok) "已提交，切换下一张决策卡" else "已处理，切换下一张", Toast.LENGTH_SHORT).show()
                            totalAsks = maxOf(next.askCount, next.asks.size, 1)
                            renderAsk(nextAsk)
                        } else {
                            Toast.makeText(appCtx, if (res is AnswerResult.Ok) "已回复：$value" else "该决策卡已处理", Toast.LENGTH_SHORT).show()
                            finish()
                        }
                    }
                    is AnswerResult.Error -> {
                        submitting = false
                        setOptionsEnabled(true)
                        inputView.isEnabled = true
                        syncSendButton()
                        showError("提交失败：${res.message}")
                    }
                }
            }
        }
    }

    private fun setOptionsEnabled(enabled: Boolean) {
        for (i in 0 until optionsContainer.childCount) {
            val v = optionsContainer.getChildAt(i)
            v.isEnabled = enabled
            v.alpha = if (enabled) 1f else 0.55f
        }
    }

    private fun showError(msg: String) {
        statusView.text = msg
        statusView.visibility = View.VISIBLE
    }

    private fun openSessionInApp() {
        val ask = currentAsk
        val intent = if (ask != null && ask.cwd.isNotBlank() && (ask.sid.isNotBlank() || ask.path.isNotBlank())) {
            val uri = Uri.Builder()
                .scheme("pibuddy")
                .authority("open")
                .appendQueryParameter("sid", ask.sid)
                .appendQueryParameter("cwd", ask.cwd)
                .appendQueryParameter("path", ask.path)
                .build()
            Intent(Intent.ACTION_VIEW, uri, this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
                putExtra(MainActivity.EXTRA_WIDGET_LINK, uri.toString())
            }
        } else {
            Intent(this, MainActivity::class.java).apply {
                action = Intent.ACTION_MAIN
                addCategory(Intent.CATEGORY_LAUNCHER)
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
        }
        startActivity(intent)
        finish()
    }

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    companion object {
        const val EXTRA_SID = "sid"
        const val EXTRA_REQ_ID = "req_id"

        private val executor = Executors.newSingleThreadExecutor()
    }
}
