import Foundation
import SwiftData

/// Exporta e importa un respaldo completo (.json) del historial de conversaciones y la memoria personal.
enum BackupManager {
    struct BackupFile: Codable {
        var version: Int = 1
        var exportedAt: Date = Date()
        var personalMemory: String
        var systemPrompt: String
        var conversations: [BackupConversation]
    }

    struct BackupConversation: Codable {
        var id: UUID
        var title: String
        var preview: String
        var createdAt: Date
        var updatedAt: Date
        var isPinned: Bool
        var messages: [ChatMessage]
    }

    /// Genera un archivo `.json` temporal listo para compartir o guardar en Archivos/iCloud.
    @MainActor
    static func export(context: ModelContext, settings: SettingsStore) throws -> URL {
        let descriptor = FetchDescriptor<Conversation>(sortBy: [SortDescriptor(\.updatedAt, order: .reverse)])
        let conversations = (try? context.fetch(descriptor)) ?? []

        let items = conversations.map { c in
            BackupConversation(
                id: c.id,
                title: c.title,
                preview: c.preview,
                createdAt: c.createdAt,
                updatedAt: c.updatedAt,
                isPinned: c.isPinned,
                messages: c.messages
            )
        }

        let backup = BackupFile(
            personalMemory: settings.personalMemory,
            systemPrompt: settings.systemPrompt,
            conversations: items
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(backup)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let fileName = "LauvAI-Respaldo-\(formatter.string(from: Date())).json"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Importa conversaciones (sin duplicar las existentes) y restaura la memoria personal si viene en el respaldo.
    @MainActor
    static func importBackup(from url: URL, into context: ModelContext, settings: SettingsStore) throws -> String {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing { url.stopAccessingSecurityScopedResource() }
        }

        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(BackupFile.self, from: data)

        let existing = (try? context.fetch(FetchDescriptor<Conversation>())) ?? []
        let existingIDs = Set(existing.map { $0.id })

        var importedCount = 0
        for item in backup.conversations where !existingIDs.contains(item.id) {
            let conversation = Conversation(title: item.title, isPinned: item.isPinned)
            conversation.id = item.id
            conversation.preview = item.preview
            conversation.createdAt = item.createdAt
            conversation.updatedAt = item.updatedAt
            conversation.messages = item.messages
            context.insert(conversation)
            importedCount += 1
        }
        try context.save()

        if !backup.personalMemory.trimmed.isEmpty {
            settings.personalMemory = backup.personalMemory
        }

        if importedCount == 0 {
            return "Respaldo leído: todos los chats ya existían (memoria actualizada)."
        }
        return "Se importaron \(importedCount) chat\(importedCount == 1 ? "" : "s") correctamente."
    }
}
