import Foundation
import Security

// MARK: - Utilidades

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

// MARK: - Proveedor

enum AIProvider: String, CaseIterable, Identifiable {
    case groq
    case gemini

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .groq: return "Groq"
        case .gemini: return "Google Gemini"
        }
    }

    var defaultModel: String {
        switch self {
        case .groq: return "llama-3.3-70b-versatile"
        case .gemini: return "gemini-2.5-flash"
        }
    }

    var suggestedModels: [String] {
        switch self {
        case .groq: return ["llama-3.3-70b-versatile", "llama-3.1-8b-instant"]
        case .gemini: return ["gemini-2.5-flash", "gemini-2.5-flash-lite", "gemini-2.5-pro"]
        }
    }

    var keyHint: String {
        switch self {
        case .groq: return "Consigue tu clave en console.groq.com/keys"
        case .gemini: return "Consigue tu clave en aistudio.google.com/apikey"
        }
    }
}

// MARK: - Mensajes de la UI

enum ChatRole: String {
    case user
    case assistant
}

struct ChatMessage: Identifiable, Equatable, Sendable {
    let id = UUID()
    let role: ChatRole
    var text: String
    var isError = false
}

/// Configuración inmutable que se envía al servicio en cada petición.
struct AIConfig: Sendable {
    let provider: AIProvider
    let apiKey: String
    let model: String
    let systemPrompt: String
    let historyLimit: Int
}

// MARK: - DTOs Groq (API compatible con OpenAI)

struct GroqMessage: Codable {
    let role: String      // "system" | "user" | "assistant"
    let content: String
}

struct GroqChatRequest: Encodable {
    let model: String
    let messages: [GroqMessage]
    let temperature: Double
}

struct GroqChatResponse: Decodable {
    struct Choice: Decodable {
        struct Message: Decodable {
            let content: String?
        }
        let message: Message
        let finishReason: String?
    }
    let choices: [Choice]
}

struct GroqErrorResponse: Decodable {
    struct Detail: Decodable {
        let message: String?
        let type: String?
    }
    let error: Detail
}

// MARK: - DTOs Gemini (REST nativo generateContent)

struct GeminiPart: Codable {
    let text: String?
}

struct GeminiContent: Codable {
    let role: String?     // "user" | "model" (omitido en systemInstruction)
    let parts: [GeminiPart]
}

struct GeminiGenerationConfig: Encodable {
    let temperature: Double
}

struct GeminiRequest: Encodable {
    let contents: [GeminiContent]
    let systemInstruction: GeminiContent?
    let generationConfig: GeminiGenerationConfig
}

struct GeminiResponse: Decodable {
    struct Candidate: Decodable {
        let content: GeminiContent?
        let finishReason: String?
    }
    struct PromptFeedback: Decodable {
        let blockReason: String?
    }
    let candidates: [Candidate]?
    let promptFeedback: PromptFeedback?
}

struct GeminiErrorResponse: Decodable {
    struct Detail: Decodable {
        let code: Int?
        let message: String?
        let status: String?
    }
    let error: Detail
}

// MARK: - Keychain

/// Guarda las API keys en el Llavero. Si el sideloader elimina los entitlements
/// (errSecMissingEntitlement), se usa UserDefaults como último recurso para que la app siga funcionando.
enum KeychainStore {
    private static let service = "com.miia.app.apikeys"
    private static let fallbackPrefix = "miia.fallback."

    private static func baseQuery(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    static func get(_ account: String) -> String {
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)

        if status == errSecSuccess, let data = item as? Data, let value = String(data: data, encoding: .utf8) {
            return value
        }
        if status == errSecMissingEntitlement {
            return UserDefaults.standard.string(forKey: fallbackPrefix + account) ?? ""
        }
        return ""
    }

    static func set(_ value: String, for account: String) {
        let query = baseQuery(account)

        if value.isEmpty {
            SecItemDelete(query as CFDictionary)
            UserDefaults.standard.removeObject(forKey: fallbackPrefix + account)
            return
        }

        let data = Data(value.utf8)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)

        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(add as CFDictionary, nil)
        }

        if status == errSecMissingEntitlement {
            UserDefaults.standard.set(value, forKey: fallbackPrefix + account)
        }
    }
}

// MARK: - Ajustes persistentes

final class SettingsStore: ObservableObject {
    static let defaultSystemPrompt =
        "Eres Mi IA, un asistente útil, claro y conciso. Responde siempre en el idioma del usuario."

    @Published var provider: AIProvider {
        didSet { UserDefaults.standard.set(provider.rawValue, forKey: "miia.provider") }
    }
    @Published var groqKey: String {
        didSet { KeychainStore.set(groqKey, for: "groq") }
    }
    @Published var geminiKey: String {
        didSet { KeychainStore.set(geminiKey, for: "gemini") }
    }
    @Published var groqModel: String {
        didSet { UserDefaults.standard.set(groqModel, forKey: "miia.groqModel") }
    }
    @Published var geminiModel: String {
        didSet { UserDefaults.standard.set(geminiModel, forKey: "miia.geminiModel") }
    }
    @Published var systemPrompt: String {
        didSet { UserDefaults.standard.set(systemPrompt, forKey: "miia.systemPrompt") }
    }
    @Published var historyLimit: Int {
        didSet { UserDefaults.standard.set(historyLimit, forKey: "miia.historyLimit") }
    }

    init() {
        let d = UserDefaults.standard
        provider = AIProvider(rawValue: d.string(forKey: "miia.provider") ?? "") ?? .groq
        groqKey = KeychainStore.get("groq")
        geminiKey = KeychainStore.get("gemini")
        groqModel = d.string(forKey: "miia.groqModel") ?? AIProvider.groq.defaultModel
        geminiModel = d.string(forKey: "miia.geminiModel") ?? AIProvider.gemini.defaultModel
        systemPrompt = d.string(forKey: "miia.systemPrompt") ?? SettingsStore.defaultSystemPrompt
        historyLimit = (d.object(forKey: "miia.historyLimit") as? Int) ?? 20
    }

    func makeConfig() -> AIConfig {
        let key: String
        let model: String
        switch provider {
        case .groq:
            key = groqKey
            model = groqModel
        case .gemini:
            key = geminiKey
            model = geminiModel
        }
        let cleanModel = model.trimmed
        return AIConfig(
            provider: provider,
            apiKey: key,
            model: cleanModel.isEmpty ? provider.defaultModel : cleanModel,
            systemPrompt: systemPrompt,
            historyLimit: historyLimit
        )
    }
}
