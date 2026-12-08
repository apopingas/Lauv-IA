import Foundation
import SwiftUI
import AVFoundation
import UIKit

/// Captura vídeo en vivo desde la cámara trasera o delantera durante una llamada de Orión Live
/// y entrega fotogramas JPEG (~1 fps) para enviarlos por el WebSocket de Gemini Live.
final class LiveCameraManager: NSObject, ObservableObject, @unchecked Sendable {
    @Published private(set) var isRunning = false
    @Published private(set) var isUsingFrontCamera = false
    @Published var errorMessage: String?

    let session = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "com.lauv.livecamera.session")
    private let outputQueue = DispatchQueue(label: "com.lauv.livecamera.output")
    private let videoOutput = AVCaptureVideoDataOutput()
    private let ciContext = CIContext()
    private var lastFrameTime: CFAbsoluteTime = 0
    private let frameInterval: CFAbsoluteTime = 1.0   // ~1 fotograma por segundo

    /// Callback con el fotograma JPEG listo para enviar a Gemini Live.
    var onFrame: (@Sendable (Data) -> Void)?

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndStart()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                if granted {
                    self?.configureAndStart()
                } else {
                    DispatchQueue.main.async {
                        self?.errorMessage = "Permiso de cámara denegado. Actívalo en Ajustes › Lauv AI."
                    }
                }
            }
        default:
            DispatchQueue.main.async {
                self.errorMessage = "Permiso de cámara denegado. Actívalo en Ajustes › Lauv AI."
            }
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
            DispatchQueue.main.async {
                self.isRunning = false
            }
        }
    }

    func flipCamera() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let nextFront = !self.isUsingFrontCamera
            self.session.beginConfiguration()
            for input in self.session.inputs {
                self.session.removeInput(input)
            }
            let position: AVCaptureDevice.Position = nextFront ? .front : .back
            if let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
               let input = try? AVCaptureDeviceInput(device: device),
               self.session.canAddInput(input) {
                self.session.addInput(input)
                DispatchQueue.main.async {
                    self.isUsingFrontCamera = nextFront
                }
            }
            self.session.commitConfiguration()
        }
    }

    private func configureAndStart() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.inputs.isEmpty {
                self.session.beginConfiguration()
                self.session.sessionPreset = .medium

                let position: AVCaptureDevice.Position = self.isUsingFrontCamera ? .front : .back
                guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
                      let input = try? AVCaptureDeviceInput(device: device),
                      self.session.canAddInput(input)
                else {
                    self.session.commitConfiguration()
                    DispatchQueue.main.async {
                        self.errorMessage = "No se pudo acceder a la cámara."
                    }
                    return
                }

                self.session.addInput(input)

                self.videoOutput.alwaysDiscardsLateVideoFrames = true
                self.videoOutput.setSampleBufferDelegate(self, queue: self.outputQueue)
                if self.session.canAddOutput(self.videoOutput) {
                    self.session.addOutput(self.videoOutput)
                }
                self.session.commitConfiguration()
            }

            if !self.session.isRunning {
                self.session.startRunning()
            }
            DispatchQueue.main.async {
                self.isRunning = true
            }
        }
    }
}

extension LiveCameraManager: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastFrameTime >= frameInterval else { return }
        lastFrameTime = now

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = ciImage.extent
        let maxSide: CGFloat = 768
        let scale = min(1, maxSide / max(extent.width, extent.height))
        let scaled = scale < 1
            ? ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            : ciImage

        guard let cgImage = ciContext.createCGImage(scaled, from: scaled.extent) else { return }
        let uiImage = UIImage(cgImage: cgImage, scale: 1, orientation: .right)
        guard let jpeg = uiImage.jpegData(compressionQuality: 0.65) else { return }
        onFrame?(jpeg)
    }
}

/// Vista previa de cámara en vivo con `AVCaptureVideoPreviewLayer`.
struct LiveCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        if uiView.previewLayer.session !== session {
            uiView.previewLayer.session = session
        }
    }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}
