import Foundation
import SwiftUI
import AVFoundation
import Combine

// MARK: - Motor de audio (hilo de audio, sin aislamiento de actor)

/// Captura del micrófono (PCM16 mono 16 kHz) y reproducción (PCM16 mono 24 kHz → Float32).
/// No está aislado a `@MainActor` a propósito: sus callbacks se ejecutan en hilos de audio.
private final class LiveAudioEngine: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()

    private let captureFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true
    )!
    private let playbackFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false
    )!

    private let lock = NSLock()
    private var muted = false
    private var converter: AVAudioConverter?
    private var configObserver: NSObjectProtocol?

    /// (PCM16 LE 16 kHz, nivel 0...1). Se llama desde el hilo de audio.
    var onMicChunk: (@Sendable (Data, Float) -> Void)?
    /// Nivel 0...1 de lo que se está reproduciendo.
    var onPlaybackLevel: (@Sendable (Float) -> Void)?
    var onConfigurationChange: (@Sendable () -> Void)?

    func setMuted(_ value: Bool) {
        lock.lock(); muted = value; lock.unlock()
    }

    private var isMuted: Bool {
        lock.lock(); defer { lock.unlock() }
        return muted
    }

    // MARK: Ciclo de vida

    func start() throws {
        let input = engine.inputNode
        // Cancelación de eco por hardware (VPIO). Debe activarse antes de consultar formatos.
        try? input.setVoiceProcessingEnabled(true)

        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)
        installPlayerTap()
        try installMicTap()

        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            self?.onConfigurationChange?()
        }

        engine.prepare()
        try engine.start()
        player.play()
    }

    /// Reanuda tras un cambio de ruta (Bluetooth, auriculares…) o una interrupción del sistema.
    func rebuild() throws {
        engine.inputNode.removeTap(onBus: 0)
        try installMicTap()
        if !engine.isRunning { try engine.start() }
        player.play()
    }

    func stop() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        onMicChunk = nil
        onPlaybackLevel = nil
        onConfigurationChange = nil
        engine.inputNode.removeTap(onBus: 0)
        player.removeTap(onBus: 0)
        player.stop()
        engine.stop()
    }

    // MARK: Reproducción

    /// Encola PCM16 little-endian a 24 kHz. `completion` se llama cuando el fragmento terminó de sonar.
    @discardableResult
    func enqueue(_ data: Data, completion: @escaping @Sendable () -> Void) -> Bool {
        let frames = data.count / 2
        guard frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: playbackFormat, frameCapacity: AVAudioFrameCount(frames)),
              let destination = buffer.floatChannelData?[0]
        else { return false }

        buffer.frameLength = AVAudioFrameCount(frames)
        data.withUnsafeBytes { raw in
            for i in 0..<frames {
                let sample = Int16(bitPattern: UInt16(raw[2 * i]) | (UInt16(raw[2 * i + 1]) << 8))
                destination[i] = Float(sample) / 32_768
            }
        }

        if engine.isRunning && !player.isPlaying { player.play() }
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in completion() }
        return true
    }

    /// Detiene y vacía el búfer del reproductor al instante.
    func flushPlayback() {
        player.stop()
        if engine.isRunning { player.play() }
    }

    // MARK: Taps

    private func installPlayerTap() {
        player.installTap(onBus: 0, bufferSize: 1024, format: playbackFormat) { [weak self] buffer, _ in
            guard let self, let samples = buffer.floatChannelData?[0] else { return }
            let count = Int(buffer.frameLength)
            guard count > 0 else { return }
            var sum: Float = 0
            for i in 0..<count { sum += samples[i] * samples[i] }
            self.onPlaybackLevel?(min(1, sqrt(sum / Float(count)) * 4))
        }
    }

    private func installMicTap() throws {
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0,
              let newConverter = AVAudioConverter(from: inputFormat, to: captureFormat)
        else { throw GeminiLiveError.audioFormat }
        converter = newConverter

        input.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { [weak self] buffer, _ in
            self?.process(buffer)
        }
    }

    private func process(_ buffer: AVAudioPCMBuffer) {
        guard !isMuted, let converter else { return }

        let ratio = captureFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: captureFormat, frameCapacity: capacity) else { return }

        var consumed = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, output.frameLength > 0, let samples = output.int16ChannelData?[0] else { return }

        let count = Int(output.frameLength)
        var sum: Float = 0
        for i in 0..<count {
            let value = Float(samples[i]) / 32_768
            sum += value * value
        }
        let level = min(1, sqrt(sum / Float(count)) * 5)
        // Little-endian nativo en todos los dispositivos iOS (arm64).
        onMicChunk?(Data(bytes: samples, count: count * 2), level)
    }
}

enum GeminiLiveError: LocalizedError {
    case audioFormat

    var errorDescription: String? {
        switch self {
        case .audioFormat: return "No se pudo configurar el formato de audio del micrófono."
        }
    }
}

// MARK: - Servicio

@MainActor
final class GeminiLiveService: ObservableObject {
    enum CallState: Equatable {
        case idle, connecting, listening, speaking, failed
    }

    static let model = "models/gemini-2.5-flash-native-audio-preview-09-2025"
    static let voiceName = "Aoede"
    static let systemPrompt = "Estás en una llamada de voz en tiempo real dentro de Lauv AI. Habla de forma muy humana, cercana, expresiva y conversacional en español, como un amigo hablando por teléfono. Usa muletillas y expresiones naturales al hablar (como 'ajá', 'o sea', 'mira', 'no, no, espera', 'bueno', 'mmh'), frases cortas y ritmo fluido. Evita sonar robótico, no leas listas largas y detente naturalmente si el usuario te interrumpe."

    @Published private(set) var state: CallState = .idle
    @Published private(set) var isMuted = false
    @Published private(set) var audioLevel: CGFloat = 0
    @Published private(set) var errorMessage: String?
    @Published private(set) var missingAPIKey = false

    /// Subtítulos en vivo de lo que dice el usuario y lo que responde Orión.
    @Published private(set) var liveUserText: String = ""
    @Published private(set) var liveAssistantText: String = ""
    /// Historial completo de turnos de la llamada actual (para guardar al colgar).
    @Published private(set) var transcriptMessages: [ChatMessage] = []

    // Conexión
    private var session: URLSession?
    private var socket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var connectTimeoutTask: Task<Void, Never>?
    private var drainTask: Task<Void, Never>?
    private var audio: LiveAudioEngine?
    private var personalMemory: String = ""
    private var activeVoiceName: String = GeminiLiveService.voiceName

    // Reproducción / niveles
    private var playbackGeneration = 0
    private var pendingBuffers = 0
    private var micLevel: Float = 0
    private var aiLevel: Float = 0
    private var loudFrames = 0
    private var dropAudioUntilTurnBoundary = false

    /// Nivel (0...1) por encima del cual se considera que el usuario habla por encima de la IA.
    private let bargeInThreshold: Float = 0.5
    private let bargeInFrames = 3

    // MARK: Control público

    func start(personalMemory: String = "", voiceName: String = GeminiLiveService.voiceName) async {
        guard state == .idle else { return }
        self.personalMemory = personalMemory.trimmed
        self.activeVoiceName = voiceName.trimmed.isEmpty ? Self.voiceName : voiceName.trimmed
        errorMessage = nil
        missingAPIKey = false

        let key = KeychainStore.get(AIProvider.gemini.keyAccount).trimmed
        guard !key.isEmpty else {
            missingAPIKey = true
            state = .failed
            return
        }

        state = .connecting

        let granted = await AVAudioApplication.requestRecordPermission()
        guard state == .connecting else { return } // se colgó mientras se pedía el permiso
        guard granted else {
            fail("Permiso de micrófono denegado. Actívalo en Ajustes › Lauv AI.")
            return
        }

        do {
            try configureAudioSession()
        } catch {
            fail("No se pudo activar el audio: \(error.localizedDescription)")
            return
        }

        connect(apiKey: key)
    }

    func toggleMute() {
        guard state == .listening || state == .speaking else { return }
        isMuted.toggle()
        audio?.setMuted(isMuted)
        micLevel = 0
        loudFrames = 0
        refreshLevel()
    }

    /// Envía un fotograma JPEG de la cámara en tiempo real por el WebSocket activo.
    func sendVideoFrame(_ jpegData: Data) {
        guard state == .listening || state == .speaking, let currentSocket = socket else { return }
        let payload = "{\"realtimeInput\":{\"mediaChunks\":[{\"mimeType\":\"image/jpeg\",\"data\":\"\(jpegData.base64EncodedString())\"}]}}"
        currentSocket.send(.string(payload)) { _ in }
    }

    /// Consolida cualquier subtítulo pendiente y devuelve la conversación completa de la llamada.
    func finalizeTranscript() -> [ChatMessage] {
        commitUserTurnIfNeeded()
        commitAssistantTurnIfNeeded()
        let result = transcriptMessages
        transcriptMessages = []
        return result
    }

    /// Cuelga: cierra el WebSocket, libera `AVAudioEngine` y desactiva la sesión de audio.
    func stop() {
        teardown()
        state = .idle
        isMuted = false
        errorMessage = nil
    }

    // MARK: Conexión

    private func configureAudioSession() throws {
        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(
            .playAndRecord,
            mode: .voiceChat,
            options: [.defaultToSpeaker, .allowBluetooth]
        )
        try audioSession.setActive(true)

        AudioSessionManager.shared.observeInterruptions(
            onBegan: {},
            onEnded: { [weak self] shouldResume in
                guard shouldResume else { return }
                try? AVAudioSession.sharedInstance().setActive(true)
                self?.recoverAudio()
            }
        )
    }

    private func connect(apiKey: String) {
        var components = URLComponents(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")
        components?.queryItems = [URLQueryItem(name: "key", value: apiKey)]
        guard let url = components?.url else {
            fail("No se pudo construir la URL de conexión.")
            return
        }

        let urlSession = URLSession(configuration: .default)
        let task = urlSession.webSocketTask(with: url)
        task.maximumMessageSize = 8 * 1024 * 1024
        session = urlSession
        socket = task
        task.resume()

        send(setupPayload())

        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    guard let self else { return }
                    self.handle(message)
                } catch {
                    self?.handleSocketFailure(error, from: task)
                    return
                }
            }
        }

        connectTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled, let self, self.state == .connecting else { return }
            self.fail("No se pudo conectar con Orión. Revisa tu conexión y tu clave de Gemini.")
        }
    }

    private func setupPayload() -> [String: Any] {
        var prompt = Self.systemPrompt
        if !personalMemory.isEmpty {
            prompt += "\n\nInformación personal del usuario (tenla en cuenta de forma natural sin repetirla sin motivo):\n" + personalMemory
        }
        return [
            "setup": [
                "model": Self.model,
                "generationConfig": [
                    "responseModalities": ["AUDIO"],
                    "speechConfig": [
                        "voiceConfig": [
                            "prebuiltVoiceConfig": ["voiceName": activeVoiceName]
                        ]
                    ]
                ],
                "systemInstruction": [
                    "parts": [["text": prompt]]
                ],
                "inputAudioTranscription": [String: Any](),
                "outputAudioTranscription": [String: Any]()
            ] as [String: Any]
        ]
    }

    private func send(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8)
        else { return }
        socket?.send(.string(text)) { _ in }
    }

    private func handleSocketFailure(_ error: Error, from failed: URLSessionWebSocketTask) {
        guard failed === socket, state != .idle, state != .failed else { return }
        var reason = failed.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        if reason.isEmpty { reason = error.localizedDescription }
        fail("Se perdió la conexión con Orión. \(reason)")
    }

    // MARK: Mensajes entrantes

    private func handle(_ message: URLSessionWebSocketTask.Message) {
        let data: Data
        switch message {
        case .string(let text): data = Data(text.utf8)
        case .data(let raw): data = raw
        @unknown default: return
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }

        if json["setupComplete"] != nil {
            handleSetupComplete()
        }
        if let content = json["serverContent"] as? [String: Any] {
            handleServerContent(content)
        }
    }

    private func handleSetupComplete() {
        guard state == .connecting, let currentSocket = socket else { return }
        connectTimeoutTask?.cancel()

        let engine = LiveAudioEngine()
        engine.setMuted(isMuted)

        engine.onMicChunk = { [weak self, currentSocket] data, level in
            // Se envía desde el propio hilo de audio para conservar el orden de los fragmentos.
            let payload = "{\"realtimeInput\":{\"mediaChunks\":[{\"mimeType\":\"audio/pcm;rate=16000\",\"data\":\"\(data.base64EncodedString())\"}]}}"
            currentSocket.send(.string(payload)) { _ in }
            Task { @MainActor in self?.handleMicLevel(level) }
        }
        engine.onPlaybackLevel = { [weak self] level in
            Task { @MainActor in self?.handlePlaybackLevel(level) }
        }
        engine.onConfigurationChange = { [weak self] in
            Task { @MainActor in self?.recoverAudio() }
        }

        do {
            try engine.start()
        } catch {
            engine.stop()
            fail("No se pudo iniciar el audio: \(error.localizedDescription)")
            return
        }

        audio = engine
        state = .listening
        refreshLevel()
    }

    private func handleServerContent(_ content: [String: Any]) {
        if content["interrupted"] as? Bool == true {
            interruptPlayback()
            dropAudioUntilTurnBoundary = false
            commitAssistantTurnIfNeeded()
        }

        // Subtítulo en vivo de lo que dice el usuario
        if let inputTranscription = content["inputTranscription"] as? [String: Any],
           let text = inputTranscription["text"] as? String, !text.isEmpty {
            commitAssistantTurnIfNeeded()
            liveUserText += text
        }

        // Subtítulo en vivo de lo que responde Orión
        if let outputTranscription = content["outputTranscription"] as? [String: Any],
           let text = outputTranscription["text"] as? String, !text.isEmpty {
            commitUserTurnIfNeeded()
            liveAssistantText += text
        }

        if let turn = content["modelTurn"] as? [String: Any],
           let parts = turn["parts"] as? [[String: Any]] {
            for part in parts {
                if let inline = part["inlineData"] as? [String: Any],
                   let base64 = inline["data"] as? String,
                   let pcm = Data(base64Encoded: base64) {
                    commitUserTurnIfNeeded()
                    playChunk(pcm)
                }
            }
        }

        if content["turnComplete"] as? Bool == true {
            dropAudioUntilTurnBoundary = false
            commitAssistantTurnIfNeeded()
            scheduleDrainCheck()
        }
    }

    private func commitUserTurnIfNeeded() {
        let clean = liveUserText.trimmed
        guard !clean.isEmpty else { return }
        if let last = transcriptMessages.last, last.role == .user {
            transcriptMessages[transcriptMessages.count - 1].text += " " + clean
        } else {
            transcriptMessages.append(ChatMessage(role: .user, text: clean))
        }
        liveUserText = ""
    }

    private func commitAssistantTurnIfNeeded() {
        let clean = liveAssistantText.trimmed
        guard !clean.isEmpty else { return }
        if let last = transcriptMessages.last, last.role == .assistant {
            transcriptMessages[transcriptMessages.count - 1].text += " " + clean
        } else {
            transcriptMessages.append(ChatMessage(role: .assistant, text: clean, routedProvider: AIProvider.gemini.rawValue))
        }
        liveAssistantText = ""
    }

    // MARK: Reproducción

    private func playChunk(_ pcm: Data) {
        guard !dropAudioUntilTurnBoundary, let audio else { return }

        let generation = playbackGeneration
        pendingBuffers += 1
        drainTask?.cancel()
        if state == .listening { state = .speaking }

        let queued = audio.enqueue(pcm) { [weak self] in
            Task { @MainActor in self?.chunkFinished(generation) }
        }
        if !queued { pendingBuffers = max(0, pendingBuffers - 1) }
    }

    private func chunkFinished(_ generation: Int) {
        guard generation == playbackGeneration else { return } // fragmento descartado por una interrupción
        pendingBuffers = max(0, pendingBuffers - 1)
        if pendingBuffers == 0 { scheduleDrainCheck() }
    }

    /// Pasa a «escuchando» cuando ya no quedan fragmentos por reproducir (con un pequeño margen).
    private func scheduleDrainCheck() {
        drainTask?.cancel()
        drainTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, let self, self.pendingBuffers == 0, self.state == .speaking else { return }
            self.state = .listening
            self.aiLevel = 0
            self.refreshLevel()
        }
    }

    /// Calla a la IA al instante: vacía el búfer de `AVAudioPlayerNode`.
    private func interruptPlayback() {
        playbackGeneration &+= 1
        pendingBuffers = 0
        drainTask?.cancel()
        audio?.flushPlayback()
        if state == .speaking { state = .listening }
        aiLevel = 0
        refreshLevel()
    }

    // MARK: Niveles y barge-in

    private func handleMicLevel(_ level: Float) {
        guard state == .listening || state == .speaking, !isMuted else { return }
        micLevel = max(level, micLevel * 0.7)

        if state == .speaking && level > bargeInThreshold {
            loudFrames += 1
            if loudFrames >= bargeInFrames {
                loudFrames = 0
                dropAudioUntilTurnBoundary = true
                interruptPlayback()
            }
        } else {
            loudFrames = 0
        }
        refreshLevel()
    }

    private func handlePlaybackLevel(_ level: Float) {
        guard state == .speaking else { return }
        aiLevel = max(level, aiLevel * 0.7)
        refreshLevel()
    }

    private func refreshLevel() {
        let value: Float
        if state == .speaking {
            value = aiLevel
        } else if state == .listening && !isMuted {
            value = micLevel
        } else {
            value = 0
        }
        audioLevel = CGFloat(min(1, max(0, value)))
    }

    // MARK: Recuperación y errores

    private func recoverAudio() {
        guard let audio, state == .listening || state == .speaking else { return }
        interruptPlayback()
        do {
            try audio.rebuild()
        } catch {
            fail("No se pudo reanudar el audio: \(error.localizedDescription)")
        }
    }

    private func fail(_ message: String) {
        teardown()
        errorMessage = message
        state = .failed
    }

    private func teardown() {
        receiveTask?.cancel()
        connectTimeoutTask?.cancel()
        drainTask?.cancel()
        receiveTask = nil
        connectTimeoutTask = nil
        drainTask = nil

        socket?.cancel(with: .normalClosure, reason: nil)
        session?.invalidateAndCancel()
        socket = nil
        session = nil

        audio?.stop()
        audio = nil
        AudioSessionManager.shared.deactivate()

        playbackGeneration &+= 1
        pendingBuffers = 0
        micLevel = 0
        aiLevel = 0
        loudFrames = 0
        dropAudioUntilTurnBoundary = false
        audioLevel = 0
    }
}
