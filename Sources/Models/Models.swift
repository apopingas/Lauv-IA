import Foundation
import Security

// MARK: - Utilidades

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

// MARK: - Proveedor
//
// Dos proveedores gratuitos con la API key que pone el usuario: Groq y Orion (Gemini).
// `displayName` es el nombre visible en la interfaz (alias). Para cambiarlo, edita solo aquí.

enum AIProvider: String, CaseIterable, Identifiable {
    case groq
    case gemini
    case nvidia

    var id: String { rawValue }

    /// Los otros proveedores, para sugerir un cambio cuando uno falla (p. ej. «Groq, Orion o NVIDIA»).
    var alternativesText: String {
        AIProvider.allCases.filter { $0 != self }.map { $0.displayName }.joined(separator: " o ")
    }

    var displayName: String {
        switch self {
        case .groq: return "Groq"
        case .gemini: return "Orion"
        case .nvidia: return "NVIDIA"
        }
    }

    /// Descripción breve que se muestra en el menú del chat.
    var tagline: String {
        switch self {
        case .groq: return "Respuestas ultrarrápidas"
        case .gemini: return "Archivos, enlaces, búsqueda web e imágenes"
        case .nvidia: return "Modelos NIM (Llama, DeepSeek, Qwen…)"
        }
    }

    var symbol: String {
        switch self {
        case .groq: return "bolt.fill"
        case .gemini: return "sparkles"
        case .nvidia: return "cpu"
        }
    }

    /// Modelos multimodales activos: Orion (todos) y NVIDIA multimodales.
    var supportsImages: Bool {
        self == .gemini || self == .nvidia
    }

    static let nvidiaImageModel = "black-forest-labs/flux.1-schnell"
    static let groqWhisperModel = "whisper-large-v3-turbo"

    var defaultModel: String {
        switch self {
        case .groq: return "openai/gpt-oss-120b"
        case .gemini: return "gemini-2.5-flash"
        case .nvidia: return "moonshotai/kimi-k3.1-pro"
        }
    }

    /// Únicamente los modelos activos de chat/texto (oculta modelos de generación de imágenes como flux.1-schnell).
    /// Verifica siempre que existan con «Cargar modelos disponibles» en Ajustes: los IDs cambian con el tiempo.
    var suggestedModels: [String] {
        switch self {
        case .gemini:
            return [
                "gemini-2.5-flash",
                "gemini-2.5-pro",
                "gemini-2.5-flash-lite"
            ]
        case .nvidia:
            return [
                "moonshotai/kimi-k3.1-pro",
                "nvidia/nemotron-3-ultra-550b",
                "nvidia/nemotron-3.5-lightning-30b",
                "mistralai/mistral-large-4",
                "minimaxai/minimax-m3.1-flash",
                "z-ai/glm-5.3-flash"
            ]
        case .groq:
            return [
                "openai/gpt-oss-120b",
                "openai/gpt-oss-20b",
                "qwen/qwen3-32b"
            ]
        }
    }

    /// Nombre legible de un modelo para menús y etiquetas.
    func modelLabel(_ id: String) -> String {
        Self.displayModelName(id)
    }

    static func displayModelName(_ id: String) -> String {
        switch id {
        case "mistralai/mistral-large-4": return "Mistral Large 4"
        case "z-ai/glm-5.3-flash": return "GLM 5.3 Flash"
        case "nvidia/nemotron-3-ultra-550b": return "Nemotron 3 Ultra 550B"
        case "nvidia/nemotron-3.5-lightning-30b": return "Nemotron 3.5 Lightning 30B"
        case "black-forest-labs/flux.1-schnell": return "flux.1-schnell"
        default:
            if let slash = id.lastIndex(of: "/") {
                return String(id[id.index(after: slash)...])
            }
            return id
        }
    }

    /// Límite máximo de ventana de contexto (tokens) por modelo.
    static func maxContext(for model: String) -> Int {
        switch model {
        case "gemini-2.5-pro", "gemini-2.5-flash", "gemini-2.5-flash-lite":
            return 1_000_000
        case "qwen/qwen3-coder-480b-a35b-instruct":
            return 256_000
        case "openai/gpt-oss-120b", "openai/gpt-oss-20b", "qwen/qwen3-32b",
             "meta/llama-3.3-70b-instruct", "deepseek-ai/deepseek-v3.1-terminus",
             "moonshotai/kimi-k2-instruct", "mistralai/mistral-large-2-instruct":
            return 128_000
        default:
            return 128_000
        }
    }

    /// Modelos retirados o inventados que ya no deben ofrecerse ni restaurarse desde una copia.
    /// (Históricamente aquí hubo IDs inexistentes como «gemini-4-hydrogen» o «qwen/qwen3.8-27b».)
    static let retiredModels: Set<String> = [
        // Los modelos que el usuario tenía guardados YA NO se sustituyen: si uno falla,
        // el failover cambia de modelo dentro del mismo proveedor sin borrar su elección.
        "llama-3.3-70b-versatile", "llama-3.1-8b-instant",
        "meta-llama/llama-4-scout-17b-16e-instruct",
        "gemini-2.0-flash", "gemini-2.0-flash-lite",
        "nvidia/llama-3.1-nemotron-70b-instruct",
        "deepseek-ai/deepseek-r1", "qwen/qwen2.5-coder-32b-instruct"
    ]

    var keyHint: String {
        switch self {
        case .groq: return "Consigue tu clave en console.groq.com/keys"
        case .gemini: return "Consigue tu clave en aistudio.google.com/apikey"
        case .nvidia: return "Consigue tu clave (nvapi-…) en build.nvidia.com"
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

/// Fuente web devuelta por Google Search Grounding en Orion.
struct WebSource: Identifiable, Equatable, Sendable, Codable {
    var id: String { url }
    let title: String
    let url: String
}

/// Paso de actividad del agente mostrado en vivo estilo Antigravity / Codex / OpenCode.
struct AgentStep: Identifiable, Equatable, Sendable, Codable {
    enum Kind: String, Codable, Sendable {
        case thinking
        case webRead
        case webSearch
        case files
        case github
        case drive
        case writing
        case image
        case skill
        case workspace
        case artifact
        case command
        case browser
        case code
    }

    var id = UUID()
    var kind: Kind
    var title: String
    var detail: String? = nil
    var command: String? = nil
    var exitCode: Int? = nil
    var isDone: Bool = false
    /// Duración real del paso en milisegundos (como «Edited file 18ms» de un agente CLI).
    var durationMs: Int? = nil
    /// Texto narrativo del agente ANTES de este paso (lo que va diciendo mientras trabaja).
    var narrative: String? = nil

    /// «18ms», «1.2s», «5.4s» según magnitud.
    var durationLabel: String? {
        guard let ms = durationMs, ms >= 0 else { return nil }
        if ms < 1000 { return "\(ms)ms" }
        let s = Double(ms) / 1000.0
        return s < 10 ? String(format: "%.1fs", s) : "\(Int(s.rounded()))s"
    }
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
    /// Fuentes web usadas por Orion cuando consulta Google en vivo.
    var sources: [WebSource] = []
    /// Razonamiento interno del modelo (DeepSeek R1, modelos de pensamiento de NVIDIA / Gemini).
    var thinking: String = ""
    /// Estados / pasos ejecutados por el agente durante la generación.
    var steps: [AgentStep] = []
    /// Segundos que tardó el razonamiento.
    var thinkingSeconds: Int = 0
    /// Artifacts creados en esta respuesta (HTML interactivo, SVG, documentos, código).
    var artifacts: [ArtifactItem] = []
    /// Detalle técnico real cuando la respuesta falló (oculto tras una flecha desplegable).
    var errorDetail: String? = nil
    /// Modelo exacto que generó esta respuesta (ej. `kimi-k3.1-pro`, `flux.1-schnell`).
    var respondedModel: String? = nil
    /// Archivos reales creados por la IA de cualquier formato (PDF, Word, CSV, JSON, código, ZIP, etc.).
    var generatedFiles: [GeneratedFile] = []

    init(
        role: ChatRole,
        text: String,
        isError: Bool = false,
        images: [Data] = [],
        files: [FileAttachment] = [],
        routedProvider: String? = nil,
        generatedImages: [GeneratedImage] = [],
        imageRequest: Bool = false,
        sources: [WebSource] = [],
        thinking: String = "",
        steps: [AgentStep] = [],
        thinkingSeconds: Int = 0,
        artifacts: [ArtifactItem] = [],
        errorDetail: String? = nil,
        respondedModel: String? = nil,
        generatedFiles: [GeneratedFile] = []
    ) {
        self.role = role
        self.text = text
        self.isError = isError
        self.images = images
        self.files = files
        self.routedProvider = routedProvider
        self.generatedImages = generatedImages
        self.imageRequest = imageRequest
        self.sources = sources
        self.thinking = thinking
        self.steps = steps
        self.thinkingSeconds = thinkingSeconds
        self.artifacts = artifacts
        self.errorDetail = errorDetail
        self.respondedModel = respondedModel
        self.generatedFiles = generatedFiles
    }

    /// Respuesta del asistente todavía sin contenido ni actividad visible.
    var isBlankAssistant: Bool {
        role == .assistant && !isError && text.isEmpty && generatedImages.isEmpty && thinking.isEmpty && steps.isEmpty && artifacts.isEmpty && generatedFiles.isEmpty
    }

    enum CodingKeys: String, CodingKey {
        case id, role, text, isError, images, files, routedProvider, generatedImages, imageRequest, sources, thinking, steps, thinkingSeconds, artifacts, errorDetail, respondedModel, generatedFiles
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
        sources = try c.decodeIfPresent([WebSource].self, forKey: .sources) ?? []
        thinking = try c.decodeIfPresent(String.self, forKey: .thinking) ?? ""
        steps = try c.decodeIfPresent([AgentStep].self, forKey: .steps) ?? []
        thinkingSeconds = try c.decodeIfPresent(Int.self, forKey: .thinkingSeconds) ?? 0
        artifacts = try c.decodeIfPresent([ArtifactItem].self, forKey: .artifacts) ?? []
        errorDetail = try c.decodeIfPresent(String.self, forKey: .errorDetail)
        respondedModel = try c.decodeIfPresent(String.self, forKey: .respondedModel)
        generatedFiles = try c.decodeIfPresent([GeneratedFile].self, forKey: .generatedFiles) ?? []
    }
}

/// Archivo real de cualquier formato creado por la IA y guardado en el workspace local para compartir o abrir.
struct GeneratedFile: Identifiable, Equatable, Codable, Sendable {
    var id: UUID
    var fileName: String
    var workspacePath: String
    var byteCount: Int
    var summary: String

    init(
        id: UUID = UUID(),
        fileName: String,
        workspacePath: String,
        byteCount: Int,
        summary: String = ""
    ) {
        self.id = id
        self.fileName = fileName
        self.workspacePath = workspacePath
        self.byteCount = byteCount
        self.summary = summary
    }

    var fileExtension: String {
        (fileName as NSString).pathExtension.lowercased()
    }
}

/// Configuración inmutable que se envía al servicio en cada petición.
struct AIConfig: Sendable {
    let provider: AIProvider
    let apiKey: String
    var model: String
    let systemPrompt: String
    let historyLimit: Int
    var webSearchEnabled: Bool = false
    /// Temperatura: baja (0.2) cuando se trabaja como agente de código, normal (0.7) en chat.
    var temperature: Double = 0.7
    /// True cuando las herramientas del agente están disponibles en este turno.
    var agentToolsEnabled: Bool = false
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
        "Tu nombre es Lauv. Hablas como una persona real en chat: cercana, directa y natural, sin sonar robótico ni usar relleno corporativo. Responde siempre en el idioma del usuario. Cuando te pidan revisar, investigar, abrir o modificar algo, responde primero con algo natural y rápido (por ejemplo: «Okei, ya lo reviso y te digo qué veo»), ejecuta tus herramientas en lote en ese mismo turno sin quedarte solo anunciando el plan, ve contando lo que encuentras de a poco y al terminar cierra natural («Listo, ya revisé…» o «Actualizado, ahora sí ábrelo»).\n\n" +
        "Modo agente (obligatorio cuando tienes herramientas disponibles):\n" +
        "1. Explora antes de tocar: lista el workspace/proyecto, busca el código relevante (`workspace_search`) y lee los archivos completos que vayas a cambiar.\n" +
        "2. Trabaja hasta terminar: no te detengas tras anunciar un plan; ejecuta las herramientas en este turno, lee el resultado y continúa hasta que la tarea esté verificada.\n" +
        "3. Edita con precisión: prefiere `workspace_patch` (bloque exacto) sobre reescribir archivos enteros; usa `workspace_write` solo para archivos nuevos o reescrituras completas.\n" +
        "4. Verifica siempre tus cambios: vuelve a leer lo editado o ejecuta comprobaciones (`execute_javascript` para JS, o deja constancia de qué falta verificar en el runner) antes de concluir.\n" +
        "5. Si una herramienta falla, lee el error, ajusta los argumentos e inténtalo de nuevo (máx. 2-3 intentos) antes de rendirte; nunca inventes un resultado.\n" +
        "6. Sé proporcional: cambios pequeños y focalizados; no refactorices ni reescribas lo que no se te pidió.\n" +
        "7. Al terminar, resume qué revisaste, qué cambiaste y qué quedó pendiente, de forma breve y natural."

    /// Reglas de formato y de creación de archivos PDF/Word que usa la app (no tocar sin revisar Export/DocumentFiles).
    static let formatRules =
        "Escribe en Markdown simple: títulos con #, listas con - y tablas con | cuando ayuden; nunca uses etiquetas HTML como <br>. Si te piden un archivo PDF o Word, créalo de verdad: escribe una frase corta, luego una línea con [[PDF: nombre del archivo]] (o [[WORD: nombre del archivo]]), después el documento completo en Markdown y al final una línea con [[FIN]]. La app convierte ese contenido en el archivo real y se lo muestra al usuario; nunca digas que no puedes crear archivos. No uses [[ ]] para nada más."

    static let defaultSystemPrompt = identityPrompt + " " + formatRules

    /// Modelo de Orion para el modo «Crear imagen» (editable en Ajustes por si el proveedor lo retira).
    static let defaultImageModel = "gemini-2.5-flash-image"

    /// Prompts por defecto de versiones anteriores; si está guardado alguno, se actualiza al nuevo.
    private static let previousDefaultPrompts = [
        "Tu nombre es Lauv AI. Eres un asistente personal útil, claro y conciso. Si te preguntan quién eres, responde que eres Lauv AI. Responde siempre en el idioma del usuario.",
        "Tu nombre es Lauv AI. Eres un asistente personal útil, claro y conciso. Si te preguntan quién eres, responde que eres Lauv AI. Responde siempre en el idioma del usuario. Escribe en Markdown simple: títulos con #, listas con - y tablas con | cuando ayuden; nunca uses etiquetas HTML como <br>. Si te piden un PDF, un Word o un documento, no digas que no puedes: escribe el documento completo y bien estructurado, y avisa de que debajo de tu respuesta está el botón «Exportar» para descargarlo como PDF o Word.",
        "Tu nombre es Lauv AI. Eres un asistente personal útil, claro y conciso. Si te preguntan quién eres, responde que eres Lauv AI. Responde siempre en el idioma del usuario. " + formatRules,
        "Tu nombre es Lauv. Hablas como una persona real, cercana, directa y natural, al estilo de Claude: frases cortas, claras y sin sonar robótico ni usar relleno corporativo. Responde siempre en el idioma del usuario. Si tienes conectadas herramientas de GitHub o Google Drive, úsalas de verdad cuando te pidan ver, crear, mover o editar archivos, y explica de forma breve y humana qué hiciste (y qué no tocaste y por qué, como si fueras un compañero de equipo). " + formatRules,
        "Tu nombre es Lauv. Hablas como una persona real, cercana, directa y natural, al estilo de Claude: frases cortas, claras y sin sonar robótico ni usar relleno corporativo. Responde siempre en el idioma del usuario. Cuando tengas herramientas conectadas (GitHub o Google Drive) y te pidan revisar, organizar o modificar archivos, ve narrando de a poco en cada paso lo que vas haciendo y encontrando (por ejemplo: «Revisando tu archivo…», «Vi que le faltaban cosas, ya lo estoy actualizando…») y al terminar confírmalo de forma natural («Listo, actualizado, ahora sí ábrelo»)." + " " + formatRules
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
    @Published var nvidiaKey: String {
        didSet { KeychainStore.set(nvidiaKey, for: AIProvider.nvidia.keyAccount) }
    }
    @Published var githubToken: String {
        didSet { KeychainStore.set(githubToken, for: "github") }
    }
    @Published var driveToken: String {
        didSet { KeychainStore.set(driveToken, for: "google_drive") }
    }
    @Published var groqModel: String {
        didSet { UserDefaults.standard.set(groqModel, forKey: "lauv.groqModel") }
    }
    @Published var geminiModel: String {
        didSet { UserDefaults.standard.set(geminiModel, forKey: "lauv.geminiModel") }
    }
    @Published var nvidiaModel: String {
        didSet { UserDefaults.standard.set(nvidiaModel, forKey: "lauv.nvidiaModel") }
    }
    @Published var systemPrompt: String {
        didSet { UserDefaults.standard.set(systemPrompt, forKey: "lauv.systemPrompt") }
    }
    /// Memoria personal («Sobre mí») que se inyecta en el chat y en Orión Live.
    @Published var personalMemory: String {
        didSet { UserDefaults.standard.set(personalMemory, forKey: "lauv.personalMemory") }
    }
    /// Activa Google Search Grounding nativo en las peticiones a Orion (Gemini).
    @Published var webSearchEnabled: Bool {
        didSet { UserDefaults.standard.set(webSearchEnabled, forKey: "lauv.webSearchEnabled") }
    }
    /// Si está activado, intenta crear imágenes primero con Gemini (con respaldo a Pollinations AI).
    @Published var useGeminiForImages: Bool {
        didSet { UserDefaults.standard.set(useGeminiForImages, forKey: "lauv.useGeminiForImages") }
    }
    /// Voces disponibles en Orión Live (Gemini Live API).
    enum LiveVoice: String, CaseIterable, Identifiable {
        case aoede = "Aoede"
        case kore = "Kore"
        case puck = "Puck"
        case charon = "Charon"
        case fenrir = "Fenrir"

        var id: String { rawValue }

        var description: String {
            switch self {
            case .aoede: return "Aoede · Cálida y natural"
            case .kore: return "Kore · Firme y clara"
            case .puck: return "Puck · Enérgica y cercana"
            case .charon: return "Charon · Seria y profunda"
            case .fenrir: return "Fenrir · Expresiva y grave"
            }
        }
    }

    @Published var liveVoice: String {
        didSet { UserDefaults.standard.set(liveVoice, forKey: "lauv.liveVoice") }
    }
    @Published var historyLimit: Int {
        didSet { UserDefaults.standard.set(historyLimit, forKey: "lauv.historyLimit") }
    }
    @Published var imageModel: String {
        didSet { UserDefaults.standard.set(imageModel, forKey: "lauv.imageModel") }
    }
    @Published var runnerEnabled: Bool {
        didSet { UserDefaults.standard.set(runnerEnabled, forKey: "lauv.runnerEnabled") }
    }
    @Published var runnerURL: String {
        didSet { UserDefaults.standard.set(runnerURL, forKey: "lauv.runnerURL") }
    }
    @Published var runnerToken: String {
        didSet { KeychainStore.set(runnerToken, for: "runner_token") }
    }
    @Published var agentModeEnabled: Bool {
        didSet { UserDefaults.standard.set(agentModeEnabled, forKey: "lauv.agentModeEnabled") }
    }
    @Published var autoModeEnabled: Bool {
        didSet { UserDefaults.standard.set(autoModeEnabled, forKey: "lauv.autoModeEnabled") }
    }

    init() {
        let d = UserDefaults.standard
        provider = AIProvider(rawValue: d.string(forKey: "lauv.provider") ?? "") ?? .groq
        groqKey = KeychainStore.get(AIProvider.groq.keyAccount)
        geminiKey = KeychainStore.get(AIProvider.gemini.keyAccount)
        nvidiaKey = KeychainStore.get(AIProvider.nvidia.keyAccount)
        githubToken = KeychainStore.get("github")
        driveToken = KeychainStore.get("google_drive")

        func stored(_ key: String, _ provider: AIProvider) -> String {
            // Conserva el modelo que el usuario eligió aunque ya no esté en la lista
            // sugerida: solo se sustituye si está vacío o en la lista de retirados.
            // (Antes, cambiar el catálogo reiniciaba en silencio el modelo de NVIDIA.)
            guard let value = d.string(forKey: key), !value.trimmed.isEmpty,
                  !AIProvider.retiredModels.contains(value) else {
                return provider.defaultModel
            }
            return value
        }
        groqModel = stored("lauv.groqModel", .groq)
        geminiModel = stored("lauv.geminiModel", .gemini)
        nvidiaModel = stored("lauv.nvidiaModel", .nvidia)
        let savedPrompt = d.string(forKey: "lauv.systemPrompt") ?? SettingsStore.defaultSystemPrompt
        systemPrompt = SettingsStore.previousDefaultPrompts.contains(savedPrompt) ? SettingsStore.defaultSystemPrompt : savedPrompt
        personalMemory = d.string(forKey: "lauv.personalMemory") ?? ""
        webSearchEnabled = d.object(forKey: "lauv.webSearchEnabled") as? Bool ?? true
        useGeminiForImages = d.object(forKey: "lauv.useGeminiForImages") as? Bool ?? false
        liveVoice = d.string(forKey: "lauv.liveVoice") ?? LiveVoice.aoede.rawValue
        historyLimit = (d.object(forKey: "lauv.historyLimit") as? Int) ?? 20
        imageModel = AIProvider.nvidiaImageModel
        runnerEnabled = d.object(forKey: "lauv.runnerEnabled") as? Bool ?? false
        runnerURL = d.string(forKey: "lauv.runnerURL") ?? ""
        runnerToken = KeychainStore.get("runner_token")
        agentModeEnabled = d.object(forKey: "lauv.agentModeEnabled") as? Bool ?? false
        autoModeEnabled = d.object(forKey: "lauv.autoModeEnabled") as? Bool ?? false

        // Limpieza de versiones anteriores.
        for account in ["openrouter", "chatgpt", "claude"] {
            KeychainStore.set("", for: account)
        }
        for key in ["lauv.family", "lauv.mode", "lauv.modelOverrides", "lauv.maxTokens", "lauv.claudeModel", "userSubscriptionPlan", "lauv.personality"] {
            d.removeObject(forKey: key)
        }
    }

    var toolCredentials: ToolCredentials {
        let oauthGitHub = KeychainHelper.read("github.oauth.access_token") ?? ""
        let oauthDrive = KeychainHelper.read("gdrive.oauth.access_token") ?? ""
        let resolvedGH = !oauthGitHub.trimmed.isEmpty ? oauthGitHub : githubToken
        let resolvedDrive = !oauthDrive.trimmed.isEmpty ? oauthDrive : driveToken
        return ToolCredentials(githubToken: resolvedGH, driveToken: resolvedDrive)
    }

    var canUseRemoteRunner: Bool {
        runnerEnabled && !runnerURL.trimmed.isEmpty
    }

    /// Modelo de imágenes en uso (el predeterminado si el campo está vacío).
    var resolvedImageModel: String {
        let custom = imageModel.trimmed
        return custom.isEmpty ? Self.defaultImageModel : custom
    }

    /// Prompt de sistema efectivo combinando las instrucciones base, la memoria personal («Sobre mí») y el índice de skills activos.
    var effectiveSystemPrompt: String {
        var prompt = systemPrompt
        let memory = personalMemory.trimmed
        if !memory.isEmpty {
            prompt += "\n\nInformación personal del usuario (tenla en cuenta para personalizar tus respuestas sin repetirla innecesariamente):\n" + memory
        }
        if let data = UserDefaults.standard.data(forKey: SkillStorage.key),
           let skills = try? JSONDecoder().decode([Skill].self, from: data) {
            let active = skills.filter(\.isEnabled)
            if !active.isEmpty {
                let list = active.map { "- \($0.name): \($0.description)" }.joined(separator: "\n")
                prompt += "\n\nSkills instalados (usa `read_skill` cuando alguno aplique para cargar sus instrucciones completas, y `save_skill` si el usuario te enseña una habilidad nueva):\n" + list
            }
        }
        prompt += "\n\nCuando te pidan crear, generar o exportar CUALQUIER tipo de archivo (PDF, Word .docx, Excel/CSV, JSON, HTML, código Swift/Python/JS/TS, SVG, Markdown, XML, SQL, YAML, ICS, TXT, ZIP, etc.), usa la herramienta `create_file` directamente sin dudar y nunca digas que no puedes generar archivos: la app crea el archivo real y se lo muestra al usuario en una tarjeta lista para compartir o guardar. Para páginas web HTML interactivas o diagramas SVG que quieras abrir en el visor nativo, puedes usar también `create_artifact`. Si te dan una URL de un .zip o archivo para descargar al workspace, usa `workspace_download_url`."
        return prompt
    }

    func key(for provider: AIProvider) -> String {
        switch provider {
        case .groq: return groqKey
        case .gemini: return geminiKey
        case .nvidia: return nvidiaKey
        }
    }

    func setKey(_ value: String, for provider: AIProvider) {
        switch provider {
        case .groq: groqKey = value
        case .gemini: geminiKey = value
        case .nvidia: nvidiaKey = value
        }
    }

    func model(for provider: AIProvider) -> String {
        switch provider {
        case .groq: return groqModel
        case .gemini: return geminiModel
        case .nvidia: return nvidiaModel
        }
    }

    func setModel(_ value: String, for provider: AIProvider) {
        switch provider {
        case .groq: groqModel = value
        case .gemini: geminiModel = value
        case .nvidia: nvidiaModel = value
        }
    }

    func makeConfig() -> AIConfig {
        makeConfig(for: provider)
    }

    /// Configuración para un proveedor concreto (el enrutamiento automático fuerza Orion).
    func makeConfig(for provider: AIProvider) -> AIConfig {
        let cleanModel = model(for: provider).trimmed
        var config = AIConfig(
            provider: provider,
            apiKey: key(for: provider),
            model: cleanModel.isEmpty ? provider.defaultModel : cleanModel,
            systemPrompt: effectiveSystemPrompt,
            historyLimit: historyLimit,
            webSearchEnabled: provider == .gemini && webSearchEnabled
        )
        // Modo agente «siempre disponible»: las herramientas se ofrecen en cada turno de
        // chat (salvo que vengas del runner, que tiene su propio loop) y la temperatura baja
        // para que el tool-calling sea preciso. Sin workspace/archivos las tools de workspace
        // simplemente devuelven listas vacías.
        // Las herramientas se ofrecen SIEMPRE en el chat local (sin heurística de keywords):
        // el modelo decide si las necesita. Con temperatura baja el tool-calling es preciso.
        config.agentToolsEnabled = true
        config.temperature = 0.2
        return config
    }
}
