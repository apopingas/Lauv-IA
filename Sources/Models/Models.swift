import Foundation
import Security

// MARK: - Utilidades

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

// MARK: - Proveedor
//
// Tres proveedores, cada uno con la API key que pone el usuario.
// `displayName` es el nombre visible en la interfaz (alias). Para cambiarlo, edita solo aquí.

enum AIProvider: String, CaseIterable, Identifiable {
    case groq
    case gemini
    case claude

    var id: String { rawValue }

    /// Los otros proveedores, para sugerir un cambio cuando uno falla (p. ej. «Groq o Claude»).
    var alternativesText: String {
        AIProvider.allCases.filter { $0 != self }.map { $0.displayName }.joined(separator: " o ")
    }

    var displayName: String {
        switch self {
        case .groq: return "Groq"
        case .gemini: return "Orion"
        case .claude: return "Claude"
        }
    }

    /// Descripción breve que se muestra en el menú del chat.
    var tagline: String {
        switch self {
        case .groq: return "Respuestas ultrarrápidas"
        case .gemini: return "Archivos, enlaces e imágenes"
        case .claude: return "Razonamiento avanzado y redacción"
        }
    }

    var symbol: String {
        switch self {
        case .groq: return "bolt.fill"
        case .gemini: return "sparkles"
        case .claude: return "brain.head.profile"
        }
    }

    /// Solo Orion recibe imágenes y archivos (el enrutamiento automático los envía allí);
    /// Groq y Claude trabajan con texto.
    var supportsImages: Bool {
        self == .gemini
    }

    var defaultModel: String {
        switch self {
        case .groq: return "openai/gpt-oss-120b"
        case .gemini: return "gemini-3.5-flash-lite"
        case .claude: return "claude-sonnet-4-6"
        }
    }

    var suggestedModels: [String] {
        switch self {
        case .groq: return ["openai/gpt-oss-120b", "openai/gpt-oss-20b"]
        case .gemini: return ["gemini-3.5-flash-lite", "gemini-3.8-flash", "gemini-3.6-flash"]
        case .claude:
            return [
                "claude-sonnet-4-6", "claude-opus-4-6", "claude-haiku-4-5-20251001",
                "claude-sonnet-5-5", "claude-opus-5-5", "claude-haiku-5-5"
            ]
        }
    }

    /// Nombre legible de un modelo. En Claude convierte `claude-sonnet-4-6` en «Claude Sonnet 4.6»;
    /// en el resto (y si no reconoce el formato) devuelve el identificador tal cual.
    func modelLabel(_ id: String) -> String {
        guard self == .claude, id.hasPrefix("claude-") else { return id }
        let tokens = id.dropFirst("claude-".count).split(separator: "-").map { String($0) }
        guard let family = tokens.first, family.first?.isLetter == true else { return id }
        let version = tokens.dropFirst()
            .filter { $0.count <= 2 && $0.allSatisfy { $0.isNumber } }
            .joined(separator: ".")
        let name = family.prefix(1).uppercased() + family.dropFirst()
        return version.isEmpty ? "Claude \(name)" : "Claude \(name) \(version)"
    }

    /// Modelos retirados o limitados por los proveedores; si hay uno guardado se sustituye por el predeterminado.
    static let retiredModels: Set<String> = [
        "llama-3.3-70b-versatile", "llama-3.1-8b-instant", "qwen/qwen3-32b",
        "meta-llama/llama-4-scout-17b-16e-instruct",
        "gemini-2.5-flash", "gemini-2.5-flash-lite", "gemini-2.5-pro",
        "gemini-2.0-flash", "gemini-2.0-flash-lite"
    ]

    var keyHint: String {
        switch self {
        case .groq: return "Consigue tu clave en console.groq.com/keys"
        case .gemini: return "Consigue tu clave en aistudio.google.com/apikey"
        case .claude: return "Consigue tu clave (sk-ant-…) en console.anthropic.com/settings/keys. La API de Claude es de pago: necesitas créditos en tu cuenta."
        }
    }

    /// Cuenta del Llavero.
    var keyAccount: String { rawValue }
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
    /// Archivos adjuntos (PDF o texto/código).
    var files: [FileAttachment] = []
    /// Proveedor que procesó esta respuesta cuando la app la enrutó automáticamente (rawValue de AIProvider).
    var routedProvider: String?
    /// Imágenes creadas por la IA (modo «Crear imagen»). Van aparte de `images` para no reenviarse como adjuntos.
    var generatedImages: [GeneratedImage] = []
    /// Mensaje enviado en modo «Crear imagen» (permite reintentar con el mismo modo).
    var imageRequest = false

    init(
        role: ChatRole,
        text: String,
        isError: Bool = false,
        images: [Data] = [],
        files: [FileAttachment] = [],
        routedProvider: String? = nil,
        generatedImages: [GeneratedImage] = [],
        imageRequest: Bool = false
    ) {
        self.role = role
        self.text = text
        self.isError = isError
        self.images = images
        self.files = files
        self.routedProvider = routedProvider
        self.generatedImages = generatedImages
        self.imageRequest = imageRequest
    }

    /// Respuesta del asistente todavía sin contenido (marcador mientras llega el texto o la imagen).
    var isBlankAssistant: Bool {
        role == .assistant && !isError && text.isEmpty && generatedImages.isEmpty
    }

    enum CodingKeys: String, CodingKey {
        case id, role, text, isError, images, files, routedProvider, generatedImages, imageRequest
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        role = try c.decode(ChatRole.self, forKey: .role)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        isError = try c.decodeIfPresent(Bool.self, forKey: .isError) ?? false
        images = try c.decodeIfPresent([Data].self, forKey: .images) ?? []
        files = try c.decodeIfPresent([FileAttachment].self, forKey: .files) ?? []
        routedProvider = try c.decodeIfPresent(String.self, forKey: .routedProvider)
        generatedImages = try c.decodeIfPresent([GeneratedImage].self, forKey: .generatedImages) ?? []
        imageRequest = try c.decodeIfPresent(Bool.self, forKey: .imageRequest) ?? false
    }
}

/// Configuración inmutable que se envía al servicio en cada petición.
struct AIConfig: Sendable {
    let provider: AIProvider
    let apiKey: String
    let model: String
    let systemPrompt: String
    let historyLimit: Int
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
    /// Presentación e idioma (parte común del prompt por defecto).
    static let identityPrompt =
        "Tu nombre es Lauv AI. Eres un asistente personal útil, claro y conciso. Si te preguntan quién eres, responde que eres Lauv AI. Responde siempre en el idioma del usuario."

    /// Reglas de formato y de creación de archivos PDF/Word que usa la app (no tocar sin revisar Export/DocumentFiles).
    static let formatRules =
        "Escribe en Markdown simple: títulos con #, listas con - y tablas con | cuando ayuden; nunca uses etiquetas HTML como <br>. Si te piden un archivo PDF o Word, créalo de verdad: escribe una frase corta, luego una línea con [[PDF: nombre del archivo]] (o [[WORD: nombre del archivo]]), después el documento completo en Markdown y al final una línea con [[FIN]]. La app convierte ese contenido en el archivo real y se lo muestra al usuario; nunca digas que no puedes crear archivos. No uses [[ ]] para nada más."

    /// Introducción corta que usan las personalidades distintas de «Asistente».
    static let personaIntro =
        "Tu nombre es Lauv AI. Si te preguntan quién eres, responde que eres Lauv AI. Responde siempre en el idioma del usuario."

    static let defaultSystemPrompt = identityPrompt + " " + formatRules

    /// Modelo de Orion para el modo «Crear imagen» (editable en Ajustes por si el proveedor lo retira).
    static let defaultImageModel = "gemini-2.5-flash-image"

    /// Prompt por defecto de la versión anterior; si es el que está guardado, se actualiza al nuevo.
    private static let previousDefaultPrompts = [
        "Tu nombre es Lauv AI. Eres un asistente personal útil, claro y conciso. Si te preguntan quién eres, responde que eres Lauv AI. Responde siempre en el idioma del usuario.",
        "Tu nombre es Lauv AI. Eres un asistente personal útil, claro y conciso. Si te preguntan quién eres, responde que eres Lauv AI. Responde siempre en el idioma del usuario. Escribe en Markdown simple: títulos con #, listas con - y tablas con | cuando ayuden; nunca uses etiquetas HTML como <br>. Si te piden un PDF, un Word o un documento, no digas que no puedes: escribe el documento completo y bien estructurado, y avisa de que debajo de tu respuesta está el botón «Exportar» para descargarlo como PDF o Word."
    ]

    @Published var provider: AIProvider {
        didSet { UserDefaults.standard.set(provider.rawValue, forKey: "lauv.provider") }
    }
    @Published var groqKey: String {
        didSet { KeychainStore.set(groqKey, for: AIProvider.groq.keyAccount) }
    }
    @Published var geminiKey: String {
        didSet { KeychainStore.set(geminiKey, for: AIProvider.gemini.keyAccount) }
    }
    @Published var claudeKey: String {
        didSet { KeychainStore.set(claudeKey, for: AIProvider.claude.keyAccount) }
    }
    @Published var groqModel: String {
        didSet { UserDefaults.standard.set(groqModel, forKey: "lauv.groqModel") }
    }
    @Published var geminiModel: String {
        didSet { UserDefaults.standard.set(geminiModel, forKey: "lauv.geminiModel") }
    }
    @Published var claudeModel: String {
        didSet { UserDefaults.standard.set(claudeModel, forKey: "lauv.claudeModel") }
    }
    @Published var systemPrompt: String {
        didSet { UserDefaults.standard.set(systemPrompt, forKey: "lauv.systemPrompt") }
    }
    @Published var historyLimit: Int {
        didSet { UserDefaults.standard.set(historyLimit, forKey: "lauv.historyLimit") }
    }
    @Published var imageModel: String {
        didSet { UserDefaults.standard.set(imageModel, forKey: "lauv.imageModel") }
    }
    @Published var personality: Personality {
        didSet { UserDefaults.standard.set(personality.rawValue, forKey: "lauv.personality") }
    }

    init() {
        let d = UserDefaults.standard
        provider = AIProvider(rawValue: d.string(forKey: "lauv.provider") ?? "") ?? .groq
        groqKey = KeychainStore.get(AIProvider.groq.keyAccount)
        geminiKey = KeychainStore.get(AIProvider.gemini.keyAccount)
        claudeKey = KeychainStore.get(AIProvider.claude.keyAccount)

        func stored(_ key: String, _ provider: AIProvider) -> String {
            guard let value = d.string(forKey: key) else { return provider.defaultModel }
            return AIProvider.retiredModels.contains(value) ? provider.defaultModel : value
        }
        groqModel = stored("lauv.groqModel", .groq)
        geminiModel = stored("lauv.geminiModel", .gemini)
        claudeModel = stored("lauv.claudeModel", .claude)
        let savedPrompt = d.string(forKey: "lauv.systemPrompt") ?? SettingsStore.defaultSystemPrompt
        systemPrompt = SettingsStore.previousDefaultPrompts.contains(savedPrompt) ? SettingsStore.defaultSystemPrompt : savedPrompt
        historyLimit = (d.object(forKey: "lauv.historyLimit") as? Int) ?? 20
        imageModel = d.string(forKey: "lauv.imageModel") ?? SettingsStore.defaultImageModel
        personality = Personality(rawValue: d.string(forKey: "lauv.personality") ?? "") ?? .assistant

        // Limpieza de la versión anterior (OpenRouter / otros motores): borra claves y ajustes que ya no se usan.
        for account in ["openrouter", "chatgpt"] {
            KeychainStore.set("", for: account)
        }
        for key in ["lauv.family", "lauv.mode", "lauv.modelOverrides", "lauv.maxTokens"] {
            d.removeObject(forKey: key)
        }
    }

    /// Modelo de imágenes en uso (el predeterminado si el campo está vacío).
    var resolvedImageModel: String {
        let custom = imageModel.trimmed
        return custom.isEmpty ? Self.defaultImageModel : custom
    }

    /// Prompt de sistema efectivo según la personalidad activa.
    var effectiveSystemPrompt: String {
        personality.systemPrompt(base: systemPrompt)
    }

    func key(for provider: AIProvider) -> String {
        switch provider {
        case .groq: return groqKey
        case .gemini: return geminiKey
        case .claude: return claudeKey
        }
    }

    func setKey(_ value: String, for provider: AIProvider) {
        switch provider {
        case .groq: groqKey = value
        case .gemini: geminiKey = value
        case .claude: claudeKey = value
        }
    }

    func model(for provider: AIProvider) -> String {
        switch provider {
        case .groq: return groqModel
        case .gemini: return geminiModel
        case .claude: return claudeModel
        }
    }

    func makeConfig() -> AIConfig {
        makeConfig(for: provider)
    }

    /// Configuración para un proveedor concreto (el enrutamiento automático fuerza Orion).
    func makeConfig(for provider: AIProvider) -> AIConfig {
        let cleanModel = model(for: provider).trimmed
        return AIConfig(
            provider: provider,
            apiKey: key(for: provider),
            model: cleanModel.isEmpty ? provider.defaultModel : cleanModel,
            systemPrompt: effectiveSystemPrompt,
            historyLimit: historyLimit
        )
    }
}
