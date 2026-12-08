import Foundation
import UIKit

// MARK: - Errores

enum AIError: LocalizedError {
    case missingKey(AIProvider)
    case invalidKey(AIProvider, String?)
    case rateLimited(AIProvider)
    case noCredits(AIProvider)
    case modelNotFound(String, String?)
    case badRequest(String)
    case provider(String?)
    case unavailable(AIProvider, Int)
    case tooLarge
    case server(Int, String?)
    case network(URLError)
    case blocked(String)
    case emptyResponse
    case noImage
    case invalidURL

    var errorDescription: String? {
        switch self {
        case .missingKey(let p):
            return "Falta la clave de API de \(p.displayName). Añádela en Ajustes o usa «Configurar claves gratuitas»."
        case .invalidKey(let p, let detail):
            return "La clave de API de \(p.displayName) no es válida o no tiene permisos. Revísala en Ajustes." + Self.suffix(detail)
        case .rateLimited(let p):
            let limit = p == .claude
                ? "límite de peticiones por minuto de tu cuenta de \(p.displayName)"
                : "límite gratuito de peticiones por minuto de \(p.displayName)"
            return "Has alcanzado el \(limit). Espera unos segundos e inténtalo de nuevo, o cambia a \(p.alternativesText) desde el selector."
        case .noCredits(let p):
            return "Tu cuenta de \(p.displayName) no tiene saldo suficiente. Añade créditos en la consola del proveedor (la API de \(p.displayName) es de pago) e inténtalo de nuevo, o cambia a \(p.alternativesText) desde el selector."
        case .modelNotFound(let model, let detail):
            return "El modelo «\(model)» no existe, fue retirado o no está disponible con tu clave. Pulsa «Cargar modelos disponibles» en Ajustes y elige otro." + Self.suffix(detail)
        case .badRequest(let detail):
            return "El proveedor rechazó la solicitud: \(detail)"
        case .provider(let detail):
            return "El proveedor devolvió un error." + Self.suffix(detail)
        case .unavailable(let p, let code):
            return "\(p.displayName) está saturado o no disponible en este momento (\(code)). Inténtalo de nuevo en unos minutos o cambia a \(p.alternativesText)."
        case .tooLarge:
            return "El mensaje o los archivos adjuntos son demasiado grandes para el proveedor. Prueba con archivos más pequeños."
        case .server(let code, let detail):
            return "El servicio devolvió un error (\(code))." + Self.suffix(detail)
        case .network(let error):
            switch error.code {
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive:
                return "Sin conexión a Internet. Comprueba tu red e inténtalo de nuevo."
            case .networkConnectionLost:
                return "Se interrumpió la conexión mientras llegaba la respuesta. Inténtalo de nuevo."
            case .timedOut:
                return "El proveedor tardó demasiado en responder. Inténtalo de nuevo."
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return "No se pudo conectar con el servidor. Comprueba tu conexión e inténtalo de nuevo."
            default:
                return "Error de red: \(error.localizedDescription)"
            }
        case .blocked(let reason):
            return "El proveedor bloqueó la respuesta por sus filtros de seguridad (\(reason)). Prueba a reformular tu mensaje."
        case .emptyResponse:
            return "El proveedor devolvió una respuesta vacía."
        case .noImage:
            return "El modelo no devolvió ninguna imagen. Prueba con otra descripción."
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

/// Resultado del modo «Crear imagen»: las imágenes y el texto que las acompañe (puede venir vacío).
struct GeneratedImageResult: Sendable {
    let images: [Data]
    let text: String
}

private enum StreamFormat {
    case openAI   // Groq: SSE compatible con OpenAI
    case gemini   // streamGenerateContent?alt=sse
    case anthropic   // /v1/messages con stream: true (content_block_delta / text_delta)
}

struct AIService: Sendable {
    static let shared = AIService(session: makeSession())

    private let session: URLSession
    private static let temperature = 0.7
    /// Claude exige `max_tokens`: tope amplio para el chat (con streaming) y mínimo para títulos.
    private static let claudeChatMaxTokens = 16_000
    private static let claudeTitleMaxTokens = 1_024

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

        let request = try Self.buildRequest(turns: turns, key: key, config: config, stream: false, context: .empty)
        let data = try await perform(request, provider: config.provider, model: Self.geminiModelName(config.model))
        return try Self.extractReply(from: data, provider: config.provider)
    }

    /// Devuelve los fragmentos de texto según llegan (streaming).
    /// `context` añade enlaces de YouTube y texto de páginas web al último mensaje (solo Orion).
    func stream(history: [ChatMessage], config: AIConfig, context: MessageContext = .empty) -> AsyncThrowingStream<String, Error> {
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

                    let request = try Self.buildRequest(turns: turns, key: key, config: config, stream: true, context: context)
                    let format: StreamFormat
                    switch config.provider {
                    case .groq: format = .openAI
                    case .gemini: format = .gemini
                    case .claude: format = .anthropic
                    }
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

    /// Crea una imagen según el plan:
    /// - `free`: Pollinations AI (sin clave).
    /// - `pro` / `ultra`: Gemini con la clave guardada; si falla por cuota, clave, modelo o red,
    ///   se usa Pollinations AI automáticamente.
    func generateImage(prompt: String, references: [Data], apiKey: String, model: String, plan: String) async throws -> GeneratedImageResult {
        let isPaid = plan == "pro" || plan == "ultra"
        if isPaid, !apiKey.trimmed.isEmpty {
            do {
                return try await generateGeminiImage(prompt: prompt, references: references, apiKey: apiKey, model: model)
            } catch let error as AIError {
                guard Self.shouldFallBackToPollinations(error) else { throw error }
            }
        }
        return try await generatePollinationsImage(prompt: prompt, ignoredReferences: !references.isEmpty)
    }

    /// Errores de Gemini tras los cuales tiene sentido probar con Pollinations. Los bloqueos de seguridad
    /// y las respuestas sin imagen no se reintentan: se muestran tal cual.
    private static func shouldFallBackToPollinations(_ error: AIError) -> Bool {
        switch error {
        case .rateLimited, .noCredits, .invalidKey, .modelNotFound, .badRequest, .network,
             .server, .unavailable, .missingKey, .provider:
            return true
        case .blocked, .emptyResponse, .noImage, .tooLarge, .invalidURL:
            return false
        }
    }

    /// Pollinations AI: descarga directa de una imagen 1024×1024 a partir del texto (sin API Key).
    private func generatePollinationsImage(prompt: String, ignoredReferences: Bool) async throws -> GeneratedImageResult {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")   // una "/" dentro del texto no debe partir la ruta
        let clean = String(prompt.trimmed.prefix(800))
        let encodedPrompt = clean.addingPercentEncoding(withAllowedCharacters: allowed) ?? clean

        guard let url = URL(string: "https://image.pollinations.ai/prompt/\(encodedPrompt)?width=1024&height=1024&nologo=true") else {
            throw AIError.invalidURL
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 120   // generar la imagen puede tardar más que una descarga normal

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw AIError.noImage }
            guard http.statusCode == 200 else { throw AIError.server(http.statusCode, nil) }
            guard UIImage(data: data) != nil else { throw AIError.noImage }

            let note = ignoredReferences
                ? "El plan gratis crea la imagen solo a partir de tu descripción (no usa imágenes de referencia)."
                : ""
            return GeneratedImageResult(images: [data], text: note)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw AIError.network(error)
        }
    }

    /// Crea una imagen con el modelo de imágenes de Orion (`generateContent`, sin streaming).
    /// Las imágenes de referencia, si las hay, permiten editar o inspirarse en ellas.
    func generateGeminiImage(prompt: String, references: [Data], apiKey: String, model: String) async throws -> GeneratedImageResult {
        let key = apiKey.trimmed
        guard !key.isEmpty else { throw AIError.missingKey(.gemini) }

        let name = Self.geminiModelName(model)
        guard let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            throw AIError.invalidURL
        }

        var parts: [[String: Any]] = []
        for reference in references {
            parts.append(["inlineData": ["mimeType": "image/jpeg", "data": reference.base64EncodedString()]])
        }
        parts.append(["text": prompt])

        let body: [String: Any] = [
            "contents": [["role": "user", "parts": parts]],
            // Los modelos de imagen de Gemini piden texto e imagen como modalidades de salida.
            "generationConfig": ["responseModalities": ["TEXT", "IMAGE"]]
        ]

        let request = try Self.makeRequest(
            url: "https://generativelanguage.googleapis.com/v1beta/models/\(encoded):generateContent",
            headers: ["x-goog-api-key": key],
            body: body,
            stream: false
        )

        do {
            let data = try await perform(request, provider: .gemini, model: name)
            return try Self.extractImages(from: data)
        } catch AIError.modelNotFound(let missing, _) {
            // «Cargar modelos disponibles» no lista modelos de imagen: el aviso apunta al campo correcto.
            throw AIError.badRequest("El modelo de imágenes «\(missing)» no está disponible con tu clave. Cámbialo en Ajustes › \(AIProvider.gemini.displayName) › Modelo de imágenes.")
        }
    }

    private static func extractImages(from data: Data) throws -> GeneratedImageResult {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw AIError.noImage
        }
        if let error = json["error"] { throw AIError.provider(message(from: error)) }
        if let feedback = json["promptFeedback"] as? [String: Any],
           let reason = feedback["blockReason"] as? String {
            throw AIError.blocked(reason)
        }
        guard let candidate = (json["candidates"] as? [[String: Any]])?.first else { throw AIError.noImage }

        let parts = ((candidate["content"] as? [String: Any])?["parts"] as? [[String: Any]]) ?? []
        var images: [Data] = []
        var texts: [String] = []

        for part in parts {
            if let text = part["text"] as? String { texts.append(text) }
            // La API puede responder en camelCase o en snake_case.
            let inline = (part["inlineData"] as? [String: Any]) ?? (part["inline_data"] as? [String: Any])
            if let encoded = inline?["data"] as? String, let bytes = Data(base64Encoded: encoded) {
                images.append(bytes)
            }
        }

        let text = texts.joined(separator: "\n").trimmed
        if images.isEmpty && text.isEmpty {
            if let finish = candidate["finishReason"] as? String, finish != "STOP", finish != "MAX_TOKENS" {
                throw AIError.blocked(finish)
            }
            throw AIError.noImage
        }
        return GeneratedImageResult(images: images, text: text)
    }

    /// Genera un título corto para un chat a partir de su primer mensaje (y el inicio de la respuesta).
    /// Es una petición pequeña: no envía imágenes ni el resto del historial.
    func title(userText: String, hasImages: Bool, assistantText: String, config: AIConfig) async throws -> String {
        let cleanUser = userText.trimmed
        let userPart = cleanUser.isEmpty
            ? (hasImages ? "(el usuario adjuntó un archivo o una imagen sin texto)" : "")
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

    /// Las imágenes y los archivos se reenvían solo mientras la conversación siga sobre ellos: en el mensaje
    /// donde se adjuntan y en las siguientes preguntas (`imageContextTurns` turnos). Después se sustituyen por
    /// una nota de texto; el contexto queda guardado en la propia respuesta del asistente.
    private static let imageContextTurns = 4

    /// Quita errores y mensajes vacíos, recorta al límite, exige empezar por "user"
    /// y fusiona turnos consecutivos del mismo rol (Gemini lo requiere).
    /// `allowImages` indica si el proveedor puede leer imágenes y PDF (Orion).
    private static func prepareTurns(_ history: [ChatMessage], limit: Int, allowImages: Bool) -> [ChatMessage] {
        let cleaned: [ChatMessage] = history.compactMap { message in
            if message.isError { return nil }
            var turn = message
            // Una imagen creada por la IA no se reenvía, pero el turno debe existir para mantener la alternancia.
            if !turn.generatedImages.isEmpty && turn.text.trimmed.isEmpty {
                turn.text = "[Se creó una imagen con la petición anterior.]"
            }
            if turn.text.trimmed.isEmpty && turn.images.isEmpty && turn.files.isEmpty { return nil }
            return turn
        }

        var turns = Array(cleaned.suffix(max(1, limit)))
        while turns.first?.role == .assistant { turns.removeFirst() }

        var merged: [ChatMessage] = []
        for turn in turns {
            if var last = merged.last, last.role == turn.role {
                last.text = [last.text, turn.text].filter { !$0.isEmpty }.joined(separator: "\n\n")
                last.images += turn.images
                last.files += turn.files
                merged[merged.count - 1] = last
            } else {
                merged.append(turn)
            }
        }
        return resolveAttachments(merged, allowBinary: allowImages)
    }

    /// Decide qué adjuntos viajan en esta petición:
    /// - Texto/código: su contenido se incorpora al texto del mensaje (sirve con cualquier proveedor).
    /// - PDF e imágenes: solo con Orion; con otro proveedor se sustituyen por una nota.
    /// - Los adjuntos de mensajes antiguos se sustituyen por una nota para ahorrar tokens.
    private static func resolveAttachments(_ turns: [ChatMessage], allowBinary: Bool) -> [ChatMessage] {
        guard let lastIndex = turns.lastIndex(where: { !$0.images.isEmpty || !$0.files.isEmpty }) else { return turns }
        let stillActive = turns.count - 1 - lastIndex <= imageContextTurns

        var result = turns
        for index in result.indices {
            let message = result[index]
            guard !message.images.isEmpty || !message.files.isEmpty else { continue }
            let keep = stillActive && index == lastIndex

            var contentBlocks: [String] = []
            var notes: [String] = []
            var binaryFiles: [FileAttachment] = []
            var images = message.images

            if !images.isEmpty && !(keep && allowBinary) {
                notes.append("[Se adjuntó una imagen en este mensaje; no se reenvía para ahorrar tokens.]")
                images = []
            }

            for file in message.files {
                switch file.kind {
                case .text:
                    if keep {
                        contentBlocks.append(textBlock(for: file))
                    } else {
                        notes.append("[Se adjuntó el archivo «\(file.name)»; su contenido ya no se reenvía para ahorrar tokens.]")
                    }
                case .pdf:
                    if keep && allowBinary {
                        binaryFiles.append(file)
                    } else {
                        notes.append("[Se adjuntó el PDF «\(file.name)»; no se reenvía.]")
                    }
                }
            }

            var parts = contentBlocks
            if !message.text.isEmpty { parts.append(message.text) }
            parts.append(contentsOf: notes)

            result[index].text = parts.joined(separator: "\n\n")
            result[index].images = images
            result[index].files = binaryFiles
        }
        return result
    }

    private static func textBlock(for file: FileAttachment) -> String {
        let name = file.name.replacingOccurrences(of: "\"", with: "'")
        return "<archivo nombre=\"\(name)\">\n\(file.text ?? "")\n</archivo>"
    }

    // MARK: Construcción de peticiones

    private static func buildRequest(turns: [ChatMessage], key: String, config: AIConfig, stream: Bool, context: MessageContext) throws -> URLRequest {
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

        case .claude:
            // Texto solamente: los archivos y enlaces se enrutan a Orion antes de llegar aquí.
            let messages: [[String: Any]] = turns.map { turn in
                ["role": turn.role.rawValue, "content": turn.text]
            }
            var body: [String: Any] = [
                "model": config.model,
                "max_tokens": stream ? claudeChatMaxTokens : claudeTitleMaxTokens,
                "messages": messages
            ]
            if !system.isEmpty { body["system"] = system }   // el prompt de sistema va en el campo raíz
            if stream { body["stream"] = true }
            return try makeRequest(
                url: "https://api.anthropic.com/v1/messages",
                headers: ["x-api-key": key, "anthropic-version": "2023-06-01"],
                body: body,
                stream: stream
            )

        case .gemini:
            let name = geminiModelName(config.model)
            guard let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
                throw AIError.invalidURL
            }

            let lastIndex = turns.count - 1
            let contents: [[String: Any]] = turns.enumerated().map { index, turn in
                // El contexto (YouTube / páginas web) acompaña solo a la última pregunta del usuario.
                let isCurrentQuestion = index == lastIndex && turn.role == .user
                var parts: [[String: Any]] = []

                if isCurrentQuestion {
                    for videoURL in context.youtubeURLs {
                        parts.append(["file_data": ["file_uri": videoURL]])
                    }
                }
                for file in turn.files where file.kind == .pdf {
                    if let data = file.data {
                        parts.append(["inline_data": ["mime_type": file.mimeType, "data": data.base64EncodedString()]])
                    }
                }
                for image in turn.images {
                    parts.append(["inlineData": ["mimeType": "image/jpeg", "data": image.base64EncodedString()]])
                }

                var text = turn.text
                if isCurrentQuestion, let block = context.promptBlock {
                    text = text.isEmpty ? block : block + "\n\n" + text
                }
                if !text.isEmpty { parts.append(["text": text]) }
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

        case .claude:
            let blocks = (json["content"] as? [[String: Any]]) ?? []
            var text = ""
            for block in blocks where (block["type"] as? String) == "text" {
                text += (block["text"] as? String) ?? ""
            }
            let clean = text.trimmed
            guard !clean.isEmpty else { throw AIError.emptyResponse }
            return clean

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

        case .anthropic:
            let type = json["type"] as? String
            if type == "error" { throw AIError.provider(message(from: json["error"])) }
            guard
                type == "content_block_delta",
                let delta = json["delta"] as? [String: Any],
                (delta["type"] as? String) == "text_delta"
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

        case .claude:
            guard let url = URL(string: "https://api.anthropic.com/v1/models?limit=100") else { throw AIError.invalidURL }
            var request = URLRequest(url: url)
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            let data = try await perform(request, provider: .claude, model: "")
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let items = (json?["data"] as? [[String: Any]]) ?? []
            // La API devuelve primero los modelos más recientes: se conserva ese orden.
            return items
                .compactMap { $0["id"] as? String }
                .filter { $0.hasPrefix("claude") }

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

    /// Extrae el mensaje del JSON de error (objeto o lista, como a veces responde Gemini en streaming)
    /// y lo deja en una sola línea corta. Si el cuerpo no es JSON (HTML, texto), no se muestra crudo.
    private static func errorDetail(from data: Data) -> String? {
        guard !data.isEmpty, let object = try? JSONSerialization.jsonObject(with: data) else { return nil }

        var dict: [String: Any]?
        if let single = object as? [String: Any] {
            dict = single
        } else if let list = object as? [[String: Any]] {
            dict = list.first
        }
        guard let dict else { return nil }

        let raw = message(from: dict["error"]) ?? (dict["message"] as? String)
        guard let raw else { return nil }

        let singleLine = raw.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        guard !singleLine.isEmpty else { return nil }
        return singleLine.count > 280 ? String(singleLine.prefix(280)) + "…" : singleLine
    }

    private static func mapError(status: Int, data: Data, provider: AIProvider, model: String) -> AIError {
        let detail = errorDetail(from: data)

        switch status {
        case 401:
            return .invalidKey(provider, nil)
        case 403:
            return .invalidKey(provider, detail)
        case 429:
            return .rateLimited(provider)
        case 404:
            return .modelNotFound(model, detail)
        case 400:
            // Gemini responde 400 (no 401) cuando la clave es inválida.
            if provider == .gemini, let detail, detail.lowercased().contains("api key") {
                return .invalidKey(provider, nil)
            }
            // Anthropic responde 400 (no 402) cuando la cuenta no tiene créditos.
            if let detail, detail.lowercased().contains("credit balance") {
                return .noCredits(provider)
            }
            return .badRequest(detail ?? "petición no válida")
        case 402:
            return .noCredits(provider)
        case 413:
            return .tooLarge
        case 500...599:
            return .unavailable(provider, status)
        default:
            return .server(status, detail)
        }
    }
}
