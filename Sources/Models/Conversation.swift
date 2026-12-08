import Foundation
import SwiftData

/// Conversación guardada en disco con SwiftData.
/// Los mensajes se guardan codificados en un único blob (almacenado fuera de la base de datos,
/// porque puede incluir imágenes) y la lista de chats solo lee `title`, `preview` y `updatedAt`.
@Model
final class Conversation {
    var id: UUID
    var title: String
    var preview: String
    var createdAt: Date
    var updatedAt: Date
    var isPinned: Bool = false
    @Attribute(.externalStorage) var payload: Data

    init(title: String, isPinned: Bool = false) {
        self.id = UUID()
        self.title = title
        self.preview = ""
        self.createdAt = Date()
        self.updatedAt = Date()
        self.isPinned = isPinned
        self.payload = Data()
    }

    var messages: [ChatMessage] {
        get { (try? JSONDecoder().decode([ChatMessage].self, from: payload)) ?? [] }
        set { payload = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }
}
