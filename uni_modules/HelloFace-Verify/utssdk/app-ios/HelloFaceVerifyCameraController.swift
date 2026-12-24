import UIKit
import AVFoundation
import HiFace

final class HelloFaceVerifyCameraController: UIViewController {
    private let method: String
    private let params: [String: Any]
    private let reference: String?
    private let onProgress: ([String: Any]) -> Void
    private let completion: (String) -> Void
    private let strings: HelloFaceVerifyStrings
    private var speech: HelloFaceVerifySpeech?
    private var pipeline: HelloFaceVerifyCameraPipeline?
    private var preview: AVCaptureVideoPreviewLayer?
    private var request: FaceRequest?
    private lazy var screen = HelloFaceVerifyCameraView(strings: strings, enrollment: method == "enrollFace", liveness: method == "detectLiveness",
        actionTimeoutMs: (params["actionTimeoutMs"] as? NSNumber)?.int64Value ?? 3000)
    private var captured: FaceFlowResult?
    private var lifecycle = HelloFaceVerifyCameraLifecycle()
    private var ended: Bool { lifecycle.ended }
    private var saving = false
    var committing: Bool { saving }
    private var previousIdleTimer: Bool?
    private var backgroundObserver: NSObjectProtocol?
    private var brightnessObservers: [NSObjectProtocol] = []
    private var brightnessScreen: UIScreen?
    private var previousBrightness: CGFloat?
    private var brightnessApplied = false
    private var cameraVisible = false
    private var isFront: Bool { (params["camera"] as? String ?? "front") == "front" }

    init(method: String, params: [String: Any], reference: String?,
         progress: @escaping ([String: Any]) -> Void, completion: @escaping (String) -> Void) {
        self.method = method; self.params = params; self.reference = reference
        self.onProgress = progress; self.completion = completion
        let strings = HelloFaceVerifyStrings(Locale.preferredLanguages.first ?? "")
        self.strings = strings
        HelloFaceVerifySpeech.stopFinishingPrompt()
        self.speech = method == "enrollFace" ? nil : HelloFaceVerifySpeech(voiceLocale: strings.voiceLocale)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("Use the designated initializer") }

    override func loadView() { view = screen }
    override func viewDidLoad() {
        super.viewDidLoad()
        screen.onCancel = { [weak self] in self?.cancel() }
        screen.onRetake = { [weak self] in self?.retake() }
        screen.onConfirm = { [weak self] in self?.confirm() }
        backgroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
            object: nil, queue: .main) { [weak self] _ in
                guard let self = self else { return }
                DispatchQueue.main.async { self.cancel() }
            }
        // 显式桥接到主 actor，同时兼容 iOS 15；不能用仅 iOS 17+ 的 assumeIsolated。
        brightnessObservers = [
            NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification,
                object: nil, queue: .main) { [weak self] _ in
                    guard let self = self else { return }
                    DispatchQueue.main.async {
                        self.speech?.setActive(false)
                        self.restoreBrightness()
                    }
                },
            NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                object: nil, queue: .main) { [weak self] _ in
                    guard let self = self else { return }
                    DispatchQueue.main.async {
                        self.resumeSpeechIfVisible()
                        self.maximizeBrightness()
                    }
                }
        ]
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: begin()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self = self, !self.ended else { return }
                    if granted { self.begin() } else { self.fail("PERMISSION_DENIED", "Camera permission denied") }
                }
            }
        default: fail("PERMISSION_DENIED", "Camera permission denied")
        }
    }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }
    override var preferredStatusBarStyle: UIStatusBarStyle { .darkContent }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        cameraVisible = true
        resumeSpeechIfVisible()
        maximizeBrightness()
        if !ended && previousIdleTimer == nil {
            previousIdleTimer = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        restoreBrightness()
        restoreIdleTimer()
        if !ended { cancel() }
    }
    override func viewWillDisappear(_ animated: Bool) {
        cameraVisible = false
        speech?.setActive(false)
        restoreBrightness()
        super.viewWillDisappear(animated)
    }
    private func resumeSpeechIfVisible() {
        if !ended && cameraVisible && UIApplication.shared.applicationState == .active { speech?.setActive(true) }
    }
    private func maximizeBrightness() {
        guard !ended, viewIfLoaded?.window != nil, UIApplication.shared.applicationState == .active,
              let display = view.window?.windowScene?.screen else { return }
        // iOS 亮度作用于屏幕，必须记录一次原值，并在失去前台时及时归还。
        if previousBrightness == nil { previousBrightness = display.brightness; brightnessScreen = display }
        brightnessScreen?.brightness = 1
        brightnessApplied = true
    }
    private func restoreBrightness() {
        guard brightnessApplied, let previous = previousBrightness else { return }
        brightnessScreen?.brightness = previous
        brightnessApplied = false
    }

    private func begin() {
        guard !ended, pipeline == nil else { return }
        // 授权后才创建 SDK；拒绝授权/提前取消时不为收尾初始化整套相机管线。
        let pipeline = HelloFaceVerifyCameraPipeline(front: isFront) { [weak self] code, message in self?.fail(code, message) }
        self.pipeline = pipeline
        do {
            try startRequest()
            let layer = AVCaptureVideoPreviewLayer(session: pipeline.session)
            layer.videoGravity = .resizeAspect; layer.frame = view.bounds
            layer.backgroundColor = HelloFaceVerifyCameraView.background.cgColor
            view.layer.insertSublayer(layer, at: 0); preview = layer
            pipeline.start { [weak self] in
                guard let self = self, !self.ended, let connection = self.preview?.connection else { return }
                if !HelloFaceVerifyCameraOrientation.configure(connection, mirrored: self.isFront) {
                    self.fail("CAMERA_ERROR", "Portrait camera preview is unavailable")
                }
            }
        } catch { fail("INVALID_ARGUMENT", error.localizedDescription) }
    }

    private func startRequest() throws {
        guard let pipeline = pipeline else { throw HelloFaceVerifyBridgeError.failure("CAMERA_ERROR", "Camera is not initialized") }
        guard let attempt = lifecycle.beginAttempt() else { return }
        let callbacks = FaceFlowCallbacks(onProgress: { [weak self] progress in
            guard let self = self, self.lifecycle.accepts(attempt) else { return }; self.progress(progress)
        }, onResult: { [weak self] result in
            guard let self = self, self.lifecycle.accepts(attempt) else { return }; self.result(result)
        }, onError: { [weak self] error in
            guard let self = self, self.lifecycle.accepts(attempt) else { return }
            self.fail(HelloFaceVerifySDKError.code(error.code), error.message)
        })
        if method == "enrollFace" {
            request = pipeline.sdk.startCameraCapture(config: .enrollment(), callbacks: callbacks)
        } else {
            let actions = try (params["actions"] as? [String] ?? []).map { action -> HiFace.FaceAction in
                switch action {
                case "blink": return .blink
                case "openMouth": return .openMouth
                case "shakeHead": return .shakeHead
                case "nodHead": return .nodHead
                default: throw HelloFaceVerifyBridgeError.failure("INVALID_ARGUMENT", "Unknown action")
                }
            }
            let rgbLivenessThreshold = (params["rgbLivenessThreshold"] as? NSNumber)?.floatValue ?? 0.88
            if method == "detectLiveness" {
                let configuration = try FaceLivenessConfiguration(actions: actions,
                    actionTimeoutMilliseconds: (params["actionTimeoutMs"] as? NSNumber)?.int64Value ?? 3000,
                    faceAcquisitionTimeoutMilliseconds: (params["faceTimeoutMs"] as? NSNumber)?.int64Value ?? 15000,
                    rgbLivenessThreshold: rgbLivenessThreshold)
                request = pipeline.sdk.startCameraLiveness(configuration: configuration, callbacks: callbacks)
            } else {
                let configuration = try FaceVerificationConfiguration(referenceFeature: reference ?? "",
                    threshold: (params["threshold"] as? NSNumber)?.floatValue ?? 0.80,
                    requiresSilentLiveness: params["silentLiveness"] as? Bool ?? true, actions: actions,
                    actionTimeoutMilliseconds: (params["actionTimeoutMs"] as? NSNumber)?.int64Value ?? 3000,
                    faceAcquisitionTimeoutMilliseconds: (params["faceTimeoutMs"] as? NSNumber)?.int64Value ?? 15000,
                    rgbLivenessThreshold: rgbLivenessThreshold)
                request = pipeline.sdk.startCameraVerification(configuration: configuration, callbacks: callbacks)
            }
        }
    }

    private func progress(_ value: FaceFlowProgress) {
        guard !ended, captured == nil else { return }
        let action = value.action.map { Self.actionName($0) }
        let stage = Self.stageName(value.stage)
        screen.showProgress(stage: stage, action: action, step: Int(value.stepNumber), count: Int(value.stepCount))
        speech?.update(strings.speechGuidance(stage: stage, action: action),
                       actionStep: stage == "PERFORM_ACTION" ? Int(value.stepNumber) : 0)
        onProgress(["stage": stage, "action": action as Any? ?? NSNull(),
                    "stepNumber": value.stepNumber, "stepCount": value.stepCount])
    }
    private func result(_ value: FaceFlowResult) {
        guard !ended, captured == nil else { return }
        if method == "enrollFace", value.passed, value.feature != nil {
            captured = value
            pipeline?.pause()
            var photo: UIImage?
            if let image = value.alignedFace?.makeCGImage() {
                photo = UIImage(cgImage: image)
            }
            screen.showConfirmation(image: photo, mirrored: isFront)
        } else {
            var data = Self.data(value, includeFrame: method != "enrollFace")
            if method != "enrollFace" { data.removeValue(forKey: "feature") }
            if method == "detectLiveness" { data.removeValue(forKey: "similarity") }
            finish(HelloFaceVerifyOperation.envelope("result", "OK", "", data), keepSpeech: method != "enrollFace")
        }
    }
    private func retake() {
        guard !ended, !saving, captured != nil else { return }
        guard let pipeline = pipeline, let attempt = lifecycle.beginAttempt() else { return }
        request?.cancel(); request = nil; captured = nil
        screen.showLive()
        pipeline.pause { [weak self] in
            guard let self = self, self.lifecycle.accepts(attempt) else { return }
            do { try self.startRequest(); self.pipeline?.resume() }
            catch { self.fail("INVALID_ARGUMENT", error.localizedDescription) }
        }
    }
    @objc private func confirm() {
        guard !ended, !saving, let value = captured, let feature = value.feature, let faceID = params["faceID"] as? String else { return }
        // 开始写入后不再接受取消，避免已保存基准却向业务返回“已取消”。
        saving = true; screen.showSaving()
        do {
            try ReferenceStore.save(faceID, feature)
            finish(HelloFaceVerifyOperation.envelope("result", "OK", "", Self.data(value, includeFrame: true)))
        }
        catch { fail("STORAGE_ERROR", error.localizedDescription) }
    }
    @objc func cancel() { if !saving { fail("CANCELLED", "Face operation cancelled") } }
    private func fail(_ code: String, _ message: String) { finish(HelloFaceVerifyOperation.envelope("error", code, message)) }
    private func finish(_ response: String, keepSpeech: Bool = false) {
        guard lifecycle.finish(response) else { return }
        if keepSpeech && cameraVisible && UIApplication.shared.applicationState == .active {
            speech?.finishCurrentPrompt()
        } else { speech?.close() }
        speech = nil
        restoreBrightness(); restoreIdleTimer(); screen.clearPhoto()
        captured = nil; request?.cancel(); request = nil
        if let observer = backgroundObserver { NotificationCenter.default.removeObserver(observer) }
        brightnessObservers.forEach { NotificationCenter.default.removeObserver($0) }
        brightnessObservers.removeAll()
        if let pipeline = pipeline {
            pipeline.close { [self] in
                self.pipeline = nil
                lifecycle.didClose()
                completeIfReady()
            }
        } else { lifecycle.didClose(); completeIfReady() }
    }
    func presentationDidFinish() {
        lifecycle.didPresent()
        completeIfReady()
    }
    private func completeIfReady() {
        guard let response = lifecycle.takeResponse() else { return }
        if presentingViewController != nil {
            dismiss(animated: true) { [completion] in completion(response) }
        } else { completion(response) }
    }
    private func restoreIdleTimer() {
        if let previous = previousIdleTimer { UIApplication.shared.isIdleTimerDisabled = previous; previousIdleTimer = nil }
    }
    private static func data(_ value: FaceFlowResult, includeFrame: Bool) -> [String: Any] {
        var data: [String: Any] = ["passed": value.passed, "outcome": outcomeName(value.outcome),
                                   "feature": value.feature as Any? ?? NSNull(),
                                   "similarity": value.similarity as Any? ?? NSNull(),
                                   "livenessScore": value.livenessScore as Any? ?? NSNull()]
        if includeFrame, (1...720).contains(value.frameWidth), (1...720).contains(value.frameHeight),
           let jpeg = value.frameJPEG, !jpeg.isEmpty {
            data["frameJpegBase64"] = jpeg.base64EncodedString()
            data["frameWidth"] = value.frameWidth
            data["frameHeight"] = value.frameHeight
        }
        return data
    }
    private static func outcomeName(_ outcome: FaceFlowOutcome) -> String {
        switch outcome {
        case .passed: return "PASSED"
        case .notMatched: return "NOT_MATCHED"
        case .spoofDetected: return "SPOOF_DETECTED"
        case .noFaceTimeout: return "NO_FACE_TIMEOUT"
        case .faceLost: return "FACE_LOST"
        case .multipleFaces: return "MULTIPLE_FACES"
        case .actionTimeout: return "ACTION_TIMEOUT"
        case .finalCaptureTimeout: return "FINAL_CAPTURE_TIMEOUT"
        @unknown default: return "UNKNOWN"
        }
    }
    private static func actionName(_ action: HiFace.FaceAction) -> String {
        switch action {
        case .blink: return "blink"
        case .openMouth: return "openMouth"
        case .shakeHead: return "shakeHead"
        case .nodHead: return "nodHead"
        @unknown default: return "unknown"
        }
    }
    private static func stageName(_ stage: FaceFlowStage) -> String {
        switch stage {
        case .waitingForFace: return "WAITING_FOR_FACE"
        case .multipleFaces: return "MULTIPLE_FACES"
        case .faceTooSmall: return "FACE_TOO_SMALL"
        case .faceTooLarge: return "FACE_TOO_LARGE"
        case .faceTooBlurry: return "FACE_TOO_BLURRY"
        case .performAction: return "PERFORM_ACTION"
        case .faceNotFrontal: return "FACE_NOT_FRONTAL"
        case .holdStill: return "HOLD_STILL"
        case .faceForward: return "FACE_FORWARD"
        case .faceUnstable: return "FACE_UNSTABLE"
        @unknown default: return "UNKNOWN"
        }
    }
}
