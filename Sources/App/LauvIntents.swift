import Foundation
import AppIntents

/// Enrutador global para acciones disparadas desde Siri, Atajos o el Botón de Acción del iPhone.
@MainActor
final class AppRouter: ObservableObject {
    enum Action: Equatable {
        case openLive
        case newChat
    }

    static let shared = AppRouter()
    @Published var pendingAction: Action?

    private init() {}
}

struct OpenOrionLiveIntent: AppIntent {
    static var title: LocalizedStringResource = "Hablar con Orión"
    static var description = IntentDescription("Abre Lauv AI directamente en una llamada de voz en vivo con Orión.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppRouter.shared.pendingAction = .openLive
        return .result()
    }
}

struct NewChatIntent: AppIntent {
    static var title: LocalizedStringResource = "Nuevo chat en Lauv AI"
    static var description = IntentDescription("Abre Lauv AI listo para empezar una conversación nueva.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppRouter.shared.pendingAction = .newChat
        return .result()
    }
}

struct LauvShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenOrionLiveIntent(),
            phrases: [
                "Hablar con Orión en \(.applicationName)",
                "Llamar a Orión en \(.applicationName)",
                "Abrir voz en \(.applicationName)"
            ],
            shortTitle: "Hablar con Orión",
            systemImageName: "waveform"
        )
        AppShortcut(
            intent: NewChatIntent(),
            phrases: [
                "Nuevo chat en \(.applicationName)",
                "Preguntar a \(.applicationName)"
            ],
            shortTitle: "Nuevo chat",
            systemImageName: "square.and.pencil"
        )
    }
}
