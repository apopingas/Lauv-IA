import Foundation
import AVFoundation
import NaturalLanguage

/// Lector de respuestas en voz alta (Text-to-Speech) usando `AVSpeechSynthesizer`.
@MainActor
final class SpeechPlayer: NSObject, ObservableObject {
    static let shared = SpeechPlayer()

    @Published private(set) var speakingMessageID: UUID?

    private let synthesizer = AVSpeechSynthesizer()

    private override init() {
        super.init()
        synthesizer.delegate = self
    }

    func toggle(messageID: UUID, text: String) {
        if speakingMessageID == messageID {
            stop()
            return
        }
        speak(messageID: messageID, text: text)
    }

    func speak(messageID: UUID, text: String) {
        stop()
        let cleaned = Self.plainSpeechText(from: text)
        guard !cleaned.isEmpty else { return }

        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? session.setActive(true)

        let utterance = AVSpeechUtterance(string: cleaned)
        utterance.voice = Self.bestVoice(for: cleaned)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.04
        utterance.pitchMultiplier = 1.0

        speakingMessageID = messageID
        synthesizer.speak(utterance)
    }

    func stop() {
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
        speakingMessageID = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Limpia marcas de Markdown para que la lectura suene natural.
    private static func plainSpeechText(from markdown: String) -> String {
        var text = markdown
        // Reemplazar bloques de código por una mención breve
        text = text.replacingOccurrences(
            of: "```[\\s\\S]*?```",
            with: " [bloque de código] ",
            options: .regularExpression
        )
        // Enlaces Markdown [texto](url) -> texto
        text = text.replacingOccurrences(
            of: "\\[([^\\]]+)\\]\\([^\\)]+\\)",
            with: "$1",
            options: .regularExpression
        )
        // Etiquetas HTML <br>
        text = text.replacingOccurrences(
            of: "<br\\s*/?>",
            with: "\n",
            options: [.regularExpression, .caseInsensitive]
        )
        // Encabezados, viñetas, negritas, cursivas y código en línea
        text = text.replacingOccurrences(of: "(?m)^#{1,6}\\s+", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?m)^>\\s?", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "[*_`~]", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "|", with: ", ")
        return text.trimmed
    }

    private static func bestVoice(for text: String) -> AVSpeechSynthesisVoice? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(300)))
        let detected = recognizer.dominantLanguage?.rawValue

        let preferredCode: String
        if let detected {
            preferredCode = detected == "es" ? "es-ES" : detected
        } else {
            preferredCode = Locale.current.language.languageCode?.identifier ?? "es-ES"
        }

        let voices = AVSpeechSynthesisVoice.speechVoices()
        let matching = voices.filter { $0.language.lowercased().hasPrefix(preferredCode.prefix(2).lowercased()) }

        // Priorizar voces de mayor calidad (premium / enhanced) disponibles en el iPhone.
        if let premium = matching.first(where: { $0.quality == .premium }) { return premium }
        if let enhanced = matching.first(where: { $0.quality == .enhanced }) { return enhanced }
        if let fallback = AVSpeechSynthesisVoice(language: preferredCode) { return fallback }
        return AVSpeechSynthesisVoice(language: "es-ES")
    }
}

extension SpeechPlayer: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.speakingMessageID = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            if !synthesizer.isSpeaking {
                self.speakingMessageID = nil
            }
        }
    }
}
