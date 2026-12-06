// SPDX-License-Identifier: GPL-3.0-only
package com.spacesarmat.omp.player

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PointF
import android.graphics.Shader
import android.widget.TextView
import kotlin.math.abs
import kotlin.math.ceil

/**
 * Draw a single rounded outline around actual visual line widths, not one
 * translucent box per line. Nested low-alpha outlines feather the edge using
 * ordinary hardware Canvas drawing; no capture/blur of VLC video or shader
 * on the video surface. Only the AI TextView uses this class.
 */
internal class P4SubtitleCapsuleView(context: Context) : TextView(context) {
    private val density = resources.displayMetrics.density
    private val outline = Path()
    private val ink = Paint(Paint.ANTI_ALIAS_FLAG)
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
            drawContour(canvas, lefts, rights, tops, 18f, 7f, 98, 112)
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
        val points = ArrayList<PointF>()
        fun point(x: Float, y: Float) {
            val p = points.lastOrNull()
            if (p == null || p.x != x || p.y != y) points.add(PointF(x, y))
        }
        val last = lefts.lastIndex
        point(lefts[0] - px, top)
        point(rights[0] + px, top)
        // Horizontal joins at visual-line boundaries; the same contour
        // contracts around a shorter line and expands around a longer one.
        for (i in 0 until last) {
            point(rights[i] + px, tops[i + 1])
            point(rights[i + 1] + px, tops[i + 1])
        }
        point(rights[last] + px, bottom)
        point(lefts[last] - px, bottom)
        for (i in last downTo 1) {
            point(lefts[i] - px, tops[i])
            point(lefts[i - 1] - px, tops[i])
        }
        // Round both convex corners and concave shoulders with bounded
        // quadratic curves. Half-edge bounds prevent crossings on tiny steps.
        outline.rewind()
        fun toward(a: PointF, b: PointF, distance: Float): PointF {
            val length = abs(b.x - a.x) + abs(b.y - a.y)
            return if (length == 0f) a else PointF(
                a.x + (b.x - a.x) * distance / length,
                a.y + (b.y - a.y) * distance / length)
        }
        for (i in points.indices) {
            val p = points[i]
            val prev = points[(i + points.size - 1) % points.size]
            val next = points[(i + 1) % points.size]
            val radius = minOf(16f * density,
                (abs(p.x - prev.x) + abs(p.y - prev.y)) / 2f,
                (abs(next.x - p.x) + abs(next.y - p.y)) / 2f)
            val a = toward(p, prev, radius)
            val b = toward(p, next, radius)
            if (i == 0) outline.moveTo(a.x, a.y) else outline.lineTo(a.x, a.y)
            outline.quadTo(p.x, p.y, b.x, b.y)
        }
        outline.close()
        ink.shader = if (topAlpha == bottomAlpha) null else LinearGradient(
            0f, top, 0f, bottom, Color.argb(topAlpha, 0, 0, 0),
            Color.argb(bottomAlpha, 0, 0, 0), Shader.TileMode.CLAMP)
        ink.color = if (topAlpha == bottomAlpha) Color.argb(topAlpha, 0, 0, 0) else Color.BLACK
        canvas.drawPath(outline, ink)
        ink.shader = null
    }
}
