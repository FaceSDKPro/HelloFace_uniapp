import Foundation

// 仅在 macOS 测试可执行文件中替代相机连接。插件会单独用真实 iOS AVFoundation 编译。
struct AVCaptureDevice {
    let angle: CGFloat
    struct RotationCoordinator {
        let videoRotationAngleForHorizonLevelPreview: CGFloat
        init(device: AVCaptureDevice, previewLayer: AVCaptureVideoPreviewLayer) {
            precondition(previewLayer.connection != nil)
            videoRotationAngleForHorizonLevelPreview = device.angle
        }
    }
}

struct AVCaptureDeviceInput { let device: AVCaptureDevice }
struct AVCaptureVideoPreviewLayer { let connection: AVCaptureConnection? }

final class AVCaptureConnection {
    struct Port { let input: Any }
    var inputPorts: [Port] = []
    var videoRotationAngle: CGFloat = -1
    var supportedAngle: CGFloat = 0
    func isVideoRotationAngleSupported(_ angle: CGFloat) -> Bool { angle == supportedAngle }
    enum Orientation { case portrait }
    let isVideoOrientationSupported = true
    var videoOrientation: Orientation?
    let isVideoMirroringSupported = true
    var automaticallyAdjustsVideoMirroring = true
    var isVideoMirrored = true
}

@main
struct CameraOrientationChecks {
    @MainActor static func main() {
        typealias Orientation = HelloFaceVerifyCameraOrientation
        precondition(Orientation.configurePreview(.init(connection: nil), mirrored: true) == nil)
        for angle: CGFloat in [0, 90, 180, 270] {
            for front in [true, false] {
                let preview = AVCaptureConnection()
                let layer = AVCaptureVideoPreviewLayer(connection: preview)
                preview.inputPorts = [.init(input: AVCaptureDeviceInput(device: .init(angle: angle)))]
                preview.supportedAngle = angle
                let orientation = Orientation.configurePreview(layer, mirrored: front)!
                precondition(preview.videoRotationAngle == angle && preview.videoOrientation == nil)
                precondition(!preview.automaticallyAdjustsVideoMirroring && preview.isVideoMirrored == front)

                let output = AVCaptureConnection()
                output.supportedAngle = angle
                precondition(orientation.configureOutput(output))
                precondition(output.videoRotationAngle == angle && output.videoOrientation == nil)
                precondition(!output.automaticallyAdjustsVideoMirroring && !output.isVideoMirrored)

                preview.supportedAngle = -1
                precondition(Orientation.configurePreview(layer, mirrored: front) == nil)
                output.supportedAngle = -1
                precondition(!orientation.configureOutput(output))
            }
        }
        print("PASS iOS preview/output rotation and mirroring (test connections)")
    }
}
