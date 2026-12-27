import AVFoundation
import SwiftUI

/// Reads one QR code with the camera.
struct CodeScanner: View {
  let found: (String) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var allowed: Bool?

  var body: some View {
    NavigationStack {
      Group {
        if allowed == true, let camera = AVCaptureDevice.default(for: .video) {
          CameraView(camera: camera) { text in dismiss(); found(text) }
            .ignoresSafeArea(edges: .bottom)
            .accessibilityLabel(kioskText("Point the camera at the code on the kiosk's screen."))
        } else if allowed != nil {
          ContentUnavailableView(kioskText("No camera"), systemImage: "camera",
            description: Text(kioskText("Allow the camera for Service Timer in the Settings app, then try again.")))
        }
      }
      .navigationTitle(kioskText("Scan kiosk code"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { Button(kioskText("Cancel")) { dismiss() } }
    }
    .task { allowed = await AVCaptureDevice.requestAccess(for: .video) }
  }
}

private struct CameraView: UIViewRepresentable {
  let camera: AVCaptureDevice
  let found: (String) -> Void

  final class Preview: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
  }
  final class Reader: NSObject, AVCaptureMetadataOutputObjectsDelegate {
    let capture = AVCaptureSession()
    let queue = DispatchQueue(label: "servicetimer.camera")
    var found: ((String) -> Void)?
    var rotation: AVCaptureDevice.RotationCoordinator?
    var turning: NSKeyValueObservation?
    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
      guard let text = objects.lazy.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first else { return }
      // The same code arrives many times a second.
      found?(text)
      found = nil
    }
  }

  func makeCoordinator() -> Reader { Reader() }
  func makeUIView(context: Context) -> Preview {
    let view = Preview(), reader = context.coordinator
    reader.found = found
    let output = AVCaptureMetadataOutput()
    if let input = try? AVCaptureDeviceInput(device: camera), reader.capture.canAddInput(input), reader.capture.canAddOutput(output) {
      reader.capture.addInput(input)
      reader.capture.addOutput(output)
      output.setMetadataObjectsDelegate(reader, queue: .main)
      output.metadataObjectTypes = [.qr]
    }
    if let layer = view.layer as? AVCaptureVideoPreviewLayer {
      layer.session = reader.capture
      layer.videoGravity = .resizeAspectFill
      let rotation = AVCaptureDevice.RotationCoordinator(device: camera, previewLayer: layer)
      reader.rotation = rotation
      reader.turning = rotation.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak layer] rotation, _ in
        let angle = rotation.videoRotationAngleForHorizonLevelPreview
        DispatchQueue.main.async {
          if let connection = layer?.connection, connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
        }
      }
    }
    reader.queue.async { [capture = reader.capture] in capture.startRunning() }
    return view
  }
  func updateUIView(_ view: Preview, context: Context) {}
  static func dismantleUIView(_ view: Preview, coordinator: Reader) {
    coordinator.queue.async { [capture = coordinator.capture] in capture.stopRunning() }
  }
}
