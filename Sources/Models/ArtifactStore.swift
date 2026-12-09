import Foundation
import SwiftUI

/// Elemento visual o interactivo creado por el agente (página HTML, SVG, documento Markdown o código),
/// mostrado como tarjeta en el chat y guardado en la zona de Artifacts.
struct ArtifactItem: Identifiable, Equatable, Codable, Sendable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        case html
        case svg
        case markdown
        case code

        var label: String {
            switch self {
            case .html: return "HTML interactivo"
            case .svg: return "Gráfico SVG"
            case .markdown: return "Documento"
            case .code: return "Código"
            }
        }

        var icon: String {
            switch self {
            case .html: return "globe"
            case .svg: return "paintbrush.pointed.fill"
            case .markdown: return "doc.richtext.fill"
            case .code: return "chevron.left.forwardslash.chevron.right"
            }
        }

        var tint: Color {
            switch self {
            case .html: return .blue
            case .svg: return .purple
            case .markdown: return .orange
            case .code: return .green
            }
        }

        var fileExtension: String {
            switch self {
            case .html: return "html"
            case .svg: return "svg"
            case .markdown: return "md"
            case .code: return "txt"
            }
        }
    }

    var id: UUID
    var title: String
    var kind: Kind
    var content: String
    var summary: String
    var language: String?
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        title: String,
        kind: Kind,
        content: String,
        summary: String = "",
        language: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.content = content
        self.summary = summary
        self.language = language
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// Almacén persistente de Artifacts creados por Lauv.
@MainActor
final class ArtifactStore: ObservableObject {
    static let shared = ArtifactStore()

    private static let storageKey = "lauv.artifacts"

    @Published private(set) var artifacts: [ArtifactItem] = []

    private init() {
        load()
    }

    func upsert(
        id: UUID? = nil,
        title: String,
        kind: ArtifactItem.Kind,
        content: String,
        summary: String = "",
        language: String? = nil
    ) -> ArtifactItem {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = cleanTitle.isEmpty ? "Artifact" : cleanTitle
        let now = Date()

        if let id, let idx = artifacts.firstIndex(where: { $0.id == id }) {
            artifacts[idx].title = finalTitle
            artifacts[idx].kind = kind
            artifacts[idx].content = content
            artifacts[idx].summary = summary
            artifacts[idx].language = language
            artifacts[idx].updatedAt = now
            save()
            return artifacts[idx]
        }

        let item = ArtifactItem(
            title: finalTitle,
            kind: kind,
            content: content,
            summary: summary,
            language: language,
            createdAt: now,
            updatedAt: now
        )
        artifacts.insert(item, at: 0)
        save()
        return item
    }

    func delete(_ item: ArtifactItem) {
        artifacts.removeAll { $0.id == item.id }
        save()
    }

    func clearAll() {
        artifacts.removeAll()
        save()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([ArtifactItem].self, from: data)
        else { return }
        artifacts = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(artifacts) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }
}
