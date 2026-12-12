package dev.sean.pibuddy_app

import android.content.Context
import android.view.View
import android.view.ViewGroup

/**
 * 自动换行的横向芯片容器(原生 Android 没有内置 FlowLayout,又不想为此引入依赖)。
 * 子 View 按测量宽度依次排布,放不下就换到下一行;行间距 [gap],列间距 [gap]。
 */
class WrapRow @JvmOverloads constructor(
    context: Context,
    attrs: android.util.AttributeSet? = null,
) : ViewGroup(context, attrs) {
    private val gap = (6 * resources.displayMetrics.density).toInt()

    override fun generateDefaultLayoutParams(): LayoutParams =
        LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT)

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val widthSize = MeasureSpec.getSize(widthMeasureSpec)
        val widthMode = MeasureSpec.getMode(widthMeasureSpec)
        val maxWidth = if (widthMode == MeasureSpec.UNSPECIFIED) Int.MAX_VALUE else widthSize - paddingLeft - paddingRight
        var x = 0
        var y = 0
        var rowHeight = 0
        for (i in 0 until childCount) {
            val child = getChildAt(i)
            if (child.visibility == View.GONE) continue
            measureChildWithMargins(child, widthMeasureSpec, paddingLeft + paddingRight, heightMeasureSpec, 0)
            val cw = child.measuredWidth
            val ch = child.measuredHeight
            if (x > 0 && x + cw > maxWidth) {
                x = 0
                y += rowHeight + gap
                rowHeight = 0
            }
            x += cw + gap
            if (ch > rowHeight) rowHeight = ch
        }
        val height = if (rowHeight > 0) y + rowHeight else 0
        setMeasuredDimension(
            if (widthMode == MeasureSpec.EXACTLY) widthSize else View.resolveSize(widthSize, widthMeasureSpec),
            resolveSize(height + paddingTop + paddingBottom, heightMeasureSpec),
        )
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        val maxWidth = r - l - paddingLeft - paddingRight
        var x = paddingLeft
        var y = paddingTop
        var rowHeight = 0
        for (i in 0 until childCount) {
            val child = getChildAt(i)
            if (child.visibility == View.GONE) continue
            val cw = child.measuredWidth
            val ch = child.measuredHeight
            if (x > paddingLeft && x - paddingLeft + cw > maxWidth) {
                x = paddingLeft
                y += rowHeight + gap
                rowHeight = 0
            }
            child.layout(x, y, x + cw, y + ch)
            x += cw + gap
            if (ch > rowHeight) rowHeight = ch
        }
    }
}
