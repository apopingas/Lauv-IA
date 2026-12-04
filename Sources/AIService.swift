import Foundation

// MARK: - Errores

enum AIError: LocalizedError {
    case missingKey(AIProvider)
    case invalidKey(AIProvider)
    case rateLimited(String?)
    case modelNotFound(String, String?)
    case badRequest(String)
    case server(Int, String?)
    case network(URLError)
    case blocked(String)
    case emptyResponse
    case decoding
    case invalidURL

    var errorDescription: String? {
        switch self {
        case .missingKey(let p):
            return "Falta la API Key de \(p.displayName). Añádela en Ajustes."
        case .invalidKey(let p):
            return "La API Key de \(p.displayName) no es válida o no tiene permisos (401/403). Revísala en Ajustes."
        case .rateLimited(let detail):
            return "Cuota o límite de peticiones excedido (429). Espera un momento e inténtalo de nuevo." + Self.suffix(detail)
        case .modelNotFound(let model, let detail):
            return "El modelo «\(model)» no existe, fue retirado o no está disponible con tu clave (404). Pulsa «Cargar modelos disponibles» en Ajustes y elige otro." + Self.suffix(detail)
        case .badRequest(let detail):
            return "Solicitud rechazada por el proveedor: \(detail)"
        case .server(let code, let detail):
            return "El servidor devolvió un error (\(code))." + Self.suffix(detail)
        case .network(let error):
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                return "Sin conexión a Internet. Comprueba tu red e inténtalo de nuevo."
            case .timedOut:
                return "La petición tardó demasiado (timeout). Inténtalo de nuevo."
            default:
                return "Error de red: \(error.localizedDescription)"
            }
        case .blocked(let reason):
            return "El proveedor bloqueó la respuesta (\(reason))."
        case .emptyResponse:
            return "El proveedor devolvió una respuesta vacía."
        case .decoding:
            return "No se pudo interpretar la respuesta del proveedor."
        case .invalidURL:
            return "El nombre del modelo no es válido."
        }
    }

    private static func suffix(_ detail: String?) -> String {
        guard let detail, !detail.isEmpty else { return "" }
        return "\n\(detail)"
    }
}

// MARK: - Servicio

struct AIService: Sendable {
    static let shared = AIService(session: makeSession())

    private let session: URLSession
    private static let temperature = 0.7

    init(session: URLSession) {
        self.session = session
    }

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 120
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    /// Envía el historial reciente y devuelve la respuesta del asistente.
    func reply(history: [ChatMessage], config: AIConfig) async throws -> String {
        let key = config.apiKey.trimmed
        guard !key.isEmpty else { throw AIError.missingKey(config.provider) }

        let turns = Array(history.filter { !$0.isError }.suffix(max(1, config.historyLimit)))

        switch config.provider {
        case .groq:
            return try await groqReply(turns: turns, key: key, config: config)
        case .gemini:
            return try await geminiReply(turns: turns, key: key, config: config)
        }
    }

    // MARK: Groq

    private func groqReply(turns: [ChatMessage], key: String, config: AIConfig) async throws -> String {
        var messages: [GroqMessage] = []
        let system = config.systemPrompt.trimmed
        if !system.isEmpty {
            messages.append(GroqMessage(role: "system", content: system))
        }
        messages += turns.map { GroqMessage(role: $0.role.rawValue, content: $0.text) }

        let body = GroqChatRequest(model: config.model, messages: messages, temperature: Self.temperature)

        guard let url = URL(string: "https://api.groq.com/openai/v1/chat/completions") else {
            throw AIError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)

        let data = try await perform(request, provider: .groq, model: config.model)
        let decoded = try decode(GroqChatResponse.self, from: data)

        guard let text = decoded.choices.first?.message.content?.trimmed, !text.isEmpty else {
            throw AIError.emptyResponse
        }
        return text
    }

    // MARK: Gemini

    private func geminiReply(turns: [ChatMessage], key: String, config: AIConfig) async throws -> String {
        // Gemini usa los roles "user" y "model", y conviene que alternen y empiecen por "user".
        var contents: [GeminiContent] = []
        for turn in turns {
            let role = turn.role == .user ? "user" : "model"
            if let last = contents.last, last.role == role, let previous = last.parts.first?.text {
                contents[contents.count - 1] = GeminiContent(
                    role: role,
                    parts: [GeminiPart(text: previous + "\n\n" + turn.text)]
                )
            } else {
                contents.append(GeminiContent(role: role, parts: [GeminiPart(text: turn.text)]))
            }
        }
        while contents.first?.role == "model" {
            contents.removeFirst()
        }
        guard !contents.isEmpty else { throw AIError.emptyResponse }

        let system = config.systemPrompt.trimmed
        let body = GeminiRequest(
            contents: contents,
            systemInstruction: system.isEmpty ? nil : GeminiContent(role: nil, parts: [GeminiPart(text: system)]),
            generationConfig: GeminiGenerationConfig(temperature: Self.temperature)
        )

        let modelName = config.model.hasPrefix("models/") ? String(config.model.dropFirst("models/".count)) : config.model
        guard
            let encoded = modelName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
            let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(encoded):generateContent")
        else {
            throw AIError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")   // la clave va en cabecera, no en la URL
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)

        let data = try await perform(request, provider: .gemini, model: modelName)
        let decoded = try decode(GeminiResponse.self, from: data)

        if let reason = decoded.promptFeedback?.blockReason {
            throw AIError.blocked(reason)
        }
        guard let candidate = decoded.candidates?.first else {
            throw AIError.emptyResponse
        }
        let text = (candidate.content?.parts ?? []).compactMap { $0.text }.joined().trimmed
        if text.isEmpty {
            if let finish = candidate.finishReason, finish != "STOP" {
                throw AIError.blocked(finish)
            }
            throw AIError.emptyResponse
        }
        return text
    }

    // MARK: Modelos disponibles

    /// Pide al proveedor la lista de modelos de chat disponibles para esta clave.
    func availableModels(provider: AIProvider, key: String) async throws -> [String] {
        let key = key.trimmed
        guard !key.isEmpty else { throw AIError.missingKey(provider) }

        switch provider {
        case .groq:
            guard let url = URL(string: "https://api.groq.com/openai/v1/models") else { throw AIError.invalidURL }
            var request = URLRequest(url: url)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            let data = try await perform(request, provider: .groq, model: "")
            let decoded = try decode(GroqModelsResponse.self, from: data)
            let excluded = ["whisper", "tts", "orpheus", "guard", "embed", "compound"]
            return decoded.data.map { $0.id }
                .filter { id in !excluded.contains { id.lowercased().contains($0) } }
                .sorted()

        case .gemini:
            guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=200") else {
                throw AIError.invalidURL
            }
            var request = URLRequest(url: url)
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            let data = try await perform(request, provider: .gemini, model: "")
            let decoded = try decode(GeminiModelsResponse.self, from: data)
            let excluded = ["image", "tts", "live", "embedding", "robotics", "computer-use", "transcribe", "omni", "veo", "imagen"]
            return (decoded.models ?? [])
                .filter { $0.supportedGenerationMethods?.contains("generateContent") == true }
                .map { $0.name.hasPrefix("models/") ? String($0.name.dropFirst("models/".count)) : $0.name }
                .filter { name in name.hasPrefix("gemini") && !excluded.contains { word in name.contains(word) } }
                .sorted()
        }
    }

    // MARK: Red y errores

    private func perform(_ request: URLRequest, provider: AIProvider, model: String) async throws -> Data {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw AIError.decoding }
            guard (200..<300).contains(http.statusCode) else {
                throw mapError(status: http.statusCode, data: data, provider: provider, model: model)
            }
            return data
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw AIError.network(error)
        }
    }

    private func mapError(status: Int, data: Data, provider: AIProvider, model: String) -> AIError {
        let message = errorMessage(from: data, provider: provider)
        switch status {
        case 401, 403:
            return .invalidKey(provider)
        case 429:
            return .rateLimited(message)
        case 404:
            return .modelNotFound(model, message)
        case 400:
            // Gemini responde 400 (no 401) cuando la clave es inválida.
            if provider == .gemini, let message, message.lowercased().contains("api key") {
                return .invalidKey(provider)
            }
            return .badRequest(message ?? "petición no válida")
        default:
            return .server(status, message)
        }
    }

    private func errorMessage(from data: Data, provider: AIProvider) -> String? {
        let decoder = JSONDecoder()
        switch provider {
        case .groq:
            return (try? decoder.decode(GroqErrorResponse.self, from: data))?.error.message
        case .gemini:
            return (try? decoder.decode(GeminiErrorResponse.self, from: data))?.error.message
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw AIError.decoding
        }
    }
}
