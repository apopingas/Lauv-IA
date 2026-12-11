import Foundation

/// Skill reutilizable compatible con `SKILL.md` de Claude / Antigravity.
struct Skill: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var description: String
    var instructions: String
    var isEnabled: Bool = true
    var updatedAt: Date = Date()

    /// Interpreta un archivo `SKILL.md` (con o sin frontmatter YAML `---`).
    static func parseMarkdown(_ raw: String, fallbackName: String = "skill-personalizado") -> Skill {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n").trimmed
        var name = fallbackName
        var description = ""
        var body = normalized

        if normalized.hasPrefix("---") {
            let lines = normalized.components(separatedBy: "\n")
            if let endIndex = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
                let headerLines = lines[1..<endIndex]
                for line in headerLines {
                    let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                    guard parts.count == 2 else { continue }
                    let key = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
                    var value = parts[1].trimmingCharacters(in: .whitespaces)
                    value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                    if key == "name", !value.isEmpty { name = value }
                    if key == "description", !value.isEmpty { description = value }
                }
                body = lines[(endIndex + 1)...].joined(separator: "\n").trimmed
            }
        }

        if description.isEmpty {
            let firstLine = body
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "#* ")) }
                .first(where: { !$0.isEmpty }) ?? "Instrucciones personalizadas"
            description = String(firstLine.prefix(120))
        }

        return Skill(name: sanitizeName(name), description: description, instructions: body)
    }

    func toMarkdown() -> String {
        """
        ---
        name: \(name)
        description: \(description)
        ---

        \(instructions)
        """
    }

    static func sanitizeName(_ raw: String) -> String {
        let lower = raw.trimmed.lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: ".md", with: "")
        let allowed = lower.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return allowed.isEmpty ? "skill" : allowed
    }
}

/// Clave única de persistencia de Skills. Todos los lectores (prompt, agente) deben usarla.
enum SkillStorage {
    static let key = "lauv.installedSkills"
    /// Clave antigua que leían por error el prompt y el agente; se migra en `SkillStore.init`.
    static let legacyKey = "lauv.skills"
}

/// Almacén persistente de Skills instalados (accesible desde Ajustes y desde el bucle de agente).
@MainActor
final class SkillStore: ObservableObject {
    static let shared = SkillStore()

    private let storageKey = SkillStorage.key

    @Published var skills: [Skill] = [] {
        didSet { save() }
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([Skill].self, from: data) {
            skills = decoded
        } else if let data = UserDefaults.standard.data(forKey: SkillStorage.legacyKey),
                  let decoded = try? JSONDecoder().decode([Skill].self, from: data) {
            // Migración: antes se guardaba en una clave y se leía de otra.
            skills = decoded
            if let migrated = try? JSONEncoder().encode(decoded) {
                UserDefaults.standard.set(migrated, forKey: storageKey)
            }
            UserDefaults.standard.removeObject(forKey: SkillStorage.legacyKey)
        } else {
            skills = []
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(skills) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    var activeSkills: [Skill] {
        skills.filter { $0.isEnabled }
    }

    /// Bloque compacto para el system prompt (carga bajo demanda igual que Claude).
    var promptIndexBlock: String? {
        let active = activeSkills
        guard !active.isEmpty else { return nil }
        let lines = active.map { "- `\($0.name)`: \($0.description)" }.joined(separator: "\n")
        return """
        Skills disponibles (usa `read_skill(name)` para cargar las instrucciones completas antes de ejecutar una tarea que coincida, y usa `save_skill` si el usuario te enseña un flujo nuevo para recordarlo):
        \(lines)
        """
    }

    func find(named rawName: String) -> Skill? {
        let target = Skill.sanitizeName(rawName)
        return skills.first {
            Skill.sanitizeName($0.name) == target || $0.name.localizedCaseInsensitiveCompare(rawName.trimmed) == .orderedSame
        }
    }

    func upsert(name: String, description: String, instructions: String) -> Skill {
        let cleanName = Skill.sanitizeName(name)
        if let index = skills.firstIndex(where: { Skill.sanitizeName($0.name) == cleanName }) {
            skills[index].name = cleanName
            skills[index].description = description.trimmed
            skills[index].instructions = instructions.trimmed
            skills[index].isEnabled = true
            skills[index].updatedAt = Date()
            return skills[index]
        } else {
            let skill = Skill(
                name: cleanName,
                description: description.trimmed,
                instructions: instructions.trimmed
            )
            skills.append(skill)
            return skill
        }
    }

    func importMarkdown(_ raw: String, fileName: String? = nil) -> Skill {
        let fallback = fileName.map { Skill.sanitizeName($0) } ?? "skill-importado"
        let parsed = Skill.parseMarkdown(raw, fallbackName: fallback)
        return upsert(name: parsed.name, description: parsed.description, instructions: parsed.instructions)
    }

    func delete(id: UUID) {
        skills.removeAll { $0.id == id }
    }
}
