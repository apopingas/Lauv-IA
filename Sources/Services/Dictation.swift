import Foundation
import Speech
import AVFoundation

/// Permisos de micrófono + reconocimiento de voz (fuera de cualquier actor para que
/// los callbacks del sistema no hereden aislamiento de MainActor).
enum SpeechPermissions {
    static func request() async -> Bool {
        let speechOK: Bool = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
        guard speechOK else { return false }
        return await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }
}

/// Dictado de texto en vivo (voz → campo de texto).
final class DictationManager: ObservableObject {
    @Published private(set) var isRecording = false
    @Published var errorMessage: String?

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let recognizer: SFSpeechRecognizer? = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer()

    /// `onUpdate` recibe la transcripción completa hasta el momento (siempre en el hilo principal).
    func start(onUpdate: @escaping (String) -> Void) {
        guard !isRecording else { return }
        Task { @MainActor in
            guard await SpeechPermissions.request() else {
                self.errorMessage = "Activa el micrófono y el reconocimiento de voz para Lauv AI en los Ajustes de iOS."
                return
            }
            guard let recognizer = self.recognizer, recognizer.isAvailable else {
                self.errorMessage = "El reconocimiento de voz no está disponible ahora mismo."
                return
            }
            do {
                try self.begin(recognizer: recognizer, onUpdate: onUpdate)
            } catch {
                self.errorMessage = "No se pudo iniciar el dictado."
                self.stop()
            }
        }
    }

    private func begin(recognizer: SFSpeechRecognizer, onUpdate: @escaping (String) -> Void) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: .duckOthers)
        try session.setActive(true, options: .notifyOthersOnDeactivation)

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        self.request = request

        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
        engine.prepare()
        try engine.start()
        isRecording = true

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let finished = (result?.isFinal ?? false) || error != nil
            DispatchQueue.main.async {
                guard let self, self.isRecording else { return }
                if let text { onUpdate(text) }
                if finished { self.stop() }
            }
        }
    }

    func stop() {
        let wasRecording = isRecording
        isRecording = false
        if engine.isRunning {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        request?.endAudio()
        request = nil
        task?.cancel()
        task = nil
        if wasRecording {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}
