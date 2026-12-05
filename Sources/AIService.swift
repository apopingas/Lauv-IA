import Foundation

// MARK: - Errores

enum AIError: LocalizedError {
    case missingKey(AIProvider)
    case invalidKey(AIProvider)
    case rateLimited(String?)
    case modelNotFound(String, String?)
    case badRequest(String)
    case provider(String?)
    case server(Int, String?)
    case network(URLError)
    case blocked(String)
    case emptyResponse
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
        case .provider(let detail):
            return "El proveedor devolvió un error." + Self.suffix(detail)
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

private enum StreamFormat {
    case openAI   // Groq: SSE compatible con OpenAI
    case gemini   // streamGenerateContent?alt=sse
}

struct AIService: Sendable {
    static let shared = AIService(session: makeSession())

    private let session: URLSession
    private static let temperature = 0.7

    init(session: URLSession) {
        self.session = session
    }

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 120    // tiempo máximo de espera de la respuesta
        configuration.timeoutIntervalForResource = 600
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    // MARK: Respuesta

    /// Envía el historial reciente y devuelve la respuesta completa del asistente.
    func reply(history: [ChatMessage], config: AIConfig) async throws -> String {
        let key = config.apiKey.trimmed
        guard !key.isEmpty else { throw AIError.missingKey(config.provider) }

        let turns = Self.prepareTurns(
            history,
            limit: config.historyLimit,
            allowImages: config.provider.supportsImages
        )
        guard !turns.isEmpty else { throw AIError.emptyResponse }

        let request = try Self.buildRequest(turns: turns, key: key, config: config, stream: false)
        let data = try await perform(request, provider: config.provider, model: Self.geminiModelName(config.model))
        return try Self.extractReply(from: data, provider: config.provider)
    }

    /// Devuelve los fragmentos de texto según llegan (streaming).
    func stream(history: [ChatMessage], config: AIConfig) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let key = config.apiKey.trimmed
                    guard !key.isEmpty else { throw AIError.missingKey(config.provider) }

                    let turns = Self.prepareTurns(
                        history,
                        limit: config.historyLimit,
                        allowImages: config.provider.supportsImages
                    )
                    guard !turns.isEmpty else { throw AIError.emptyResponse }

                    let request = try Self.buildRequest(turns: turns, key: key, config: config, stream: true)
                    let format: StreamFormat = config.provider == .groq ? .openAI : .gemini
                    try await self.consume(request, format: format, config: config) { text in
                        _ = continuation.yield(text)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Genera un título corto para un chat a partir de su primer mensaje (y el inicio de la respuesta).
    /// Es una petición pequeña: no envía imágenes ni el resto del historial.
    func title(userText: String, hasImages: Bool, assistantText: String, config: AIConfig) async throws -> String {
        let cleanUser = userText.trimmed
        let userPart = cleanUser.isEmpty
            ? (hasImages ? "(el usuario adjuntó una imagen sin texto)" : "")
            : String(cleanUser.prefix(400))
        let replyPart = String(
            assistantText
                .replacingOccurrences(of: "*", with: "")
                .replacingOccurrences(of: "#", with: "")
                .trimmed
                .prefix(200)
        )

        let prompt = """
        Genera un título muy corto (máximo 5 palabras) para esta conversación de chat. \
        Debe resumir el tema, estar en el mismo idioma que el usuario, sin comillas, sin punto final y sin emojis. \
        Responde únicamente con el título.

        Primer mensaje del usuario: \(userPart)
        Inicio de la respuesta: \(replyPart)
        """

        let titleConfig = AIConfig(
            provider: config.provider,
            apiKey: config.apiKey,
            model: config.model,
            systemPrompt: "Eres un generador de títulos breves para conversaciones.",
            historyLimit: 1
        )
        let raw = try await reply(history: [ChatMessage(role: .user, text: prompt)], config: titleConfig)
        return Self.cleanTitle(raw)
    }

    private static func cleanTitle(_ raw: String) -> String {
        var title = raw.components(separatedBy: .newlines).first(where: { !$0.trimmed.isEmpty }) ?? ""
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”«»'`*#_ "))
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: ".: ")).trimmed
        title = title.split(separator: " ").prefix(7).joined(separator: " ")
        if title.count > 50 { title = String(title.prefix(50)) + "…" }
        guard let first = title.first else { return "" }
        return first.uppercased() + title.dropFirst()
    }

    // MARK: Preparación del historial

    /// Las imágenes se reenvían solo mientras la conversación siga sobre ellas: en el mensaje donde se
    /// adjuntan y en las siguientes preguntas (`imageContextTurns` turnos). Después se sustituyen por una
    /// nota de texto; el contexto queda guardado en la propia respuesta del asistente.
    private static let imageContextTurns = 4

    /// Quita errores y mensajes vacíos, recorta al límite, exige empezar por "user"
    /// y fusiona turnos consecutivos del mismo rol (Gemini lo requiere).
    private static func prepareTurns(_ history: [ChatMessage], limit: Int, allowImages: Bool) -> [ChatMessage] {
        let cleaned: [ChatMessage] = history.compactMap { message in
            if message.isError { return nil }
            var copy = message
            if !allowImages { copy.images = [] }
            if copy.text.trimmed.isEmpty && copy.images.isEmpty { return nil }
            return copy
        }

        var turns = Array(cleaned.suffix(max(1, limit)))
        while turns.first?.role == .assistant { turns.removeFirst() }

        var merged: [ChatMessage] = []
        for turn in turns {
            if var last = merged.last, last.role == turn.role {
                last.text = [last.text, turn.text].filter { !$0.isEmpty }.joined(separator: "\n\n")
                last.images += turn.images
                merged[merged.count - 1] = last
            } else {
                merged.append(turn)
            }
        }
        return dropStaleImages(merged)
    }

    private static func dropStaleImages(_ turns: [ChatMessage]) -> [ChatMessage] {
        guard let lastImageIndex = turns.lastIndex(where: { !$0.images.isEmpty }) else { return turns }
        let stillActive = turns.count - 1 - lastImageIndex <= imageContextTurns

        var result = turns
        for index in result.indices where !result[index].images.isEmpty {
            if stillActive && index == lastImageIndex { continue }
            let note = "[Se adjuntó una imagen en este mensaje; no se reenvía para ahorrar tokens.]"
            result[index].images = []
            result[index].text = result[index].text.isEmpty ? note : result[index].text + "\n" + note
        }
        return result
    }

    // MARK: Construcción de peticiones

    private static func buildRequest(turns: [ChatMessage], key: String, config: AIConfig, stream: Bool) throws -> URLRequest {
        let system = config.systemPrompt.trimmed

        switch config.provider {
        case .groq:
            var messages: [[String: Any]] = []
            if !system.isEmpty { messages.append(["role": "system", "content": system]) }
            for turn in turns {
                messages.append(["role": turn.role.rawValue, "content": turn.text])
            }
            var body: [String: Any] = [
                "model": config.model,
                "messages": messages,
                "temperature": temperature
            ]
            if stream { body["stream"] = true }
            return try makeRequest(
                url: "https://api.groq.com/openai/v1/chat/completions",
                headers: ["Authorization": "Bearer \(key)"],
                body: body,
                stream: stream
            )

        case .gemini:
            let name = geminiModelName(config.model)
            guard let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
                throw AIError.invalidURL
            }

            let contents: [[String: Any]] = turns.map { turn in
                var parts: [[String: Any]] = []
                for image in turn.images {
                    parts.append(["inlineData": ["mimeType": "image/jpeg", "data": image.base64EncodedString()]])
                }
                if !turn.text.isEmpty { parts.append(["text": turn.text]) }
                return ["role": turn.role == .user ? "user" : "model", "parts": parts]
            }
            var body: [String: Any] = [
                "contents": contents,
                "generationConfig": ["temperature": temperature]
            ]
            if !system.isEmpty { body["systemInstruction"] = ["parts": [["text": system]]] }

            let method = stream ? "streamGenerateContent?alt=sse" : "generateContent"
            return try makeRequest(
                url: "https://generativelanguage.googleapis.com/v1beta/models/\(encoded):\(method)",
                headers: ["x-goog-api-key": key],   // la clave va en cabecera, no en la URL
                body: body,
                stream: stream
            )
        }
    }

    private static func geminiModelName(_ model: String) -> String {
        model.hasPrefix("models/") ? String(model.dropFirst("models/".count)) : model
    }

    private static func makeRequest(url: String, headers: [String: String], body: [String: Any], stream: Bool) throws -> URLRequest {
        guard let url = URL(string: url) else { throw AIError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(stream ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    // MARK: Lectura de la respuesta

    private static func extractReply(from data: Data, provider: AIProvider) throws -> String {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw AIError.emptyResponse
        }
        if let error = json["error"] { throw AIError.provider(message(from: error)) }

        switch provider {
        case .groq:
            let choices = json["choices"] as? [[String: Any]]
            let reply = choices?.first?["message"] as? [String: Any]
            let text = (reply?["content"] as? String)?.trimmed ?? ""
            guard !text.isEmpty else { throw AIError.emptyResponse }
            return text

        case .gemini:
            if let feedback = json["promptFeedback"] as? [String: Any],
               let reason = feedback["blockReason"] as? String {
                throw AIError.blocked(reason)
            }
            guard let candidate = (json["candidates"] as? [[String: Any]])?.first else {
                throw AIError.emptyResponse
            }
            let parts = ((candidate["content"] as? [String: Any])?["parts"] as? [[String: Any]]) ?? []
            let text = parts.compactMap { $0["text"] as? String }.joined().trimmed
            if text.isEmpty {
                if let finish = candidate["finishReason"] as? String, finish != "STOP", finish != "MAX_TOKENS" {
                    throw AIError.blocked(finish)
                }
                throw AIError.emptyResponse
            }
            return text
        }
    }

    // MARK: Lectura del streaming (SSE)

    private func consume(
        _ request: URLRequest,
        format: StreamFormat,
        config: AIConfig,
        onText: @escaping (String) -> Void
    ) async throws {
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw AIError.emptyResponse }

            guard (200..<300).contains(http.statusCode) else {
                var data = Data()
                for try await byte in bytes {
                    data.append(byte)
                    if data.count > 8_000 { break }
                }
                throw Self.mapError(
                    status: http.statusCode,
                    data: data,
                    provider: config.provider,
                    model: Self.geminiModelName(config.model)
                )
            }

            var receivedText = false
            for try await line in bytes.lines {
                try Task.checkCancellation()
                guard line.hasPrefix("data:") else { continue }   // ignora "event:" y comentarios
                let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" { break }
                guard
                    let data = payload.data(using: .utf8),
                    let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                else { continue }

                if let text = try Self.extractStreamText(from: json, format: format), !text.isEmpty {
                    receivedText = true
                    onText(text)
                }
            }
            if !receivedText { throw AIError.emptyResponse }
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw AIError.network(error)
        }
    }

    private static func extractStreamText(from json: [String: Any], format: StreamFormat) throws -> String? {
        switch format {
        case .openAI:
            if let error = json["error"] { throw AIError.provider(message(from: error)) }
            guard
                let choices = json["choices"] as? [[String: Any]],
                let delta = choices.first?["delta"] as? [String: Any]
            else { return nil }
            return delta["content"] as? String

        case .gemini:
            if let error = json["error"] { throw AIError.provider(message(from: error)) }
            if let feedback = json["promptFeedback"] as? [String: Any],
               let reason = feedback["blockReason"] as? String {
                throw AIError.blocked(reason)
            }
            guard let candidate = (json["candidates"] as? [[String: Any]])?.first else { return nil }
            let parts = ((candidate["content"] as? [String: Any])?["parts"] as? [[String: Any]]) ?? []
            let text = parts.compactMap { $0["text"] as? String }.joined()
            if text.isEmpty,
               let finish = candidate["finishReason"] as? String,
               finish != "STOP", finish != "MAX_TOKENS" {
                throw AIError.blocked(finish)
            }
            return text
        }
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
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let items = (json?["data"] as? [[String: Any]]) ?? []
            let excluded = ["whisper", "tts", "orpheus", "guard", "embed", "compound"]
            return items
                .compactMap { $0["id"] as? String }
                .filter { id in !excluded.contains { id.lowercased().contains($0) } }
                .sorted()

        case .gemini:
            guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=200") else {
                throw AIError.invalidURL
            }
            var request = URLRequest(url: url)
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            let data = try await perform(request, provider: .gemini, model: "")
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let items = (json?["models"] as? [[String: Any]]) ?? []
            let excluded = ["image", "tts", "live", "embedding", "robotics", "computer-use", "transcribe", "omni", "veo", "imagen"]
            return items
                .filter { ($0["supportedGenerationMethods"] as? [String])?.contains("generateContent") == true }
                .compactMap { $0["name"] as? String }
                .map { Self.geminiModelName($0) }
                .filter { name in name.hasPrefix("gemini") && !excluded.contains { name.contains($0) } }
                .sorted()
        }
    }

    private func perform(_ request: URLRequest, provider: AIProvider, model: String) async throws -> Data {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw AIError.emptyResponse }
            guard (200..<300).contains(http.statusCode) else {
                throw Self.mapError(status: http.statusCode, data: data, provider: provider, model: model)
            }
            return data
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw AIError.network(error)
        }
    }

    // MARK: Errores HTTP

    private static func message(from value: Any?) -> String? {
        if let text = value as? String { return text }
        if let dict = value as? [String: Any] { return dict["message"] as? String }
        return nil
    }

    private static func mapError(status: Int, data: Data, provider: AIProvider, model: String) -> AIError {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let detail = message(from: json?["error"])

        switch status {
        case 401, 403:
            return .invalidKey(provider)
        case 429:
            return .rateLimited(detail)
        case 404:
            return .modelNotFound(model, detail)
        case 400:
            // Gemini responde 400 (no 401) cuando la clave es inválida.
            if provider == .gemini, let detail, detail.lowercased().contains("api key") {
                return .invalidKey(provider)
            }
            return .badRequest(detail ?? "petición no válida")
        default:
            return .server(status, detail)
        }
    }
}
