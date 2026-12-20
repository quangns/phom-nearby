import SwiftUI
import UIKit
import CoreImage.CIFilterBuiltins
import AVFoundation

struct QRInviteView: View {
  let invite: RoomInvite
  private var qr: UIImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(invite.code.utf8)
    filter.correctionLevel = "M"
    guard let output = filter.outputImage,
          let image = CIContext().createCGImage(output.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
                                                from: output.extent.applying(CGAffineTransform(scaleX: 8, y: 8))) else { return nil }
    return UIImage(cgImage: image)
  }
  var body: some View {
    VStack(spacing: 10) {
      if let qr {
        Image(uiImage: qr).interpolation(.none).resizable().scaledToFit()
          .frame(width: 220,height: 220).padding(10).background(.white)
          .accessibilityLabel("Mã QR mời vào phòng")
      }
      Text("Mã mời hết hạn: " + Date(timeIntervalSince1970: Double(invite.expires)).formatted(date: .omitted,time: .shortened))
        .font(.caption)
      ShareLink("Chia sẻ mã mời", item: invite.code).font(.subheadline)
    }
  }
}
struct JoinInviteSheet: View {
  @Environment(\.dismiss) private var dismiss
  @State private var code = ""
  @State private var error = ""
  @State private var scanning = false
  let onJoin: (RoomInvite) -> Void
  private func accept(_ value: String) {
    do { let invite = try RoomInvite.parse(value); dismiss(); onJoin(invite) }
    catch { self.error = "Mã mời không hợp lệ hoặc đã hết hạn." }
  }
  var body: some View {
    NavigationStack {
      VStack(spacing: 16) {
        if scanning {
          QRScanner(onScan: { v in scanning = false; code = v; accept(v) },
                    onError: { e in scanning = false; error = e })
            .frame(height: 300).clipShape(RoundedRectangle(cornerRadius: 16))
        }
        Button(scanning ? "Dừng camera" : "Quét QR") { scanning.toggle() }.buttonStyle(ActionStyle())
        Text("Hoặc dán mã mời từ người tạo phòng.").font(.caption)
        TextEditor(text: $code).autocorrectionDisabled().frame(height: 100)
          .textInputAutocapitalization(.never).padding(4)
        if !error.isEmpty { Text(error).foregroundStyle(.red).font(.caption) }
        Button("Vào phòng") { accept(code) }.buttonStyle(ActionStyle()).disabled(code.isEmpty)
        Spacer()
      }.padding(20).navigationTitle("Tham gia bằng QR")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Đóng") { dismiss() } } }
    }
  }
}

struct QRScanner: UIViewControllerRepresentable {
  var onScan: (String) -> Void
  var onError: (String) -> Void
  func makeUIViewController(context: Context) -> ScannerController {
    let controller = ScannerController()
    controller.onScan = onScan; controller.onError = onError
    return controller
  }
  func updateUIViewController(_ controller: ScannerController, context: Context) {}
  static func dismantleUIViewController(_ controller: ScannerController, coordinator: ()) { controller.stop() }
}
final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
  private let session = AVCaptureSession()
  private let cameraQueue = DispatchQueue(label: "vn.phom.camera")
  private var preview: AVCaptureVideoPreviewLayer?
  private var delivered = false
  private var active = true
  var onScan: (String) -> Void = { _ in }
  var onError: (String) -> Void = { _ in }
  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black
    AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
      DispatchQueue.main.async {
        guard let self, self.active else { return }
        if granted { self.configure() } else { self.onError("Hãy cấp quyền camera hoặc dán mã mời.") }
      }
    }
  }
  private func configure() {
    guard let device = AVCaptureDevice.default(for: .video),
          let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
      onError("Không mở được camera."); return
    }
    session.beginConfiguration(); session.addInput(input)
    let output = AVCaptureMetadataOutput()
    guard session.canAddOutput(output) else {
      session.commitConfiguration(); onError("Không thể quét QR."); return
    }
    session.addOutput(output); output.setMetadataObjectsDelegate(self, queue: .main)
    guard output.availableMetadataObjectTypes.contains(.qr) else {
      session.commitConfiguration(); onError("Camera không hỗ trợ QR."); return
    }
    output.metadataObjectTypes = [.qr]; session.commitConfiguration()
    let preview = AVCaptureVideoPreviewLayer(session: session)
    preview.videoGravity = .resizeAspectFill; preview.frame = view.bounds
    view.layer.addSublayer(preview); self.preview = preview
    cameraQueue.async { [session] in session.startRunning() }
  }
  override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); preview?.frame = view.bounds }
  func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject],
                      from connection: AVCaptureConnection) {
    guard active, !delivered, let value = (metadataObjects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
    delivered = true; stop(); onScan(value)
  }
  func stop() {
    active = false
    cameraQueue.async { [session] in if session.isRunning { session.stopRunning() } }
  }
}
