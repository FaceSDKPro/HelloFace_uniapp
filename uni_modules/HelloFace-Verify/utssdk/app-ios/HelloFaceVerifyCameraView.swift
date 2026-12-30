import AVFoundation
import UIKit

private typealias UI = HelloFaceVerifyPresentation

/// 仅负责原生 UI；圆框遮罩不裁剪送入 SDK 的像素，也不改变识别坐标。
final class HelloFaceVerifyCameraView: UIView {
    static let background = UI.colorBackground
    private let strings: HelloFaceVerifyStrings
    private let ink = UI.colorInk
    private let muted = UI.colorMuted
    private let blue = UI.colorBlue
    private let green = UI.colorGreen
    private let enrollment: Bool
    private let liveness: Bool
    private let hasActions: Bool
    let preview = AVCaptureVideoPreviewLayer()
    private let cutoutMask = CAShapeLayer()
    private let ring = CAShapeLayer()
    private let progressRing = CAShapeLayer()
    private let photo = UIImageView()
    // 确认按钮等子控件由整个遮罩层统一控制显隐。
    private let confirmationOverlay = UIView()
    private let confirmationCard = UIView()
    private let confirmationBody = UIScrollView()
    private let confirmationContent = UIView()
    private let dialogTitle = UILabel()
    private let dialogDetail = UILabel()
    private let closeConfirmation = UIButton(type: .system)
    private let back = UIButton(type: .system)
    private let backArrow = CAShapeLayer()
    private let heading = UILabel()
    private let title = UILabel()
    private let phase = UILabel()
    private let tips = UIStackView()
    private let retake = UIButton(type: .system)
    private let confirm = UIButton(type: .system)
    private var captured = false
    private var captureProgress = HelloFaceVerifyCaptureProgress()
    private let actionTimeoutMs: Int64
    private var actionCountdown = HelloFaceVerifyActionCountdown()
    private var actionTimer: Timer?
    private var actionPhase = ""
    var onCancel: (() -> Void)?
    var onRetake: (() -> Void)?
    var onConfirm: (() -> Void)?

    init(strings: HelloFaceVerifyStrings, enrollment: Bool, liveness: Bool = false, hasActions: Bool, actionTimeoutMs: Int64 = 3000) {
        self.strings = strings
        self.hasActions = hasActions
        self.enrollment = enrollment; self.liveness = liveness; self.actionTimeoutMs = actionTimeoutMs
        super.init(frame: .zero)
        backgroundColor = Self.background
        preview.videoGravity = .resizeAspectFill
        layer.addSublayer(preview)
        photo.contentMode = .scaleAspectFit; photo.clipsToBounds = true
        photo.backgroundColor = Self.background
        photo.accessibilityLabel = strings.photoLabel; photo.isAccessibilityElement = true
        cutoutMask.fillColor = Self.background.cgColor; cutoutMask.fillRule = .evenOdd
        ring.fillColor = UIColor.clear.cgColor; ring.strokeColor = blue.cgColor; ring.lineWidth = UI.ringWidth
        progressRing.fillColor = UIColor.clear.cgColor; progressRing.strokeColor = blue.cgColor
        progressRing.lineWidth = UI.ringWidth + 1; progressRing.lineCap = .round; progressRing.strokeEnd = 0
        [cutoutMask, ring, progressRing].forEach { layer.addSublayer($0) }
        backArrow.fillColor = UIColor.clear.cgColor; backArrow.strokeColor = ink.cgColor
        backArrow.lineWidth = UI.backIconStroke; backArrow.lineCap = .round; backArrow.lineJoin = .round
        back.layer.addSublayer(backArrow); back.accessibilityLabel = strings.backLabel
        back.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        style(heading, text: enrollment ? strings.enrollHeading : (liveness ? strings.livenessHeading : strings.verifyHeading), size: UI.fontHeading, color: ink, weight: .medium)
        heading.textAlignment = .left
        heading.numberOfLines = 1; heading.lineBreakMode = .byTruncatingTail
        style(title, text: strings.preparingTitle, size: UI.fontTitle, color: ink, weight: .medium)
        title.accessibilityTraits.insert(.updatesFrequently)
        style(phase, text: "", size: UI.fontPhase, color: blue)
        phase.backgroundColor = UI.colorPhaseFill
        phase.layer.cornerRadius = UI.pillRadius; phase.clipsToBounds = true
        tips.axis = .horizontal; tips.distribution = .fill
        tips.backgroundColor = .white; tips.layer.cornerRadius = UI.tipsRadius
        var previousTip: UILabel?
        for text in [strings.tipCenter, strings.tipLight, strings.tipClear] {
            if previousTip != nil {
                let separator = UIView(); separator.backgroundColor = UI.colorDivider
                let slot = UIView(); slot.addSubview(separator)
                separator.translatesAutoresizingMaskIntoConstraints = false
                slot.widthAnchor.constraint(equalToConstant: UI.borderWidth).isActive = true
                NSLayoutConstraint.activate([separator.centerYAnchor.constraint(equalTo: slot.centerYAnchor),
                    separator.widthAnchor.constraint(equalTo: slot.widthAnchor),
                    separator.heightAnchor.constraint(equalToConstant: UI.dividerHeight)])
                tips.addArrangedSubview(slot)
            }
            let label = UILabel(); style(label, text: text, size: UI.fontTip, color: ink)
            tips.addArrangedSubview(label)
            if let previous = previousTip { label.widthAnchor.constraint(equalTo: previous.widthAnchor).isActive = true }
            previousTip = label
        }
        style(retake, text: strings.retake, fill: .white, color: ink)
        retake.layer.borderColor = UI.colorButtonBorder.cgColor
        retake.layer.borderWidth = UI.borderWidth
        retake.addTarget(self, action: #selector(retakeTapped), for: .touchUpInside)
        style(confirm, text: strings.confirm, fill: blue, color: .white)
        confirm.addTarget(self, action: #selector(confirmTapped), for: .touchUpInside)
        [back, heading, title, phase, tips]
            .forEach { addSubview($0) }
        confirmationOverlay.backgroundColor = UIColor.black.withAlphaComponent(UI.dialogScrimAlpha)
        confirmationOverlay.accessibilityViewIsModal = true
        confirmationCard.backgroundColor = .white
        confirmationCard.layer.cornerRadius = UI.dialogRadius; confirmationCard.clipsToBounds = true
        style(dialogTitle, text: strings.confirmTitle, size: UI.fontDialogHeading, color: ink, weight: .medium)
        dialogTitle.textAlignment = .left
        style(dialogDetail, text: strings.confirmDetail, size: UI.fontDetail, color: muted)
        closeConfirmation.setTitle("×", for: .normal); closeConfirmation.setTitleColor(ink, for: .normal)
        closeConfirmation.titleLabel?.font = .systemFont(ofSize: UI.fontDialogClose)
        closeConfirmation.accessibilityLabel = strings.cancelCapture
        closeConfirmation.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        [photo, dialogDetail].forEach { confirmationContent.addSubview($0) }
        confirmationBody.addSubview(confirmationContent)
        [dialogTitle, closeConfirmation, confirmationBody, retake, confirm].forEach { confirmationCard.addSubview($0) }
        confirmationOverlay.addSubview(confirmationCard)
        addSubview(confirmationOverlay)
        showLive()
    }
    required init?(coder: NSCoder) { fatalError("Use init(enrollment:)") }

    func showLive() {
        resetCaptureProgress(); resetActionCountdown()
        captured = false; photo.image = nil; photo.isHidden = true
        confirmationOverlay.isHidden = true
        title.text = strings.liveTitle
        showPhase("")
        tips.isHidden = false
        [back, retake, confirm, closeConfirmation].forEach { $0.isEnabled = true; $0.alpha = 1 }
        confirm.setTitle(strings.confirm, for: .normal)
        ring.strokeColor = (enrollment ? UI.colorOuterRing : blue).cgColor; setNeedsLayout()
    }

    func showProgress(stage: String, action: String?, step: Int, count: Int) {
        guard !captured else { return }
        let guidance = strings.guidance(stage: stage, action: action)
        if title.text != guidance { title.text = guidance }
        let phaseText = strings.phase(stage: stage, step: step, count: count)
        showPhase(phaseText)
        updateCaptureProgress(stage: stage)
        updateActionCountdown(stage: stage, action: action, count: count, phaseText: phaseText)
        let color = (actionCountdown.deadline != nil ? UI.colorOuterRing : UI.isWarning(stage: stage) ? UI.colorAmber : (enrollment ? UI.colorOuterRing : blue)).cgColor
        if ring.strokeColor != color {
            CATransaction.begin(); CATransaction.setDisableActions(true); ring.strokeColor = color; CATransaction.commit()
        }
    }

    private func showPhase(_ text: String) {
        if phase.text != text { phase.text = text }
        phase.isHidden = text.isEmpty
    }

    func showConfirmation(image: UIImage?, mirrored: Bool) {
        resetCaptureProgress(); resetActionCountdown()
        captured = true; photo.image = image; photo.isHidden = image == nil
        ring.strokeColor = green.cgColor
        photo.transform = CGAffineTransform(scaleX: mirrored ? -1 : 1, y: 1)
        dialogTitle.text = image == nil ? strings.missingTitle : strings.confirmTitle
        dialogDetail.text = image == nil ? strings.missingDetail : strings.confirmDetail
        title.text = dialogTitle.text; showPhase(strings.confirmPhase)
        tips.isHidden = true
        [back, retake, closeConfirmation].forEach { $0.isEnabled = true; $0.alpha = 1 }
        confirm.setTitle(strings.confirm, for: .normal)
        confirm.isEnabled = image != nil
        confirm.alpha = image != nil ? 1 : UI.disabledAlpha
        confirmationOverlay.isHidden = false
        confirmationBody.setContentOffset(.zero, animated: false)
        setNeedsLayout()
        UIAccessibility.post(notification: .screenChanged, argument: dialogTitle)
    }

    func showSaving() {
        dialogTitle.text = strings.savingTitle; dialogDetail.text = strings.savingDetail
        title.text = strings.savingTitle
        confirm.setTitle(strings.savingButton, for: .normal)
        [back, retake, confirm, closeConfirmation].forEach { $0.isEnabled = false; $0.alpha = UI.disabledAlpha }
        setNeedsLayout()
    }
    func clearPhoto() { resetActionCountdown(); resetCaptureProgress(); photo.image = nil; confirmationOverlay.isHidden = true }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { resetActionCountdown(); resetCaptureProgress() }
    }
    private func updateCaptureProgress(stage: String) {
        let start = captureProgress.update(enrollment: enrollment, stage: stage)
        guard captureProgress.holding else { resetCaptureProgress(); return }
        guard start else { return }
        // 同一 HOLD_STILL 阶段只启动一次；动画走满仍等待 SDK 的真实结果。
        CATransaction.begin(); CATransaction.setDisableActions(true)
        progressRing.strokeEnd = 1
        CATransaction.commit()
        let animation = CABasicAnimation(keyPath: "strokeEnd")
        animation.fromValue = 0; animation.toValue = 1
        animation.duration = HelloFaceVerifyCaptureProgress.duration
        animation.timingFunction = CAMediaTimingFunction(name: .linear)
        progressRing.add(animation, forKey: "captureHold")
    }
    private func resetCaptureProgress() {
        captureProgress.reset()
        progressRing.removeAnimation(forKey: "captureHold")
        CATransaction.begin(); CATransaction.setDisableActions(true)
        progressRing.strokeEnd = 0
        CATransaction.commit()
    }

    private func updateActionCountdown(stage: String, action: String?, count: Int, phaseText: String) {
        let now = ProcessInfo.processInfo.systemUptime
        actionCountdown.update(enrollment: enrollment, stage: stage, action: action, count: count,
                               timeoutMs: actionTimeoutMs, now: now)
        guard actionCountdown.deadline != nil else { resetActionCountdown(); return }
        if !phaseText.isEmpty { actionPhase = phaseText }
        drawActionCountdown()
        if actionTimer == nil && actionCountdown.remaining(at: now) > 0 {
            let timer = Timer(timeInterval: 0.033, repeats: true) { [weak self] _ in
                DispatchQueue.main.async { [weak self] in self?.drawActionCountdown() }
            }
            actionTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }
    private func drawActionCountdown() {
        guard actionCountdown.deadline != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let remaining = actionCountdown.remaining(at: now)
        showPhase("\(actionPhase) · \(Int(ceil(remaining)))\(strings.countdownSuffix)")
        CATransaction.begin(); CATransaction.setDisableActions(true)
        ring.strokeColor = UI.colorOuterRing.cgColor
        progressRing.strokeEnd = CGFloat(actionCountdown.progress(at: now))
        CATransaction.commit()
        // 动画归零不触发超时或成功；等待 SDK 回调。
        if remaining <= 0 { actionTimer?.invalidate(); actionTimer = nil }
    }
    private func resetActionCountdown() {
        actionTimer?.invalidate(); actionTimer = nil
        let wasActive = actionCountdown.deadline != nil
        actionCountdown.reset()
        if wasActive {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            progressRing.strokeEnd = 0
            CATransaction.commit()
        }
    }
    deinit { actionTimer?.invalidate() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let safe = safeAreaInsets, w = bounds.width, h = bounds.height
        let left = safe.left + UI.sideInset, right = w - safe.right - UI.sideInset, width = right - left, center = (left + right) / 2
        let headerY = safe.top + UI.headerInset
        back.frame = CGRect(x: safe.left + UI.backInset, y: headerY, width: UI.backSize, height: UI.backSize)
        // 用图形的中心代替字体基线，保持返回箭头与标题的视觉中心一致。
        let arrow = UIBezierPath(), x = back.bounds.midX, y = back.bounds.midY
        arrow.move(to: CGPoint(x: x + UI.backIconWidth / 2, y: y - UI.backIconHeight / 2))
        arrow.addLine(to: CGPoint(x: x - UI.backIconWidth / 2, y: y))
        arrow.addLine(to: CGPoint(x: x + UI.backIconWidth / 2, y: y + UI.backIconHeight / 2))
        CATransaction.begin(); CATransaction.setDisableActions(true)
        backArrow.frame = back.bounds; backArrow.path = arrow.cgPath
        CATransaction.commit()
        let headingLeft = safe.left + UI.backInset + UI.backSize + UI.headingGap
        heading.frame = CGRect(x: headingLeft, y: headerY, width: max(0, right - headingLeft), height: UI.backSize)
        let headerBottom = headerY + UI.backSize
        let titleToCircle = UI.titleHeight + UI.liveRingGap
        let target = (w - safe.left - safe.right) * UI.circleRatio
        // 各模式共用圆框尺寸，动作模式从进入起保留倒计时行。
        let phaseSpace = UI.phaseHeight + UI.phaseOffset
        let footer = UI.phaseOffset + phaseSpace + UI.tipsHeight + UI.liveBottomInset
        let available = h - safe.bottom - headerBottom - titleToCircle - footer
        let titleGap = min(UI.liveTitleMaxGap, max(UI.liveMinGap, (available - target) * UI.liveTitleGapRatio))
        let titleY = headerBottom + titleGap
        title.frame = CGRect(x: left, y: titleY, width: width, height: UI.titleHeight)
        let circleTop = titleY + titleToCircle
        let diameter = max(UI.minCircle, min(target, available - titleGap))
        let circle = CGRect(x: center - diameter / 2, y: circleTop, width: diameter, height: diameter)
        let cutout = UIBezierPath(rect: bounds); cutout.append(UIBezierPath(ovalIn: circle))
        CATransaction.begin(); CATransaction.setDisableActions(true)
        // 以圆心对齐相机画面，等比填满开孔，避免全屏适配时的上下留白。
        preview.frame = circle
        cutoutMask.frame = bounds; cutoutMask.path = cutout.cgPath
        ring.frame = bounds; ring.path = UIBezierPath(ovalIn: circle).cgPath
        progressRing.frame = bounds
        progressRing.path = UIBezierPath(arcCenter: CGPoint(x: circle.midX, y: circle.midY), radius: circle.width / 2,
            startAngle: -.pi / 2, endAngle: .pi * 3 / 2, clockwise: true).cgPath
        CATransaction.commit()
        let phaseY = circle.maxY + UI.phaseOffset, phaseWidth = min(width, UI.phaseWidth)
        phase.frame = CGRect(x: center - phaseWidth / 2, y: phaseY, width: phaseWidth, height: UI.phaseHeight)
        tips.frame = CGRect(x: left, y: phaseY + (hasActions ? phaseSpace : 0), width: width, height: UI.tipsHeight)
        layoutConfirmation()
    }

    private func layoutConfirmation() {
        confirmationOverlay.frame = bounds
        let safe = safeAreaInsets, padding = UI.dialogPadding
        let width = max(0, min(UI.dialogMaxWidth, bounds.width - safe.left - safe.right - UI.dialogInset * 2))
        let contentWidth = max(1, width - padding * 2)
        let side = photo.image == nil ? 0 : min(UI.dialogPhotoSide, contentWidth)
        dialogTitle.frame = CGRect(x: padding, y: padding, width: contentWidth - UI.dialogCloseSize, height: UI.dialogHeadingHeight)
        closeConfirmation.frame = CGRect(x: width - padding - UI.dialogCloseSize, y: padding, width: UI.dialogCloseSize, height: UI.dialogHeadingHeight)
        if side > 0 {
            photo.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            photo.center = CGPoint(x: contentWidth / 2, y: side / 2)
            photo.layer.cornerRadius = UI.dialogPhotoRadius
        }
        let detailY = side > 0 ? side + UI.dialogGap : 0
        let detailHeight = max(UI.detailHeight,
            ceil(dialogDetail.sizeThatFits(CGSize(width: contentWidth, height: .greatestFiniteMagnitude)).height))
        dialogDetail.frame = CGRect(x: 0, y: detailY, width: contentWidth, height: detailHeight)
        let contentHeight = detailY + detailHeight
        let availableHeight = max(1, bounds.height - safe.top - safe.bottom - UI.dialogInset * 2)
        let fixedHeight = padding * 2 + UI.dialogHeadingHeight + UI.dialogGap * 2 + UI.buttonHeight
        let bodyHeight = min(contentHeight, max(1, availableHeight - fixedHeight))
        let height = fixedHeight + bodyHeight
        confirmationCard.frame = CGRect(x: safe.left + (bounds.width - safe.left - safe.right - width) / 2,
            y: safe.top + (bounds.height - safe.top - safe.bottom - height) / 2, width: width, height: height)
        // 固定标题和操作栏，仅滚动图片与说明，避免小屏上操作按钮被挤走。
        confirmationBody.frame = CGRect(x: padding, y: padding + UI.dialogHeadingHeight + UI.dialogGap,
            width: contentWidth, height: bodyHeight)
        confirmationContent.frame = CGRect(x: 0, y: 0, width: contentWidth, height: contentHeight)
        confirmationBody.contentSize = CGSize(width: contentWidth, height: contentHeight)
        let buttonWidth = (contentWidth - UI.buttonGap) / 2, buttonY = height - padding - UI.buttonHeight
        retake.frame = CGRect(x: padding, y: buttonY, width: buttonWidth, height: UI.buttonHeight)
        confirm.frame = CGRect(x: padding + buttonWidth + UI.buttonGap, y: buttonY, width: buttonWidth, height: UI.buttonHeight)
    }

    private func style(_ label: UILabel, text: String, size: CGFloat, color: UIColor, weight: UIFont.Weight = .regular) {
        label.text = text; label.font = UIFontMetrics.default.scaledFont(for: .systemFont(ofSize: size, weight: weight))
        label.adjustsFontForContentSizeCategory = true; label.textColor = color; label.textAlignment = .center
        label.numberOfLines = 2; label.adjustsFontSizeToFitWidth = true; label.minimumScaleFactor = 0.75
    }
    private func style(_ button: UIButton, text: String, fill: UIColor, color: UIColor) {
        button.setTitle(text, for: .normal); button.setTitleColor(color, for: .normal)
        button.backgroundColor = fill; button.layer.cornerRadius = UI.buttonRadius
        button.titleLabel?.font = .systemFont(ofSize: UI.fontButton, weight: .medium)
    }
    @objc private func cancelTapped() { onCancel?() }
    @objc private func retakeTapped() { onRetake?() }
    @objc private func confirmTapped() { onConfirm?() }
}
