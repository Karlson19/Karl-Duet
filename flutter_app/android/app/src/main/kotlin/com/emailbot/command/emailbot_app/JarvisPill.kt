package com.emailbot.command.emailbot_app

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.animation.PathInterpolator
import android.widget.LinearLayout
import android.widget.TextView
import kotlin.math.PI
import kotlin.math.sin

/** The small Jarvis bar shown over other apps: what it hears and what it just did. Never takes touches. */
class JarvisPill(private val service: JarvisHands) {
    private val main = Handler(Looper.getMainLooper())
    private val windows = service.getSystemService(Context.WINDOW_SERVICE) as WindowManager
    private var root: LinearLayout? = null
    private lateinit var label: TextView
    private lateinit var orb: Orb
    private val autoHide = Runnable { hide() }
    private val easeOut = PathInterpolator(0.23f, 1f, 0.32f, 1f)

    private fun dp(v: Int) = (v * service.resources.displayMetrics.density).toInt()

    fun show(text: String, listening: Boolean) = main.post {
        val view = root ?: create()
        label.text = text
        orb.listening = listening
        view.contentDescription = text
        main.removeCallbacks(autoHide)
        main.postDelayed(autoHide, if (listening) 12_000L else 3_500L)
    }

    private fun create(): LinearLayout {
        orb = Orb(service)
        label = TextView(service).apply {
            setTextColor(0xFFF4F4F6.toInt())
            textSize = 15f
            maxLines = 2
            ellipsize = TextUtils.TruncateAt.START // the newest words matter most while speaking
            maxWidth = dp(260)
        }
        val view = LinearLayout(service).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(12), dp(10), dp(18), dp(10))
            background = GradientDrawable().apply {
                cornerRadius = dp(26).toFloat()
                setColor(0xF2111114.toInt())
                setStroke(dp(1), 0xFF23232A.toInt())
            }
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
            addView(orb, LinearLayout.LayoutParams(dp(30), dp(30)).apply { marginEnd = dp(12) })
            addView(label)
        }
        windows.addView(view, WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT, WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL // the keyboard owns the bottom while dictating
            y = dp(12)
            title = "Jarvis"
        })
        if (ValueAnimator.areAnimatorsEnabled()) {
            view.alpha = 0f
            view.translationY = -dp(10).toFloat()
            view.animate().alpha(1f).translationY(0f).setDuration(200).setInterpolator(easeOut).start()
        }
        root = view
        return view
    }

    fun hide() {
        main.post {
            main.removeCallbacks(autoHide)
            val view = root ?: return@post
            root = null
            val remove = Runnable { try { windows.removeView(view) } catch (_: Exception) {} }
            if (ValueAnimator.areAnimatorsEnabled()) {
                view.animate().alpha(0f).setDuration(140).withEndAction(remove).start()
            } else {
                remove.run()
            }
        }
    }

    /** The two voices of the duet: yours (blue) swells with the mic, Jarvis's (terracotta) answers. */
    private class Orb(ctx: Context) : View(ctx) {
        var listening = true
            set(value) { field = value; invalidate() }
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        private var level = 0f

        override fun onDraw(canvas: Canvas) {
            val r = width / 2f
            val live = ValueAnimator.areAnimatorsEnabled()
            level += ((JarvisCore.existing?.ear?.level?.toFloat() ?: 0f) - level) * 0.35f
            val breath = if (live) sin(drawingTime / 1400.0 * 2 * PI).toFloat() * 0.04f else 0f
            val you = if (listening) 0.52f + level * 0.3f + breath else 0.42f
            val jarvis = if (listening) 0.42f else 0.58f + breath
            paint.color = 0xE660A5FA.toInt()
            canvas.drawCircle(r * 0.78f, r, r * you, paint)
            paint.color = 0xE6E07352.toInt()
            canvas.drawCircle(r * 1.22f, r, r * jarvis, paint)
            if (live) postInvalidateOnAnimation()
        }
    }
}
