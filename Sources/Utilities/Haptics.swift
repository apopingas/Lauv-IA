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
}
