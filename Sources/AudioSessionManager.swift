import Foundation
import AVFoundation

/// Base para la futura conversación de voz en tiempo real (WebSocket / WebRTC).
///
/// Para que la llamada siga activa con la app minimizada hacen falta tres cosas, ya preparadas:
///  1. `UIBackgroundModes = audio` en Info.plist.
///  2. `AVAudioSession` en categoría `.playAndRecord` (este gestor).
///  3. Un `AVAudioEngine` activo (captura + reproducción) mientras dure la llamada.
///
/// Aún no está conectado a ninguna pantalla: se usará en la fase de voz en tiempo real.
final class AudioSessionManager {
    static let shared = AudioSessionManager()

    private var observer: NSObjectProtocol?

    private init() {}

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    /// Configura la sesión para voz bidireccional (altavoz + Bluetooth + cancelación de eco).
    func activateForVoiceConversation() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playAndRecord,
            mode: .voiceChat,
            options: [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP]
        )
        try session.setActive(true)
    }

    func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        stopObservingInterruptions()
    }

    /// Avisa cuando iOS interrumpe el audio (llamada entrante, Siri…) y cuándo se puede reanudar.
    func observeInterruptions(onBegan: @escaping () -> Void, onEnded: @escaping (_ shouldResume: Bool) -> Void) {
        stopObservingInterruptions()
        observer = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { notification in
            guard
                let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                let type = AVAudioSession.InterruptionType(rawValue: raw)
            else { return }

            switch type {
            case .began:
                onBegan()
            case .ended:
                let optionsRaw = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
                onEnded(options.contains(.shouldResume))
            @unknown default:
                break
            }
        }
    }

    private func stopObservingInterruptions() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }
}
