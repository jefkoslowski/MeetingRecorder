import AVFoundation
import AppKit
import SwiftUI

/// The camera toggle with a small live preview, and the choice of camera. The toggle also works during a recording,
/// where the picture is added or left black from that moment; the camera itself can only be changed beforehand.
struct WebcamRow: View {
    @Bindable var controller: RecorderController
    var showsPicker = true

    var body: some View {
        HStack(spacing: 12) {
            Toggle(isOn: Binding(get: { controller.webcamOn }, set: { controller.setWebcam($0) })) {
                Label("Webcam", systemImage: "video")
            }
            .disabled(controller.cameras.isEmpty)
            Spacer(minLength: 8)
            if controller.webcamOn && controller.cameraShowing {
                CameraPreview(session: controller.camera.session)
                    .frame(width: 80, height: 45)
                    .clipShape(.rect(cornerRadius: 6))
                    .accessibilityLabel(Text("Camera preview"))
            }
        }
        if showsPicker {
            if controller.cameras.isEmpty {
                Text("No camera found.").foregroundStyle(.secondary)
            } else {
                Picker("Camera", selection: $controller.selectedCamera) {
                    ForEach(controller.cameras) { camera in
                        Text(camera.virtualCamera ? String(localized: "\(camera.name) (virtual)") : camera.name).tag(camera.id)
                    }
                }
                .disabled(controller.isRecording)
            }
        }
        if controller.webcamOn && controller.cameraPermission != .authorized && !controller.cameras.isEmpty {
            CameraHint(asked: controller.cameraPermission != .notDetermined) { controller.requestCamera() }
        }
        if let failure = controller.cameraFailure, controller.webcamOn {
            Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
        }
    }
}

/// Shown beside a ticked camera that the app may not use: the meeting would have no picture.
struct CameraHint: View {
    /// True once macOS has been asked, so the only way back is System Settings.
    var asked: Bool
    var allow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Your camera is not being recorded", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            if asked {
                Text("Camera access is off, so recordings have no picture. Turn on Meeting Recorder under System Settings › Privacy & Security › Camera.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Open System Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
                }
            } else {
                Text("Allow Meeting Recorder to use the camera, or recordings will have no picture.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Allow", action: allow)
            }
        }
    }
}

/// The camera session's live picture, mirrored as a mirror shows it.
struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> PreviewView { PreviewView(session: session) }
    func updateNSView(_ view: PreviewView, context: Context) {}

    final class PreviewView: NSView {
        private let preview: AVCaptureVideoPreviewLayer

        init(session: AVCaptureSession) {
            preview = AVCaptureVideoPreviewLayer(session: session)
            super.init(frame: .zero)
            wantsLayer = true
            preview.videoGravity = .resizeAspectFill
            layer = preview
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            // The connection exists once the session has a camera.
            if let connection = preview.connection, connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = true
            }
        }
    }
}
