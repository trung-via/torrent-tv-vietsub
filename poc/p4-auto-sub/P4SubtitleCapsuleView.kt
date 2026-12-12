// SPDX-License-Identifier: GPL-3.0-only
package com.spacesarmat.omp.player

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Shader
import android.widget.TextView
import kotlin.math.ceil

/**
 * Draw a connected rounded silhouette following each measured visual line.
 * All line shapes share one fill per contour, including overlapping padding. Nested low-alpha outlines feather the edge using
 * ordinary hardware Canvas drawing; no capture/blur of VLC video or shader
 * on the video surface. Only the AI TextView uses this class.
 */
internal class P4SubtitleCapsuleView(context: Context) : TextView(context) {
    private val density = resources.displayMetrics.density
    private val ink = Paint(Paint.ANTI_ALIAS_FLAG)
    private val silhouette = Path()
    private var capsule = false

    internal fun setCapsuleEnabled(enabled: Boolean) {
        capsule = enabled
        // Reserve space for all three contours inside the view, including
        // narrow single-line cues; the Activity compensates width and margin.
        val x = if (enabled) ceil(24f * density).toInt() else 0
        val y = if (enabled) ceil(13f * density).toInt() else 0
        setPadding(x, y, x, y)
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        val textLayout = layout
        if (capsule && text.isNotBlank() && textLayout != null && textLayout.lineCount > 0) {
            val lefts = FloatArray(textLayout.lineCount) { textLayout.getLineLeft(it) }
            val rights = FloatArray(textLayout.lineCount) { textLayout.getLineRight(it) }
            val tops = FloatArray(textLayout.lineCount + 1) { textLayout.getLineTop(it).toFloat() }
            val saved = canvas.save()
            canvas.translate(compoundPaddingLeft.toFloat(), totalPaddingTop.toFloat())
            // Same complete silhouette each pass; no per-line double-alpha
            // seam. The outer two low-opacity contours make a soft 6dp edge.
            drawContour(canvas, lefts, rights, tops, 24f, 13f, 10, 10)
            drawContour(canvas, lefts, rights, tops, 21f, 10f, 18, 18)
            drawContour(canvas, lefts, rights, tops, 18f, 7f, 128, 142)
            canvas.restoreToCount(saved)
        }
        super.onDraw(canvas)
    }

    private fun drawContour(canvas: Canvas, lefts: FloatArray, rights: FloatArray,
                            tops: FloatArray, horizontalDp: Float, verticalDp: Float,
                            topAlpha: Int, bottomAlpha: Int) {
        val px = horizontalDp * density
        val py = verticalDp * density
        val top = tops.first() - py
        val bottom = tops.last() + py
        // Same winding direction: overlapping rounded lines form one filled
        // silhouette, without dark seams from drawing each line separately.
        silhouette.rewind()
        silhouette.fillType = Path.FillType.WINDING
        for (line in lefts.indices) {
            val left = lefts[line] - px
            val right = rights[line] + px
            val lineTop = tops[line] - py
            val lineBottom = tops[line + 1] + py
            val radius = minOf(16f * density, (right - left) / 2f, (lineBottom - lineTop) / 2f)
            silhouette.addRoundRect(left, lineTop, right, lineBottom, radius, radius, Path.Direction.CW)
        }
        ink.shader = if (topAlpha == bottomAlpha) null else LinearGradient(
            0f, top, 0f, bottom, Color.argb(topAlpha, 0, 0, 0),
            Color.argb(bottomAlpha, 0, 0, 0), Shader.TileMode.CLAMP)
        ink.color = if (topAlpha == bottomAlpha) Color.argb(topAlpha, 0, 0, 0) else Color.BLACK
        canvas.drawPath(silhouette, ink)
        ink.shader = null
    }
}
