import Foundation
import Security

// MARK: - Utilidades

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

// MARK: - Familias de modelo y alias
//
// REGLA: los nombres comerciales (Gemini, ChatGPT, Claude) NUNCA se muestran en la UI.
// Este es el ÚNICO sitio donde se define el alias visible y el identificador real de cada API.
// Para cambiar un alias o actualizar un modelo, edita solo este enum.

enum ModelFamily: String, CaseIterable, Identifiable {
    case gemini
    case chatgpt
    case claude

    var id: String { rawValue }

    /// Alias visible en la interfaz.
    var alias: String {
        switch self {
        case .gemini: return "Orion"
        case .chatgpt: return "Lyra"
        case .claude: return "Cignus"
        }
    }

    var symbol: String {
        switch self {
        case .gemini: return "sparkles"
        case .chatgpt: return "waveform.circle.fill"
        case .claude: return "moon.stars.fill"
        }
    }

    /// Identificador cuando se usa OpenRouter.
    var openRouterModelID: String {
        switch self {
        case .gemini: return "google/gemini-3.8-flash"
        case .chatgpt: return "openai/gpt-4o"
        case .claude: return "anthropic/claude-sonnet-4.6"
        }
    }

    /// Identificador cuando se usa la API directa del fabricante.
    var directModelID: String {
        switch self {
        case .gemini: return "gemini-3.8-flash"
        case .chatgpt: return "gpt-4o"
        case .claude: return "claude-sonnet-4-6"
        }
    }

    var keyHint: String {
        switch self {
        case .gemini: return "Consigue tu clave en aistudio.google.com/apikey"
        case .chatgpt: return "Consigue tu clave en platform.openai.com/api-keys"
        case .claude: return "Consigue tu clave en console.anthropic.com/settings/keys"
        }
    }

    /// Cuenta del Llavero.
    var keyAccount: String { rawValue }
}

enum ConnectionMode: String, CaseIterable, Identifiable {
    case openRouter
    case direct

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openRouter: return "OpenRouter"
        case .direct: return "Claves directas"
        }
    }

    var shortName: String {
        switch self {
        case .openRouter: return "OpenRouter"
        case .direct: return "Directo"
        }
    }
}

// MARK: - Mensajes

enum ChatRole: String, Codable {
    case user
    case assistant
}

struct ChatMessage: Identifiable, Equatable, Sendable, Codable {
    var id = UUID()
    let role: ChatRole
    var text: String
    var isError = false
    /// Imágenes adjuntas (JPEG ya reducido).
    var images: [Data] = []

    init(role: ChatRole, text: String, isError: Bool = false, images: [Data] = []) {
        self.role = role
        self.text = text
        self.isError = isError
        self.images = images
    }

    enum CodingKeys: String, CodingKey { case id, role, text, isError, images }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        role = try c.decode(ChatRole.self, forKey: .role)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        isError = try c.decodeIfPresent(Bool.self, forKey: .isError) ?? false
        images = try c.decodeIfPresent([Data].self, forKey: .images) ?? []
    }
}

/// Configuración inmutable que se envía al servicio en cada petición.
struct AIConfig: Sendable {
    let family: ModelFamily
    let mode: ConnectionMode
    let apiKey: String
    let model: String
    let systemPrompt: String
    let historyLimit: Int
    let maxTokens: Int

    /// Nombre que se usa en los mensajes de error (nunca el nombre comercial).
    var keyLabel: String {
        mode == .openRouter ? "OpenRouter" : family.alias
    }
}

// MARK: - Keychain

/// Guarda las API keys en el Llavero. Si el sideloader elimina los entitlements
/// (errSecMissingEntitlement), se usa UserDefaults como último recurso.
enum KeychainStore {
    private static let service = "com.lauv.app.apikeys"
    private static let fallbackPrefix = "lauv.fallback."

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
        "Tu nombre es Lauv AI. Eres un asistente personal útil, claro y conciso. Si te preguntan quién eres, responde que eres Lauv AI. Responde siempre en el idioma del usuario."

    private static let openRouterAccount = "openrouter"

    @Published var family: ModelFamily {
        didSet { UserDefaults.standard.set(family.rawValue, forKey: "lauv.family") }
    }
    @Published var mode: ConnectionMode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "lauv.mode") }
    }
    @Published var openRouterKey: String {
        didSet { KeychainStore.set(openRouterKey, for: Self.openRouterAccount) }
    }
    @Published var geminiKey: String {
        didSet { KeychainStore.set(geminiKey, for: ModelFamily.gemini.keyAccount) }
    }
    @Published var chatgptKey: String {
        didSet { KeychainStore.set(chatgptKey, for: ModelFamily.chatgpt.keyAccount) }
    }
    @Published var claudeKey: String {
        didSet { KeychainStore.set(claudeKey, for: ModelFamily.claude.keyAccount) }
    }
    /// Identificador personalizado por modo+familia. Vacío = usar el predeterminado del catálogo.
    @Published var modelOverrides: [String: String] {
        didSet { UserDefaults.standard.set(modelOverrides, forKey: "lauv.modelOverrides") }
    }
    @Published var systemPrompt: String {
        didSet { UserDefaults.standard.set(systemPrompt, forKey: "lauv.systemPrompt") }
    }
    @Published var historyLimit: Int {
        didSet { UserDefaults.standard.set(historyLimit, forKey: "lauv.historyLimit") }
    }
    /// Longitud máxima de cada respuesta. Un valor explícito evita que OpenRouter reserve
    /// saldo para el máximo del modelo (hasta 65 536 tokens) y rechace la petición.
    @Published var maxTokens: Int {
        didSet { UserDefaults.standard.set(maxTokens, forKey: "lauv.maxTokens") }
    }

    init() {
        let d = UserDefaults.standard
        family = ModelFamily(rawValue: d.string(forKey: "lauv.family") ?? "") ?? .gemini
        mode = ConnectionMode(rawValue: d.string(forKey: "lauv.mode") ?? "") ?? .openRouter
        openRouterKey = KeychainStore.get(Self.openRouterAccount)
        geminiKey = KeychainStore.get(ModelFamily.gemini.keyAccount)
        chatgptKey = KeychainStore.get(ModelFamily.chatgpt.keyAccount)
        claudeKey = KeychainStore.get(ModelFamily.claude.keyAccount)
        modelOverrides = (d.dictionary(forKey: "lauv.modelOverrides") as? [String: String]) ?? [:]
        systemPrompt = d.string(forKey: "lauv.systemPrompt") ?? SettingsStore.defaultSystemPrompt
        historyLimit = (d.object(forKey: "lauv.historyLimit") as? Int) ?? 20
        maxTokens = (d.object(forKey: "lauv.maxTokens") as? Int) ?? 4096
    }

    func key(for family: ModelFamily) -> String {
        switch family {
        case .gemini: return geminiKey
        case .chatgpt: return chatgptKey
        case .claude: return claudeKey
        }
    }

    func setKey(_ value: String, for family: ModelFamily) {
        switch family {
        case .gemini: geminiKey = value
        case .chatgpt: chatgptKey = value
        case .claude: claudeKey = value
        }
    }

    func overrideKey(for family: ModelFamily) -> String {
        "\(mode.rawValue).\(family.rawValue)"
    }

    func modelOverride(for family: ModelFamily) -> String {
        modelOverrides[overrideKey(for: family)] ?? ""
    }

    func setModelOverride(_ value: String, for family: ModelFamily) {
        modelOverrides[overrideKey(for: family)] = value
    }

    func makeConfig() -> AIConfig {
        let key = mode == .openRouter ? openRouterKey : key(for: family)
        let custom = modelOverride(for: family).trimmed
        let fallback = mode == .openRouter ? family.openRouterModelID : family.directModelID
        return AIConfig(
            family: family,
            mode: mode,
            apiKey: key,
            model: custom.isEmpty ? fallback : custom,
            systemPrompt: systemPrompt,
            historyLimit: historyLimit,
            maxTokens: maxTokens
        )
    }
}
