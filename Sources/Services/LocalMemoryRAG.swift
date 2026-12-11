import Foundation
import SwiftData
import NaturalLanguage

/// Búsqueda semántica local entre conversaciones pasadas usando Apple NaturalLanguage + palabras clave.
/// 100% en el dispositivo, sin enviar datos a ningún servidor de embeddings.
@MainActor
final class LocalMemoryRAG {
    static let shared = LocalMemoryRAG()

    private weak var context: ModelContext?
    private let embedding: NLEmbedding?

    private init() {
        self.embedding = NLEmbedding.sentenceEmbedding(for: .spanish)
            ?? NLEmbedding.sentenceEmbedding(for: .english)
    }

    func attach(_ context: ModelContext) {
        self.context = context
    }

    func searchSessions(query: String, currentSessionID: UUID? = nil, limit: Int = 5) -> [[String: Any]] {
        guard let context else { return [] }
        let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanQuery.isEmpty else { return [] }

        let descriptor = FetchDescriptor<Conversation>(
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
        )
        guard let conversations = try? context.fetch(descriptor) else { return [] }

        let queryTokens = Set(
            cleanQuery.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { $0.count >= 2 }
        )
        let queryVec = embedding?.vector(for: cleanQuery)

        var scored: [(score: Double, conv: Conversation, snippet: String)] = []

        for conv in conversations {
            if let currentSessionID, conv.id == currentSessionID { continue }
            let msgs = conv.messages
            let fullText = ([conv.title] + msgs.map(\.text)).joined(separator: "\n")
            guard !fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }

            var score = 0.0
            // Vector sobre título + primeros mensajes + últimos mensajes (antes solo los
            // primeros 600 caracteres: los chats largos quedaban mal representados).
            if let qVec = queryVec {
                var samples: [String] = []
                samples.append(conv.title)
                samples.append(contentsOf: msgs.prefix(3).map(\.text))
                samples.append(contentsOf: msgs.suffix(3).map(\.text))
                let sampleText = samples.joined(separator: "\n")
                if let cVec = embedding?.vector(for: String(sampleText.prefix(2_500))) {
                    score += cosineSimilarity(qVec, cVec) * 0.7
                }
            }

            let lower = fullText.lowercased()
            if !queryTokens.isEmpty {
                let hits = queryTokens.filter { lower.contains($0) }.count
                score += (Double(hits) / Double(queryTokens.count)) * 0.6
            }

            if score > 0.12 {
                let snippet = bestSnippet(in: msgs, queryTokens: queryTokens, fallback: conv.preview)
                scored.append((score, conv, snippet))
            }
        }

        scored.sort { $0.score > $1.score }
        return scored.prefix(max(1, min(limit, 10))).map { entry in
            [
                "session_id": entry.conv.id.uuidString,
                "title": entry.conv.title,
                "score": round(entry.score * 100) / 100,
                "snippet": entry.snippet,
                "updated_at": ISO8601DateFormatter().string(from: entry.conv.updatedAt)
            ]
        }
    }

    func recallSession(sessionID: String, limit: Int = 12) -> [String: Any] {
        guard let context, let uuid = UUID(uuidString: sessionID.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return ["error": "ID de sesión inválido."]
        }
        let descriptor = FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.id == uuid }
        )
        guard let conv = (try? context.fetch(descriptor))?.first else {
            return ["error": "Sesión no encontrada."]
        }

        let msgs = conv.messages.suffix(max(1, min(limit, 30))).map { msg in
            [
                "role": msg.role.rawValue,
                "text": String(msg.text.prefix(1_500))
            ]
        }
        return [
            "session_id": conv.id.uuidString,
            "title": conv.title,
            "messages": msgs
        ]
    }

    private func bestSnippet(in messages: [ChatMessage], queryTokens: Set<String>, fallback: String) -> String {
        for msg in messages.reversed() {
            let lower = msg.text.lowercased()
            if queryTokens.contains(where: { lower.contains($0) }) {
                return String(msg.text.prefix(240))
            }
        }
        return String(fallback.prefix(240))
    }

    private func cosineSimilarity(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot = 0.0, normA = 0.0, normB = 0.0
        for i in a.indices {
            dot += a[i] * b[i]
            normA += a[i] * a[i]
            normB += b[i] * b[i]
        }
        let denom = sqrt(normA) * sqrt(normB)
        return denom > 0 ? dot / denom : 0
    }
}
