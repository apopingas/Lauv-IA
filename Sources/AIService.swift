import Foundation

// MARK: - Errores

enum AIError: LocalizedError {
    case missingKey(String)
    case invalidKey(String)
    case rateLimited(String?)
    case modelNotFound(String?)
    case badRequest(String)
    case insufficientCredits(afford: Int?, detail: String?)
    case provider(String?)
    case server(Int, String?)
    case network(URLError)
    case blocked(String)
    case emptyResponse
    case invalidURL

    var errorDescription: String? {
        switch self {
        case .missingKey(let label):
            return "Falta la clave de \(label). Añádela en Ajustes."
        case .invalidKey(let label):
            return "La clave de \(label) no es válida o no tiene permisos (401/403). Revísala en Ajustes."
        case .rateLimited(let detail):
            return "Cuota o límite de peticiones excedido (429). Espera un momento e inténtalo de nuevo." + Self.suffix(detail)
        case .modelNotFound(let detail):
            return "Este modelo no existe, fue retirado o no está disponible con tu clave (404). Puedes indicar otro identificador en Ajustes › Avanzado." + Self.suffix(detail)
        case .badRequest(let detail):
            return "Solicitud rechazada: \(detail)"
        case .insufficientCredits(let afford, _):
            var text = "Saldo insuficiente en tu cuenta. Recarga créditos o reduce la longitud de respuesta en Ajustes."
            if let afford { text += "\nCon tu saldo actual solo puedes pedir respuestas de hasta \(afford) tokens." }
            return text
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
            return "La respuesta fue bloqueada (\(reason))."
        case .emptyResponse:
            return "Se recibió una respuesta vacía."
        case .invalidURL:
            return "El identificador del modelo no es válido."
        }
    }

    private static func suffix(_ detail: String?) -> String {
        guard let detail, !detail.isEmpty else { return "" }
        return "\n\(detail)"
    }
}

// MARK: - Servicio

private enum StreamFormat {
    case openAI      // OpenRouter y API directa de Lyra: SSE compatible con OpenAI
    case anthropic   // API directa de Cignus
    case gemini      // API directa de Orion (streamGenerateContent?alt=sse)
}

struct AIService: Sendable {
    static let shared = AIService(session: makeSession())

    private let session: URLSession

    init(session: URLSession) {
        self.session = session
    }

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60     // tiempo máximo SIN recibir datos
        configuration.timeoutIntervalForResource = 600
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    // MARK: API pública

    /// Devuelve los fragmentos de texto según llegan (streaming token a token).
    func stream(history: [ChatMessage], config: AIConfig) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let key = config.apiKey.trimmed
                    guard !key.isEmpty else { throw AIError.missingKey(config.keyLabel) }

                    let turns = Self.prepareTurns(history, limit: config.historyLimit)
                    guard !turns.isEmpty else { throw AIError.emptyResponse }

                    var maxTokens = max(256, config.maxTokens)
                    var retried = false
                    while true {
                        do {
                            let (request, format) = try Self.buildRequest(
                                turns: turns, key: key, config: config, maxTokens: maxTokens
                            )
                            try await self.consume(request, format: format, config: config) { text in
                                _ = continuation.yield(text)
                            }
                            break
                        } catch let error as AIError {
                            // Saldo justo: reintenta una vez con el máximo que el proveedor dice que puedes pagar.
                            if case .insufficientCredits(let affordable, _) = error,
                               !retried, let afford = affordable, afford >= 256 {
                                retried = true
                                maxTokens = max(256, afford - 64)
                                continue
                            }
                            throw error
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Preparación del historial

    /// Quita errores y mensajes vacíos, recorta al límite, exige empezar por "user"
    /// y fusiona turnos consecutivos del mismo rol (Cignus y Orion lo requieren).
    private static func prepareTurns(_ history: [ChatMessage], limit: Int) -> [ChatMessage] {
        let usable = history.filter { message in
            !message.isError && !(message.text.trimmed.isEmpty && message.images.isEmpty)
        }
        var turns = Array(usable.suffix(max(1, limit)))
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
        return merged
    }

    // MARK: Construcción de peticiones

    private static func buildRequest(turns: [ChatMessage], key: String, config: AIConfig, maxTokens: Int) throws -> (URLRequest, StreamFormat) {
        let system = config.systemPrompt.trimmed

        switch (config.mode, config.family) {
        case (.openRouter, _):
            let request = try makeRequest(
                url: "https://openrouter.ai/api/v1/chat/completions",
                headers: [
                    "Authorization": "Bearer \(key)",
                    "X-Title": "Lauv AI"
                ],
                body: openAIBody(turns: turns, system: system, model: config.model, maxTokens: maxTokens)
            )
            return (request, .openAI)

        case (.direct, .chatgpt):
            let request = try makeRequest(
                url: "https://api.openai.com/v1/chat/completions",
                headers: ["Authorization": "Bearer \(key)"],
                body: openAIBody(turns: turns, system: system, model: config.model, maxTokens: maxTokens)
            )
            return (request, .openAI)

        case (.direct, .claude):
            let request = try makeRequest(
                url: "https://api.anthropic.com/v1/messages",
                headers: ["x-api-key": key, "anthropic-version": "2023-06-01"],
                body: anthropicBody(turns: turns, system: system, model: config.model, maxTokens: maxTokens)
            )
            return (request, .anthropic)

        case (.direct, .gemini):
            let name = config.model.hasPrefix("models/") ? String(config.model.dropFirst("models/".count)) : config.model
            guard let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
                throw AIError.invalidURL
            }
            let request = try makeRequest(
                url: "https://generativelanguage.googleapis.com/v1beta/models/\(encoded):streamGenerateContent?alt=sse",
                headers: ["x-goog-api-key": key],   // la clave va en cabecera, no en la URL
                body: geminiBody(turns: turns, system: system, maxTokens: maxTokens)
            )
            return (request, .gemini)
        }
    }

    private static func makeRequest(url: String, headers: [String: String], body: [String: Any]) throws -> URLRequest {
        guard let url = URL(string: url) else { throw AIError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private static func openAIBody(turns: [ChatMessage], system: String, model: String, maxTokens: Int) -> [String: Any] {
        var messages: [[String: Any]] = []
        if !system.isEmpty { messages.append(["role": "system", "content": system]) }

        for turn in turns {
            if turn.images.isEmpty {
                messages.append(["role": turn.role.rawValue, "content": turn.text])
            } else {
                var parts: [[String: Any]] = []
                if !turn.text.isEmpty { parts.append(["type": "text", "text": turn.text]) }
                for image in turn.images {
                    parts.append([
                        "type": "image_url",
                        "image_url": ["url": "data:image/jpeg;base64,\(image.base64EncodedString())"]
                    ])
                }
                messages.append(["role": turn.role.rawValue, "content": parts])
            }
        }
        return ["model": model, "messages": messages, "stream": true, "max_tokens": maxTokens]
    }

    private static func anthropicBody(turns: [ChatMessage], system: String, model: String, maxTokens: Int) -> [String: Any] {
        let messages: [[String: Any]] = turns.map { turn in
            var blocks: [[String: Any]] = []
            for image in turn.images {
                blocks.append([
                    "type": "image",
                    "source": ["type": "base64", "media_type": "image/jpeg", "data": image.base64EncodedString()]
                ])
            }
            if !turn.text.isEmpty { blocks.append(["type": "text", "text": turn.text]) }
            return ["role": turn.role.rawValue, "content": blocks]
        }
        var body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "stream": true,
            "messages": messages
        ]
        if !system.isEmpty { body["system"] = system }
        return body
    }

    private static func geminiBody(turns: [ChatMessage], system: String, maxTokens: Int) -> [String: Any] {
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
            "generationConfig": ["maxOutputTokens": maxTokens]
        ]
        if !system.isEmpty { body["systemInstruction"] = ["parts": [["text": system]]] }
        return body
    }

    // MARK: Lectura del stream (SSE)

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
                throw Self.mapError(status: http.statusCode, data: data, label: config.keyLabel)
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

                if let text = try Self.extractText(from: json, format: format), !text.isEmpty {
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

    private static func extractText(from json: [String: Any], format: StreamFormat) throws -> String? {
        switch format {
        case .openAI:
            if let error = json["error"] { throw AIError.provider(message(from: error)) }
            guard
                let choices = json["choices"] as? [[String: Any]],
                let delta = choices.first?["delta"] as? [String: Any]
            else { return nil }
            return delta["content"] as? String

        case .anthropic:
            let type = json["type"] as? String
            if type == "error" { throw AIError.provider(message(from: json["error"])) }
            guard
                type == "content_block_delta",
                let delta = json["delta"] as? [String: Any],
                delta["type"] as? String == "text_delta"
            else { return nil }
            return delta["text"] as? String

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

    // MARK: Errores HTTP

    private static func message(from value: Any?) -> String? {
        if let text = value as? String { return text }
        if let dict = value as? [String: Any] { return dict["message"] as? String }
        return nil
    }

    /// Extrae N de "...but can only afford N" en el mensaje de saldo insuficiente de OpenRouter.
    private static func affordableTokens(in detail: String?) -> Int? {
        guard
            let detail,
            let range = detail.range(of: #"afford\s+(\d+)"#, options: .regularExpression)
        else { return nil }
        let digits = detail[range].filter { $0.isNumber }
        return Int(digits)
    }

    private static func mapError(status: Int, data: Data, label: String) -> AIError {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let detail = message(from: json?["error"])

        switch status {
        case 401, 403:
            return .invalidKey(label)
        case 429:
            return .rateLimited(detail)
        case 404:
            return .modelNotFound(detail)
        case 400:
            // Orion responde 400 (no 401) cuando la clave es inválida.
            if let detail, detail.lowercased().contains("api key") { return .invalidKey(label) }
            return .badRequest(detail ?? "petición no válida")
        case 402:
            return .insufficientCredits(afford: affordableTokens(in: detail), detail: detail)
        default:
            return .server(status, detail)
        }
    }
}
