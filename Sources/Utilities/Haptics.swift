import UIKit

/// Retroalimentación háptica sutil. El cambio de proveedor usa `.sensoryFeedback` directamente en ContentView.
@MainActor
enum Haptics {
    /// Al enviar un mensaje.
    static func sendMessage() {
        let generator = UIImpactFeedbackGenerator(style: .soft)
        generator.prepare()
        generator.impactOccurred(intensity: 0.9)
    }

    /// Al llegar el primer fragmento de la respuesta en streaming.
    static func firstChunk() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.5)
    }

    /// Al iniciar una llamada en Orión Live.
    static func callStart() {
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.prepare()
        generator.impactOccurred(intensity: 0.85)
    }

    /// Al colgar una llamada en Orión Live.
    static func callEnd() {
        let generator = UIImpactFeedbackGenerator(style: .rigid)
        generator.prepare()
        generator.impactOccurred(intensity: 0.8)
    }

    /// Al silenciar o reactivar el micrófono.
    static func muteToggle(isMuted: Bool) {
        let generator = UIImpactFeedbackGenerator(style: isMuted ? .medium : .light)
        generator.prepare()
        generator.impactOccurred(intensity: isMuted ? 0.85 : 0.7)
    }
}
