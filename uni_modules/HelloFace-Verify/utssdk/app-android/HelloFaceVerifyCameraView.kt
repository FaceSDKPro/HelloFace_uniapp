package uts.sdk.modules.HelloFaceVerify

import uts.sdk.modules.HelloFaceVerify.HelloFaceVerifyPresentation as UI
import android.app.Dialog
import android.animation.ValueAnimator
import android.content.Context
import android.os.SystemClock
import kotlin.math.ceil
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Outline
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.ViewOutlineProvider
import android.view.ViewGroup
import android.view.Window
import android.view.WindowManager
import android.view.animation.LinearInterpolator
import android.widget.Button
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.camera.view.PreviewView
import kotlin.math.min
import kotlin.math.roundToInt

/** 安全区域内从上往下排。短屏先收紧间距，只有空间仍不足时才缩小圆框。 */
internal class HelloFaceVerifyCameraLayout(width: Int, height: Int, density: Float, hasActions: Boolean) {
    val titleTop: Int
    val circleTop: Int
    val diameter: Int
    val phaseTop: Int
    val tipsTop: Int

    init {
        fun dp(value: Int) = (value * density).roundToInt()
        val headerBottom = dp(UI.headerInset) + dp(UI.backSize)
        val titleToCircle = dp(UI.titleHeight) + dp(UI.liveRingGap)
        val target = (width * UI.circleRatio).roundToInt()
        // 各模式共用圆框尺寸，动作模式从进入起保留倒计时行。
        val phaseSpace = dp(UI.phaseHeight) + dp(UI.phaseOffset)
        val footer = dp(UI.phaseOffset) + phaseSpace + dp(UI.tipsHeight) + dp(UI.liveBottomInset)
        val available = height - headerBottom - titleToCircle - footer
        // 多余空间主要留在底部，标题上方的间距设上限。
        val titleGap = ((available - target) * UI.liveTitleGapRatio).roundToInt()
            .coerceIn(dp(UI.liveMinGap), dp(UI.liveTitleMaxGap))
        titleTop = headerBottom + titleGap
        circleTop = titleTop + titleToCircle
        diameter = min(target, available - titleGap).coerceAtLeast(dp(UI.minCircle))
        phaseTop = circleTop + diameter + dp(UI.phaseOffset)
        tipsTop = if (hasActions) phaseTop + phaseSpace else phaseTop
    }
}

/** Presentation only: the circular opening never crops frames submitted to the SDK. */
internal class HelloFaceVerifyCameraView(context: Context, private val strings: HelloFaceVerifyStrings, private val enrollment: Boolean,
    private val onCancel: () -> Unit, private val onRetake: () -> Unit, private val onConfirm: () -> Unit,
    private val liveness: Boolean = false, private val hasActions: Boolean, private val actionTimeoutMs: Long = 3000) : FrameLayout(context) {
    val preview = PreviewView(context).apply {
        implementationMode = PreviewView.ImplementationMode.COMPATIBLE
        scaleType = PreviewView.ScaleType.FILL_CENTER
        setBackgroundColor(BACKGROUND)
    }
    private val mask = CameraMask(context)
    // 确认内容只挂载在 Dialog 内，可见性由弹窗控制。
    private val photo = ImageView(context).apply {
        scaleType = ImageView.ScaleType.FIT_CENTER
        setBackgroundColor(BACKGROUND)
        contentDescription = strings.photoLabel
        clipToOutline = true
        outlineProvider = object : ViewOutlineProvider() {
            override fun getOutline(view: View, outline: Outline) {
                outline.setRoundRect(0, 0, view.width, view.height, dp(UI.dialogPhotoRadius).toFloat())
            }
        }
    }
    private val back = BackButton(context).apply {
        contentDescription = strings.backLabel; setOnClickListener { onCancel() }
    }
    private val heading = label(if (enrollment) strings.enrollHeading else if (liveness) strings.livenessHeading else strings.verifyHeading, UI.fontHeading, INK, true).apply {
        gravity = Gravity.START or Gravity.CENTER_VERTICAL
        maxLines = 1; ellipsize = TextUtils.TruncateAt.END
    }
    private val title = label(strings.preparingTitle, UI.fontTitle, INK, true).apply {
        accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
    }
    private val phase = label("", UI.fontPhase, BLUE).apply {
        background = rounded(UI.colorPhaseFill, UI.pillRadius.toFloat())
    }
    private val tips = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER
        background = rounded(Color.WHITE, UI.tipsRadius.toFloat())
        listOf(strings.tipCenter, strings.tipLight, strings.tipClear).forEachIndexed { index, text ->
            if (index > 0) addView(View(context).apply { setBackgroundColor(UI.colorDivider) },
                LinearLayout.LayoutParams(dp(UI.borderWidth), dp(UI.dividerHeight)))
            addView(label(text, UI.fontTip, INK), LinearLayout.LayoutParams(0, -1, 1f))
        }
    }
    private val retake = button(strings.retake, Color.WHITE, INK).apply {
        background = rounded(Color.WHITE, UI.buttonRadius.toFloat(), UI.colorButtonBorder); setOnClickListener { onRetake() }
    }
    private val confirm = button(strings.confirm, BLUE, Color.WHITE).apply { setOnClickListener { onConfirm() } }
    private var safeLeft = 0
    private var safeTop = 0
    private var safeRight = 0
    private var safeBottom = 0
    private var captured = false
    private var saving = false
    private var confirmationDialog: Dialog? = null
    private val dialogTitle = label(strings.confirmTitle, UI.fontDialogHeading, INK, true).apply {
        gravity = Gravity.START or Gravity.CENTER_VERTICAL
    }
    private val dialogDetail = label(strings.confirmDetail, UI.fontDetail, MUTED)
    private val closeConfirmation = button("×", Color.TRANSPARENT, INK).apply {
        textSize = UI.fontDialogClose
        contentDescription = strings.cancelCapture; setOnClickListener { onCancel() }
    }

    private var actionDeadline = -1L
    private var actionDuration = 0L
    private var actionPhase = ""
    private val actionTick = object : Runnable {
        override fun run() {
            if (actionDeadline < 0) return
            val remaining = (actionDeadline - SystemClock.elapsedRealtime()).coerceAtLeast(0)
            mask.countdown = remaining.toFloat() / actionDuration
            showPhase("$actionPhase · ${ceil(remaining / 1000.0).toInt()}${strings.countdownSuffix}")
            if (remaining > 0) postOnAnimation(this)
            // 倒计时结束只停止绘制，结果、超时和资源释放仍由 SDK 决定。
        }
    }

    init {
        setBackgroundColor(BACKGROUND)
        addView(preview); addView(mask)
        listOf(back, heading, title, phase, tips)
            .forEach { addView(it) }
        showLive()
    }

    fun setSafeInsets(left: Int, top: Int, right: Int, bottom: Int) {
        if (safeLeft == left && safeTop == top && safeRight == right && safeBottom == bottom) return
        safeLeft = left; safeTop = top; safeRight = right; safeBottom = bottom; requestLayout()
    }

    private fun updateActionCountdown(stage: String, action: String?, count: Int, phaseText: String) {
        val active = !enrollment && count > 0 && (stage == "PERFORM_ACTION" || action != null) &&
            stage !in listOf("FACE_FORWARD", "FACE_NOT_FRONTAL", "HOLD_STILL", "FACE_UNSTABLE")
        if (!active) { resetActionCountdown(); return }
        if (phaseText.isNotEmpty()) actionPhase = phaseText
        // 与原生 Demo 一致：整个动作序列共享总时限，换动作及短暂丢脸不重置。
        if (actionDeadline < 0 && stage == "PERFORM_ACTION") {
            actionDuration = actionTimeoutMs * count
            actionDeadline = SystemClock.elapsedRealtime() + actionDuration
        }
        if (actionDeadline >= 0) { removeCallbacks(actionTick); actionTick.run() }
    }
    private fun resetActionCountdown() {
        removeCallbacks(actionTick); actionDeadline = -1L; actionDuration = 0; mask.countdown = null
    }
    override fun onDetachedFromWindow() { resetActionCountdown(); super.onDetachedFromWindow() }

    fun showLive() {
        dismissConfirmation()
        mask.resetProgress()
        resetActionCountdown()
        saving = false
        captured = false; photo.setImageDrawable(null)
        title.text = strings.liveTitle
        showPhase("")
        tips.visibility = VISIBLE
        back.isEnabled = true; retake.isEnabled = true; confirm.isEnabled = true
        back.alpha = 1f; retake.alpha = 1f; confirm.alpha = 1f
        confirm.text = strings.confirm; mask.tint = if (enrollment) UI.colorOuterRing else BLUE; requestLayout()
    }

    fun showProgress(stage: String, action: String?, step: Int, count: Int) {
        if (captured) return
        val instruction = strings.guidance(stage, action)
        if (title.text != instruction) title.text = instruction
        val phaseText = strings.phase(stage, step, count)
        showPhase(phaseText)
        mask.updateProgress(enrollment && stage == "HOLD_STILL")
        updateActionCountdown(stage, action, count, phaseText)
        mask.tint = if (UI.isWarning(stage)) AMBER else if (enrollment) UI.colorOuterRing else BLUE
    }

    private fun showPhase(text: String) {
        if (phase.text != text) phase.text = text
        phase.visibility = if (text.isEmpty()) INVISIBLE else VISIBLE
    }

    fun showConfirmation(bitmap: Bitmap?, mirrored: Boolean) {
        dismissConfirmation()
        mask.resetProgress()
        resetActionCountdown()
        saving = false
        captured = true; photo.setImageBitmap(bitmap); photo.scaleX = if (mirrored) -1f else 1f
        mask.tint = GREEN
        dialogTitle.text = if (bitmap == null) strings.missingTitle else strings.confirmTitle
        dialogDetail.text = if (bitmap == null) strings.missingDetail else strings.confirmDetail
        title.text = dialogTitle.text; showPhase(strings.confirmPhase)
        tips.visibility = GONE
        confirm.text = strings.confirm; retake.isEnabled = true; retake.alpha = 1f
        confirm.isEnabled = bitmap != null
        confirm.alpha = if (bitmap != null) 1f else UI.disabledAlpha
        val column = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(UI.dialogPadding), dp(UI.dialogPadding), dp(UI.dialogPadding), dp(UI.dialogPadding))
        }
        val header = FrameLayout(context).apply {
            addView(dialogTitle, FrameLayout.LayoutParams(-1, -1).apply { rightMargin = dp(UI.dialogCloseSize) })
            addView(closeConfirmation, FrameLayout.LayoutParams(dp(UI.dialogCloseSize), -1, Gravity.END))
        }
        column.addView(header, LinearLayout.LayoutParams(-1, dp(UI.dialogHeadingHeight)))
        val dialogWidth = min(dp(UI.dialogMaxWidth), width.takeIf { it > 0 }
            ?.minus(safeLeft + safeRight + dp(UI.dialogInset * 2))
            ?: (resources.displayMetrics.widthPixels - dp(UI.dialogInset * 2))).coerceAtLeast(1)
        val body = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER_HORIZONTAL }
        val photoSide = min(dp(UI.dialogPhotoSide), (dialogWidth - dp(UI.dialogPadding * 2)).coerceAtLeast(1))
        if (bitmap != null) body.addView(photo, LinearLayout.LayoutParams(photoSide, photoSide))
        body.addView(dialogDetail, LinearLayout.LayoutParams(-1, dp(UI.detailHeight)).apply {
            if (bitmap != null) topMargin = dp(UI.dialogGap)
        })
        val bodyHeight = dp(UI.detailHeight) + (if (bitmap == null) 0 else photoSide + dp(UI.dialogGap))
        val available = (height.takeIf { it > 0 } ?: resources.displayMetrics.heightPixels) - safeTop - safeBottom -
            dp(UI.dialogInset * 2 + UI.dialogPadding * 2 + UI.dialogHeadingHeight + UI.dialogGap * 2 + UI.buttonHeight)
        // 只滚动图片和说明，窄屏上关闭、重拍、确认始终可见。
        column.addView(ScrollView(context).apply { isFillViewport = false; addView(body) },
            LinearLayout.LayoutParams(-1, min(bodyHeight, available.coerceAtLeast(1))).apply { topMargin = dp(UI.dialogGap) })
        val buttons = LinearLayout(context).apply {
            addView(retake, LinearLayout.LayoutParams(0, dp(UI.buttonHeight), 1f).apply { rightMargin = dp(UI.buttonGap) })
            addView(confirm, LinearLayout.LayoutParams(0, dp(UI.buttonHeight), 1f))
        }
        column.addView(buttons, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(UI.dialogGap) })
        column.background = rounded(Color.WHITE, UI.dialogRadius.toFloat()); column.clipToOutline = true
        val dialog = Dialog(context)
        confirmationDialog = dialog
        dialog.requestWindowFeature(Window.FEATURE_NO_TITLE)
        dialog.setContentView(column)
        dialog.setCanceledOnTouchOutside(false)
        dialog.setOnCancelListener { if (!saving) onCancel() }
        dialog.show()
        dialog.window?.apply {
            setBackgroundDrawableResource(android.R.color.transparent)
            setLayout(dialogWidth, -2)
            addFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
            setDimAmount(UI.dialogScrimAlpha)
            addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            attributes = attributes.apply { screenBrightness = WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_FULL }
        }
    }

    fun showSaving() {
        saving = true; confirmationDialog?.setCancelable(false)
        dialogTitle.text = strings.savingTitle; dialogDetail.text = strings.savingDetail
        title.text = strings.savingTitle
        confirm.text = strings.savingButton; confirm.isEnabled = false; retake.isEnabled = false; back.isEnabled = false
        closeConfirmation.isEnabled = false
        listOf(back, retake, confirm, closeConfirmation).forEach { it.alpha = UI.disabledAlpha }
    }

    fun clearPhoto() { resetActionCountdown(); mask.resetProgress(); dismissConfirmation(); photo.setImageDrawable(null) }
    private fun dismissConfirmation() {
        confirmationDialog?.setOnCancelListener(null)
        confirmationDialog?.dismiss(); confirmationDialog = null
        listOf(photo, retake, confirm, dialogTitle, dialogDetail, closeConfirmation).forEach {
            (it.parent as? ViewGroup)?.removeView(it)
        }
        closeConfirmation.isEnabled = true; closeConfirmation.alpha = 1f
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        val w = right - left; val h = bottom - top
        mask.layout(0, 0, w, h)
        val contentLeft = safeLeft + dp(UI.sideInset); val contentRight = w - safeRight - dp(UI.sideInset)
        val width = contentRight - contentLeft; val center = (contentLeft + contentRight) / 2
        val headerY = safeTop + dp(UI.headerInset)
        place(back, safeLeft + dp(UI.backInset), headerY, dp(UI.backSize), dp(UI.backSize))
        val headingLeft = safeLeft + dp(UI.backInset + UI.backSize + UI.headingGap)
        place(heading, headingLeft, headerY, (contentRight - headingLeft).coerceAtLeast(0), dp(UI.backSize))
        val layout = HelloFaceVerifyCameraLayout(w - safeLeft - safeRight, h - safeTop - safeBottom, resources.displayMetrics.density, hasActions)
        place(title, contentLeft, safeTop + layout.titleTop, width, dp(UI.titleHeight))
        // 预览与开孔共用边界。移动圆框时画面中心随之移动，不裁剪分析帧。
        place(preview, center - layout.diameter / 2, safeTop + layout.circleTop, layout.diameter, layout.diameter)
        mask.setCircle(RectF(preview.left.toFloat(), preview.top.toFloat(), preview.right.toFloat(), preview.bottom.toFloat()))
        val phaseWidth = min(width, dp(UI.phaseWidth))
        place(phase, center - phaseWidth / 2, safeTop + layout.phaseTop, phaseWidth, dp(UI.phaseHeight))
        place(tips, contentLeft, safeTop + layout.tipsTop, width, dp(UI.tipsHeight))
    }

    private fun place(view: View, x: Int, y: Int, w: Int, h: Int) {
        view.measure(MeasureSpec.makeMeasureSpec(w, MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(h, MeasureSpec.EXACTLY))
        view.layout(x, y, x + w, y + h)
    }
    private fun label(value: String, size: Float, color: Int, bold: Boolean = false) = TextView(context).apply {
        text = value; textSize = size; setTextColor(color); gravity = Gravity.CENTER; maxLines = 2
        if (bold) typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        includeFontPadding = false
    }
    private fun button(value: String, fill: Int, color: Int) = Button(context).apply {
        text = value; textSize = UI.fontButton; isAllCaps = false; setTextColor(color)
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        background = rounded(fill, UI.buttonRadius.toFloat()); setPadding(0, 0, 0, 0); minimumWidth = 0; minimumHeight = 0
        stateListAnimator = null
    }
    private fun rounded(fill: Int, radius: Float, stroke: Int? = null) = GradientDrawable().apply {
        setColor(fill); cornerRadius = dp(radius).toFloat(); if (stroke != null) setStroke(dp(UI.borderWidth), stroke)
    }
    private fun dp(value: Int) = dp(value.toFloat())
    private fun dp(value: Float) = (value * resources.displayMetrics.density + .5f).toInt()

    /** 箭头按几何中心绘制，避免不同系统字体的 ‹ 字形基线造成视觉偏移。 */
    private class BackButton(context: Context) : Button(context) {
        private val arrow = Path()
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = INK; style = Paint.Style.STROKE
            strokeCap = Paint.Cap.ROUND; strokeJoin = Paint.Join.ROUND
        }
        init {
            text = ""; setBackgroundColor(Color.TRANSPARENT); setPadding(0, 0, 0, 0)
            minimumWidth = 0; minimumHeight = 0; stateListAnimator = null
        }
        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            val density = resources.displayMetrics.density
            val x = width / 2f; val y = height / 2f
            val halfWidth = UI.backIconWidth * density / 2f; val halfHeight = UI.backIconHeight * density / 2f
            arrow.reset(); arrow.moveTo(x + halfWidth, y - halfHeight)
            arrow.lineTo(x - halfWidth, y); arrow.lineTo(x + halfWidth, y + halfHeight)
            paint.strokeWidth = UI.backIconStroke * density
            canvas.drawPath(arrow, paint)
        }
    }

    private class CameraMask(context: Context) : View(context) {
        private val hole = RectF()
        private val path = Path()
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        private var holding = false
        private var progress = 0f
        private var animator: ValueAnimator? = null
        fun updateProgress(stable: Boolean) {
            if (!stable) { resetProgress(); return }
            if (holding) return
            holding = true
            // 动画只提示稳定等待；走满后仍须等待 SDK 的真实采集结果。
            animator = ValueAnimator.ofFloat(0f, 1f).apply {
                duration = 700; interpolator = LinearInterpolator()
                addUpdateListener { progress = it.animatedValue as Float; invalidate() }
                start()
            }
        }
        fun resetProgress() { animator?.cancel(); animator = null; holding = false; progress = 0f; invalidate() }
        override fun onDetachedFromWindow() { resetProgress(); super.onDetachedFromWindow() }
        var countdown: Float? = null
            set(value) { field = value; invalidate() }
        var tint = BLUE
            set(value) { if (field != value) { field = value; invalidate() } }
        fun setCircle(value: RectF) { if (hole != value) { hole.set(value); invalidate() } }
        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            path.reset(); path.fillType = Path.FillType.EVEN_ODD
            path.addRect(0f, 0f, width.toFloat(), height.toFloat(), Path.Direction.CW)
            path.addOval(hole, Path.Direction.CW)
            paint.style = Paint.Style.FILL; paint.color = BACKGROUND; canvas.drawPath(path, paint)
            paint.style = Paint.Style.STROKE; paint.strokeWidth = resources.displayMetrics.density * UI.ringWidth
            paint.color = if (countdown != null) UI.colorOuterRing else tint; canvas.drawOval(hole, paint)
            val arc = countdown ?: progress
            if (arc > 0) {
                paint.color = BLUE; paint.strokeWidth = resources.displayMetrics.density * (UI.ringWidth + 1)
                paint.strokeCap = Paint.Cap.ROUND
                canvas.drawArc(hole, -90f, 360f * arc, false, paint)
                paint.strokeCap = Paint.Cap.BUTT
            }
        }
    }

    companion object {
        const val BACKGROUND = UI.colorBackground
        private const val INK = UI.colorInk
        private const val MUTED = UI.colorMuted
        private const val BLUE = UI.colorBlue
        private const val GREEN = UI.colorGreen
        private const val AMBER = UI.colorAmber
    }
}
