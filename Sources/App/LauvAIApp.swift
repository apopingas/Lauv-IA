import SwiftUI
import SwiftData

@main
struct LauvAIApp: App {
    @StateObject private var settings = SettingsStore()
    @StateObject private var chat = ChatViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(settings)
                .environmentObject(chat)
                .tint(settings.provider.accentColor)
        }
        .modelContainer(for: Conversation.self)
    }
}
