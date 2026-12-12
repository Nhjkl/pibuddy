package dev.sean.pibuddy_app

import android.content.Context
import android.util.AttributeSet
import android.view.View
import android.view.ViewGroup

/**
 * 自动换行的横向芯片容器(原生 Android 没有内置 FlowLayout,又不想为此引入依赖)。
 * 子 View 按测量宽度依次排布,放不下就换到下一行;行间距 [gap],列间距 [gap]。
 *
 * 布局参数必须是 MarginLayoutParams:ViewGroup.measureChildWithMargins 对子 View 的 params
 * 做硬 cast,给基础 LayoutParams 会在首次布局时抛 ClassCastException(浮层直接闪退)。
 */
class WrapRow @JvmOverloads constructor(
    context: Context,
    attrs: AttributeSet? = null,
) : ViewGroup(context, attrs) {
    private val gap = (6 * resources.displayMetrics.density).toInt()

    override fun generateDefaultLayoutParams(): LayoutParams =
        MarginLayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT)

    override fun generateLayoutParams(attrs: AttributeSet?): LayoutParams =
        MarginLayoutParams(context, attrs)

    override fun generateLayoutParams(p: LayoutParams?): LayoutParams = when (p) {
        is MarginLayoutParams -> MarginLayoutParams(p)
        null -> generateDefaultLayoutParams()
        else -> MarginLayoutParams(p)
    }

    override fun checkLayoutParams(p: LayoutParams?): Boolean = p is MarginLayoutParams

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val widthMode = MeasureSpec.getMode(widthMeasureSpec)
        val widthSize = MeasureSpec.getSize(widthMeasureSpec)
        val innerWidth = if (widthMode == MeasureSpec.UNSPECIFIED) Int.MAX_VALUE else (widthSize - paddingLeft - paddingRight).coerceAtLeast(0)
        var x = 0
        var y = 0
        var rowHeight = 0
        var maxWidth = 0
        for (i in 0 until childCount) {
            val child = getChildAt(i)
            if (child.visibility == View.GONE) continue
            val lp = child.layoutParams as MarginLayoutParams
            measureChildWithMargins(child, widthMeasureSpec, 0, heightMeasureSpec, 0)
            val cw = child.measuredWidth + lp.leftMargin + lp.rightMargin
            val ch = child.measuredHeight + lp.topMargin + lp.bottomMargin
            if (x > 0 && x + cw > innerWidth) {
                if (x - gap > maxWidth) maxWidth = x - gap
                x = 0
                y += rowHeight + gap
                rowHeight = 0
            }
            x += cw + gap
            if (ch > rowHeight) rowHeight = ch
        }
        if (x > 0 && x - gap > maxWidth) maxWidth = x - gap
        val contentHeight = if (rowHeight > 0) y + rowHeight else 0
        val width = if (widthMode == MeasureSpec.EXACTLY) widthSize else resolveSize(maxWidth + paddingLeft + paddingRight, widthMeasureSpec)
        setMeasuredDimension(width, resolveSize(contentHeight + paddingTop + paddingBottom, heightMeasureSpec))
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        val innerWidth = (r - l - paddingLeft - paddingRight).coerceAtLeast(0)
        var x = paddingLeft
        var y = paddingTop
        var rowHeight = 0
        for (i in 0 until childCount) {
            val child = getChildAt(i)
            if (child.visibility == View.GONE) continue
            val lp = child.layoutParams as MarginLayoutParams
            val cw = child.measuredWidth + lp.leftMargin + lp.rightMargin
            val ch = child.measuredHeight + lp.topMargin + lp.bottomMargin
            if (x > paddingLeft && x - paddingLeft + cw > innerWidth) {
                x = paddingLeft
                y += rowHeight + gap
                rowHeight = 0
            }
            child.layout(x + lp.leftMargin, y + lp.topMargin, x + lp.leftMargin + child.measuredWidth, y + lp.topMargin + child.measuredHeight)
            x += cw + gap
            if (ch > rowHeight) rowHeight = ch
        }
    }
}
