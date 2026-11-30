import AppKit
import AVFoundation
import SwiftUI

public struct CameraPreviewLayerView: NSViewRepresentable {
    public let session: AVCaptureSession
    public let isMirrored: Bool

    public init(session: AVCaptureSession, isMirrored: Bool) {
        self.session = session
        self.isMirrored = isMirrored
    }

    public func makeNSView(context: Context) -> PreviewNSView {
        let view = PreviewNSView(session: session)
        view.isMirrored = isMirrored
        return view
    }

    public func updateNSView(_ nsView: PreviewNSView, context: Context) {
        nsView.isMirrored = isMirrored
        nsView.applyMirroring()
    }
}

public final class PreviewNSView: NSView {
    private let previewLayer: AVCaptureVideoPreviewLayer
    public var isMirrored: Bool = true
    private var observers: [NSObjectProtocol] = []

    public init(session: AVCaptureSession) {
        self.previewLayer = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: .zero)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1.0).cgColor

        previewLayer.videoGravity = .resizeAspectFill
        previewLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer?.addSublayer(previewLayer)

        let nc = NotificationCenter.default
        observers.append(
            nc.addObserver(forName: .AVCaptureSessionDidStartRunning, object: session, queue: .main) { [weak self] _ in
                self?.applyMirroring()
            }
        )
        observers.append(
            nc.addObserver(forName: .AVCaptureInputPortFormatDescriptionDidChange, object: nil, queue: .main) { [weak self] _ in
                self?.applyMirroring()
            }
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.frame = bounds
        CATransaction.commit()
        applyMirroring()
    }

    public func applyMirroring() {
        guard let connection = previewLayer.connection, connection.isVideoMirroringSupported else {
            return
        }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = isMirrored
    }
}
