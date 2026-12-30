import AVFoundation

/// 页面锁定竖屏。输出像素与预览共用同一角度，SDK 收到已转正的非镜像帧。
struct HelloFaceVerifyCameraOrientation: Sendable {
    private let angle: CGFloat?

    @MainActor static func configurePreview(_ preview: AVCaptureVideoPreviewLayer, mirrored: Bool) -> Self? {
        guard let connection = preview.connection else { return nil }
        let angle: CGFloat?
        if #available(iOS 17.0, *) {
            guard let input = connection.inputPorts.first?.input as? AVCaptureDeviceInput else { return nil }
            // iPhone 17 前摄原生方向为竖屏，0° 也是有效结果。
            let coordinator = AVCaptureDevice.RotationCoordinator(device: input.device, previewLayer: preview)
            angle = coordinator.videoRotationAngleForHorizonLevelPreview
        } else {
            angle = nil
        }
        let orientation = Self(angle: angle)
        return orientation.configure(connection, mirrored: mirrored) ? orientation : nil
    }

    func configureOutput(_ connection: AVCaptureConnection) -> Bool {
        configure(connection, mirrored: false)
    }

    private func configure(_ connection: AVCaptureConnection, mirrored: Bool) -> Bool {
        if #available(iOS 17.0, *), let angle = angle {
            guard connection.isVideoRotationAngleSupported(angle) else { return false }
            connection.videoRotationAngle = angle
        } else {
            guard connection.isVideoOrientationSupported else { return false }
            connection.videoOrientation = .portrait
        }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = mirrored
        }
        return true
    }
}
