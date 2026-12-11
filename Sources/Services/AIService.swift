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
            return "Has alcanzado el límite gratuito de peticiones por minuto de \(p.displayName). Espera unos segundos e inténtalo de nuevo, o cambia a \(p.alternativesText) desde el selector."
        case .noCredits(let p):
            return "Tu cuenta de \(p.displayName) no tiene saldo suficiente. Añade créditos en la consola del proveedor e inténtalo de nuevo, o cambia a \(p.alternativesText) desde el selector."
        case .modelNotFound(let model, let detail):
            return "El modelo «\(model)» no existe, fue retirado o no está disponible con tu clave. Pulsa «Cargar modelos disponibles» en Ajustes y elige otro." + Self.suffix(detail)
        case .badRequest(let detail):
            return "El proveedor rechazó la solicitud: \(detail)"
        case .provider(let detail):
            return "El proveedor devolvió un error." + Self.suffix(detail)
        case .unavailable(let p, let code):
            return "\(p.displayName) está saturado o no disponible en este momento (\(code)). Inténtalo de nuevo en unos minutos o cambia a \(p.alternativesText)."
        case .tooLarge:
            return "El mensaje o los archivos adjuntos son demasiado grandes para el proveedor. Prueba con archivos más pequeños o continúa la conversación para que el archivo deje de reenviarse."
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
    var modelUsed: String? = nil
}

private enum StreamFormat {
    case openAI   // Groq: SSE compatible con OpenAI
    case gemini   // streamGenerateContent?alt=sse
}

struct AIService: Sendable {
    static let shared = AIService(session: makeSession())

    private let session: URLSession
    /// Temperatura por defecto (chat). El modo agente usa `config.temperature` (0.2).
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

        let request = try Self.buildRequest(turns: turns, key: key, config: config, stream: false, context: .empty)
        let data = try await perform(request, provider: config.provider, model: Self.geminiModelName(config.model))
        return try Self.extractReply(from: data, provider: config.provider)
    }

    /// Devuelve los fragmentos de texto según llegan (streaming).
    /// Si `credentials.hasAny` es true, habilita llamadas a herramientas de GitHub y Google Drive en bucle de agente.
    func stream(
        history: [ChatMessage],
        config: AIConfig,
        context: MessageContext = .empty,
        credentials: ToolCredentials = .empty,
        onThinking: (@Sendable (String) -> Void)? = nil,
        onSources: (@Sendable ([WebSource]) -> Void)? = nil,
        onStep: (@Sendable (AgentStep.Kind, String, Bool, Int?, String?) -> Void)? = nil,
        onArtifact: (@Sendable (ArtifactItem) -> Void)? = nil,
        onFile: (@Sendable (GeneratedFile) -> Void)? = nil,
        onUsage: (@Sendable (Int) -> Void)? = nil
    ) -> AsyncThrowingStream<String, Error> {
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

                    // Herramientas SIEMPRE disponibles en el chat local: el modelo decide si
                    // las necesita en este turno (ya no hay heurística de palabras clave, que
                    // dejaba la app como chat simple en la mayoría de peticiones).
                    if config.agentToolsEnabled || credentials.hasAny {
                        try await self.runAgentLoop(
                            turns: turns,
                            key: key,
                            config: config,
                            context: context,
                            credentials: credentials,
                            onText: { text in _ = continuation.yield(text) },
                            onThinking: onThinking,
                            onSources: onSources,
                            onStep: onStep,
                            onArtifact: onArtifact,
                            onFile: onFile,
                            onUsage: onUsage
                        )
                    } else {
                        let request = try Self.buildRequest(turns: turns, key: key, config: config, stream: true, context: context)
                        let format: StreamFormat
                        switch config.provider {
                        case .groq, .nvidia: format = .openAI
                        case .gemini: format = .gemini
                        }
                        let _ = try await self.consume(
                            request,
                            format: format,
                            config: config,
                            allowEmptyText: false,
                            onText: { text in
                                _ = continuation.yield(text)
                            },
                            onThinking: onThinking,
                            onSources: onSources,
                            onUsage: onUsage
                        )
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Las herramientas del agente local están siempre disponibles: el modelo decide si
    /// las usa en este turno. (Antes una heurística de palabras clave las desactivaba en
    /// la mayoría de peticiones, y además leía la clave equivocada de Skills.)
    private static func shouldEnableAgentTools(turns: [ChatMessage]) -> Bool {
        true
    }

    /// Crea una imagen usando NVIDIA NIM (`black-forest-labs/flux.1-schnell`, con respaldo automático a
    /// `flux.1-dev`, `stable-diffusion-3-medium`, Gemini o Pollinations AI si el endpoint devuelve 404 o no está disponible).
    func generateImage(prompt: String, references: [Data], nvidiaKey: String, geminiKey: String, model: String, preferGemini: Bool) async throws -> GeneratedImageResult {
        let nvKey = nvidiaKey.trimmed
        if !nvKey.isEmpty {
            do {
                return try await generateNvidiaFluxImage(prompt: prompt, apiKey: nvKey)
            } catch let error as AIError {
                guard Self.shouldFallBackToPollinations(error) else { throw error }
            }
        }
        if preferGemini, !geminiKey.trimmed.isEmpty {
            do {
                var res = try await generateGeminiImage(prompt: prompt, references: references, apiKey: geminiKey, model: model)
                res.modelUsed = model
                return res
            } catch let error as AIError {
                guard Self.shouldFallBackToPollinations(error) else { throw error }
            }
        }
        var poly = try await generatePollinationsImage(prompt: prompt, ignoredReferences: !references.isEmpty)
        poly.modelUsed = "Pollinations Flux"
        return poly
    }

    /// NVIDIA NIM GenAI: intenta `black-forest-labs/flux.1-schnell`, luego `flux.1-dev` y `stabilityai/stable-diffusion-3-medium`.
    func generateNvidiaFluxImage(prompt: String, apiKey: String) async throws -> GeneratedImageResult {
        let key = apiKey.trimmed
        guard !key.isEmpty else { throw AIError.missingKey(.nvidia) }

        let candidates: [(slug: String, steps: Int)] = [
            ("black-forest-labs/flux.1-schnell", 4),
            ("black-forest-labs/flux.1-dev", 28),
            ("stabilityai/stable-diffusion-3-medium", 28)
        ]

        var lastError: Error = AIError.noImage
        for candidate in candidates {
            guard let url = URL(string: "https://ai.api.nvidia.com/v1/genai/\(candidate.slug)") else { continue }
            let body: [String: Any] = [
                "prompt": String(prompt.trimmed.prefix(1_000)),
                "width": 1024,
                "height": 1024,
                "seed": 0,
                "steps": candidate.steps
            ]

            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 120
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)

            do {
                let data = try await perform(req, provider: .nvidia, model: candidate.slug)
                guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                    continue
                }
                var b64: String?
                if let image = json["image"] as? String {
                    b64 = image
                } else if let artifacts = json["artifacts"] as? [[String: Any]],
                          let first = artifacts.first?["base64"] as? String {
                    b64 = first
                } else if let dataArr = json["data"] as? [[String: Any]],
                          let first = dataArr.first?["b64_json"] as? String {
                    b64 = first
                }
                if let encoded = b64, let raw = Data(base64Encoded: encoded) {
                    return GeneratedImageResult(images: [raw], text: "", modelUsed: candidate.slug)
                }
            } catch {
                lastError = error
                continue
            }
        }
        throw lastError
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
                ? "Pollinations AI crea la imagen solo a partir de tu descripción (para usar imágenes de referencia activa «Usar Orion para crear imágenes» en Ajustes)."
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
        let resolved = resolveAttachments(merged, allowBinary: allowImages)
        return compactTurns(resolved)
    }

    /// Compresión automática de contexto: si el historial supera ~24,000 caracteres (~6-7k tokens),
    /// resume los turnos antiguos en una nota compacta y conserva íntegros los últimos 6 turnos.
    private static func compactTurns(_ turns: [ChatMessage], maxChars: Int = 24_000) -> [ChatMessage] {
        let total = turns.reduce(0) { $0 + $1.text.count }
        guard total > maxChars, turns.count > 6 else { return turns }

        let keepCount = 6
        let older = turns.dropLast(keepCount)
        let recent = Array(turns.suffix(keepCount))

        var summaryLines: [String] = []
        for msg in older {
            let roleLabel = msg.role == .user ? "Usuario" : "Lauv"
            let snippet = msg.text.replacingOccurrences(of: "\n", with: " ").trimmed
            if !snippet.isEmpty {
                summaryLines.append("- \(roleLabel): \(String(snippet.prefix(180)))")
            }
        }
        let summaryText = "[Resumen automático de mensajes anteriores para ahorrar contexto]:\n" + summaryLines.suffix(12).joined(separator: "\n")

        var result = recent
        if result.first?.role == .assistant {
            result.insert(ChatMessage(role: .user, text: summaryText), at: 0)
        } else if !result.isEmpty {
            result[0].text = summaryText + "\n\n" + result[0].text
        }
        return result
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
                        // PDF grande (o ya sin binario): viaja como texto extraído,
                        // mucho más ligero que el binario en base64 inline.
                        var extracted = file.text?.trimmed ?? ""
                        if extracted.isEmpty, let data = file.data, data.count > 500_000 {
                            extracted = AttachmentLoader.extractPDFText(data)
                        }
                        let isLarge = (file.data?.count ?? 0) > 500_000
                        if file.data == nil || (isLarge && !extracted.isEmpty) {
                            if !extracted.isEmpty {
                                contentBlocks.append(textBlock(for: file.copy(withText: extracted)))
                            } else if let data = file.data {
                                binaryFiles.append(file.copy(withData: data))
                            } else {
                                notes.append("[Se adjuntó el PDF «\(file.name)»; no se pudo leer.]")
                            }
                        } else {
                            binaryFiles.append(file)
                        }
                    } else {
                        notes.append("[Se adjuntó el PDF «\(file.name)»; no se reenvía.]")
                    }
                case .zip:
                    notes.append("[El usuario adjuntó el archivo comprimido «\(file.name)» y ya está guardado en el workspace local en la ruta «\(file.name)». Usa `workspace_unzip` para descomprimirlo, `workspace_list` y `workspace_read` para inspeccionar su contenido, `workspace_write` para editar archivos y `workspace_zip`, `github_write_file` o `drive_upload_workspace_file` para dejarlo listo.]")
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
        case .groq, .nvidia:
            var messages: [[String: Any]] = []
            if !system.isEmpty { messages.append(["role": "system", "content": system]) }
            for turn in turns {
                messages.append(["role": turn.role.rawValue, "content": turn.text])
            }
            var body: [String: Any] = [
                "model": config.model,
                "messages": messages,
                "temperature": config.agentToolsEnabled ? config.temperature : Self.temperature
            ]
            if stream {
                body["stream"] = true
                body["stream_options"] = ["include_usage": true]
            }
            let endpoint = config.provider == .nvidia
                ? "https://integrate.api.nvidia.com/v1/chat/completions"
                : "https://api.groq.com/openai/v1/chat/completions"
            return try makeRequest(
                url: endpoint,
                headers: ["Authorization": "Bearer \(key)"],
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
                "generationConfig": ["temperature": config.agentToolsEnabled ? config.temperature : Self.temperature]
            ]
            if !system.isEmpty { body["systemInstruction"] = ["parts": [["text": system]]] }
            if config.webSearchEnabled && stream {
                body["tools"] = [["google_search": [String: Any]()]]
            }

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
        case .groq, .nvidia:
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

    private func runAgentLoop(
        turns: [ChatMessage],
        key: String,
        config: AIConfig,
        context: MessageContext,
        credentials: ToolCredentials,
        onText: @escaping (String) -> Void,
        onThinking: (@Sendable (String) -> Void)?,
        onSources: (@Sendable ([WebSource]) -> Void)?,
        onStep: (@Sendable (AgentStep.Kind, String, Bool, Int?, String?) -> Void)?,
        onArtifact: (@Sendable (ArtifactItem) -> Void)?,
        onFile: (@Sendable (GeneratedFile) -> Void)?,
        onUsage: (@Sendable (Int) -> Void)?
    ) async throws {
        let maxRounds = 16
        let system = config.systemPrompt.trimmed
        var emittedAnyText = false

        switch config.provider {
        case .groq, .nvidia:
            let tools = AgentToolRegistry.openAITools(for: credentials)
            let endpoint = config.provider == .nvidia
                ? "https://integrate.api.nvidia.com/v1/chat/completions"
                : "https://api.groq.com/openai/v1/chat/completions"

            var messages: [[String: Any]] = []
            if !system.isEmpty { messages.append(["role": "system", "content": system]) }
            for turn in turns {
                messages.append(["role": turn.role.rawValue, "content": turn.text])
            }

            for _ in 0..<maxRounds {
                try Task.checkCancellation()
                var body: [String: Any] = [
                    "model": config.model,
                    "messages": messages,
                    "temperature": config.temperature,
                    "stream": true,
                    "stream_options": ["include_usage": true]
                ]
                if !tools.isEmpty { body["tools"] = tools }

                let request = try Self.makeRequest(
                    url: endpoint,
                    headers: ["Authorization": "Bearer \(key)"],
                    body: body,
                    stream: true
                )

                var roundText = ""
                // Buffer por ronda: el texto se muestra SOLO si la ronda no trae tools
                // (respuesta final). Con tools va como narrativa del timeline.
                var roundBuffer = ""
                var lastNarrativeFlush = Date()
                let toolCalls = try await self.consume(
                    request,
                    format: .openAI,
                    config: config,
                    allowEmptyText: true,
                    onText: { chunk in
                        roundBuffer += chunk
                        roundText += chunk
                        // Narrativa en vivo: publica un step "working" con el texto parcial.
                        if Date().timeIntervalSince(lastNarrativeFlush) > 0.4 {
                            lastNarrativeFlush = Date()
                            onStep?(.workspace, "Trabajando…", false, nil, roundText.trimmed.isEmpty ? nil : roundText.trimmed)
                        }
                    },
                    onThinking: onThinking,
                    onSources: onSources,
                    onUsage: onUsage
                )
                guard !toolCalls.isEmpty else {
                    if !roundBuffer.isEmpty {
                        if emittedAnyText { onText("\n\n") }
                        emittedAnyText = true
                        onText(roundBuffer)
                    }
                    return
                }

                let serializedCalls: [[String: Any]] = toolCalls.map { call in
                    [
                        "id": call.id,
                        "type": "function",
                        "function": [
                            "name": call.name,
                            "arguments": call.argumentsJSON
                        ]
                    ]
                }
                messages.append(["role": "assistant", "content": roundText, "tool_calls": serializedCalls])

                var editedAnyFile = false
                for call in toolCalls {
                    try Task.checkCancellation()
                    let preview = AgentToolExecutor.preview(for: call)
                    // Texto intermedio de esta ronda → narrativa del timeline (no respuesta final)
                    let narrative = roundText.trimmed.isEmpty ? nil : roundText.trimmed
                    onStep?(preview.kind, preview.title, false, nil, narrative)
                    let stepStart = Date()
                    let result = await AgentToolExecutor.execute(call, credentials: credentials)
                    let durationMs = max(1, Int(Date().timeIntervalSince(stepStart) * 1000))
                    onStep?(result.stepKind, result.stepTitle, true, durationMs, nil)
                    if let artifact = result.createdArtifact { onArtifact?(artifact) }
                    if let file = result.createdFile { onFile?(file) }
                    if call.name == "workspace_write" || call.name == "workspace_patch" { editedAnyFile = true }
                    messages.append([
                        "role": "tool",
                        "tool_call_id": call.id,
                        "content": result.output
                    ])
                }
                if editedAnyFile {
                    messages.append([
                        "role": "user",
                        "content": "[Recordatorio del sistema]: Editaste archivos. Verifica tus cambios (leyendo el resultado con `workspace_read` o buscando con `workspace_search`) antes de concluir."
                    ])
                }
            }

        case .gemini:
            let name = Self.geminiModelName(config.model)
            guard let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
                throw AIError.invalidURL
            }
            let tools = AgentToolRegistry.geminiTools(for: credentials)
            let lastIndex = turns.count - 1
            var contents: [[String: Any]] = turns.enumerated().map { index, turn in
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

            for _ in 0..<maxRounds {
                try Task.checkCancellation()
                var body: [String: Any] = [
                    "contents": contents,
                    "generationConfig": ["temperature": config.temperature]
                ]
                if !system.isEmpty { body["systemInstruction"] = ["parts": [["text": system]]] }
                if !tools.isEmpty { body["tools"] = tools }

                let request = try Self.makeRequest(
                    url: "https://generativelanguage.googleapis.com/v1beta/models/\(encoded):streamGenerateContent?alt=sse",
                    headers: ["x-goog-api-key": key],
                    body: body,
                    stream: true
                )

                var roundText = ""
                // Buffer por ronda: solo se vuelca a la respuesta si la ronda no trae tools.
                var roundBuffer = ""
                var lastNarrativeFlush = Date()
                let toolCalls = try await self.consume(
                    request,
                    format: .gemini,
                    config: config,
                    allowEmptyText: true,
                    onText: { chunk in
                        roundBuffer += chunk
                        roundText += chunk
                        if Date().timeIntervalSince(lastNarrativeFlush) > 0.4 {
                            lastNarrativeFlush = Date()
                            onStep?(.workspace, "Trabajando…", false, nil, roundText.trimmed.isEmpty ? nil : roundText.trimmed)
                        }
                    },
                    onThinking: onThinking,
                    onSources: onSources,
                    onUsage: onUsage
                )
                guard !toolCalls.isEmpty else {
                    if !roundBuffer.isEmpty {
                        if emittedAnyText { onText("\n\n") }
                        emittedAnyText = true
                        onText(roundBuffer)
                    }
                    return
                }

                var modelParts: [[String: Any]] = []
                if !roundText.trimmed.isEmpty {
                    modelParts.append(["text": roundText])
                }
                modelParts.append(contentsOf: toolCalls.map { call in
                    let argsObj = (try? JSONSerialization.jsonObject(with: Data(call.argumentsJSON.utf8))) as? [String: Any] ?? [:]
                    var part: [String: Any] = ["functionCall": ["name": call.name, "args": argsObj]]
                    if let sig = call.thoughtSignature, !sig.isEmpty {
                        part["thoughtSignature"] = sig
                    }
                    return part
                })
                contents.append(["role": "model", "parts": modelParts])

                var responseParts: [[String: Any]] = []
                var editedAnyFile = false
                for call in toolCalls {
                    try Task.checkCancellation()
                    let preview = AgentToolExecutor.preview(for: call)
                    let narrative = roundText.trimmed.isEmpty ? nil : roundText.trimmed
                    onStep?(preview.kind, preview.title, false, nil, narrative)
                    let stepStart = Date()
                    let result = await AgentToolExecutor.execute(call, credentials: credentials)
                    let durationMs = max(1, Int(Date().timeIntervalSince(stepStart) * 1000))
                    onStep?(result.stepKind, result.stepTitle, true, durationMs, nil)
                    if let artifact = result.createdArtifact { onArtifact?(artifact) }
                    if let file = result.createdFile { onFile?(file) }
                    if call.name == "workspace_write" || call.name == "workspace_patch" { editedAnyFile = true }
                    responseParts.append([
                        "functionResponse": [
                            "name": call.name,
                            "response": ["result": result.output]
                        ]
                    ])
                }
                if editedAnyFile {
                    responseParts.append(["text": "[Recordatorio del sistema]: Editaste archivos. Verifica tus cambios (leyendo el resultado con `workspace_read` o buscando con `workspace_search`) antes de concluir."])
                }
                contents.append(["role": "user", "parts": responseParts])
            }
        }
    }

    private func consume(
        _ request: URLRequest,
        format: StreamFormat,
        config: AIConfig,
        allowEmptyText: Bool,
        onText: @escaping (String) -> Void,
        onThinking: (@Sendable (String) -> Void)?,
        onSources: (@Sendable ([WebSource]) -> Void)?,
        onUsage: (@Sendable (Int) -> Void)? = nil
    ) async throws -> [ToolCallRequest] {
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
            var splitter = ThinkTagSplitter()
            var openAIToolAccumulators: [Int: (id: String, name: String, args: String)] = [:]
            var geminiToolCalls: [ToolCallRequest] = []

            for try await line in bytes.lines {
                try Task.checkCancellation()
                guard line.hasPrefix("data:") else { continue }   // ignora "event:" y comentarios
                let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" { break }
                guard
                    let data = payload.data(using: .utf8),
                    let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                else { continue }

                if let onUsage {
                    if format == .openAI,
                       let usage = json["usage"] as? [String: Any],
                       let total = usage["total_tokens"] as? Int, total > 0 {
                        onUsage(total)
                    } else if format == .gemini,
                              let meta = json["usageMetadata"] as? [String: Any],
                              let total = meta["totalTokenCount"] as? Int, total > 0 {
                        onUsage(total)
                    }
                }

                if format == .gemini, let onSources {
                    let sources = Self.extractGroundingSources(from: json)
                    if !sources.isEmpty { onSources(sources) }
                }

                if format == .openAI {
                    Self.accumulateOpenAIToolCalls(from: json, into: &openAIToolAccumulators)
                } else if format == .gemini {
                    geminiToolCalls.append(contentsOf: Self.extractGeminiFunctionCalls(from: json))
                }

                let delta = try Self.extractStreamDelta(from: json, format: format)
                if let thought = delta.thinking, !thought.isEmpty {
                    onThinking?(thought)
                }
                if let rawText = delta.text, !rawText.isEmpty {
                    let parts = splitter.push(rawText)
                    if !parts.thinking.isEmpty {
                        onThinking?(parts.thinking)
                    }
                    if !parts.text.isEmpty {
                        receivedText = true
                        onText(parts.text)
                    }
                }
            }

            let remainder = splitter.finish()
            if !remainder.thinking.isEmpty {
                onThinking?(remainder.thinking)
            }
            if !remainder.text.isEmpty {
                receivedText = true
                onText(remainder.text)
            }

            let collectedCalls: [ToolCallRequest]
            if format == .openAI {
                collectedCalls = openAIToolAccumulators.keys.sorted().compactMap { idx in
                    guard let entry = openAIToolAccumulators[idx], !entry.name.isEmpty else { return nil }
                    return ToolCallRequest(
                        id: entry.id.isEmpty ? "call_\(idx)" : entry.id,
                        name: entry.name,
                        argumentsJSON: entry.args.isEmpty ? "{}" : entry.args
                    )
                }
            } else {
                collectedCalls = geminiToolCalls
            }

            if !receivedText && collectedCalls.isEmpty && !allowEmptyText {
                throw AIError.emptyResponse
            }
            return collectedCalls
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw AIError.network(error)
        }
    }

    private static func accumulateOpenAIToolCalls(
        from json: [String: Any],
        into map: inout [Int: (id: String, name: String, args: String)]
    ) {
        guard
            let choices = json["choices"] as? [[String: Any]],
            let delta = choices.first?["delta"] as? [String: Any],
            let calls = delta["tool_calls"] as? [[String: Any]]
        else { return }

        for call in calls {
            let idx = call["index"] as? Int ?? 0
            var current = map[idx] ?? (id: "", name: "", args: "")
            if let id = call["id"] as? String, !id.isEmpty { current.id = id }
            if let fn = call["function"] as? [String: Any] {
                if let name = fn["name"] as? String, !name.isEmpty { current.name += name }
                if let args = fn["arguments"] as? String, !args.isEmpty { current.args += args }
            }
            map[idx] = current
        }
    }

    private static func extractGeminiFunctionCalls(from json: [String: Any]) -> [ToolCallRequest] {
        guard let candidate = (json["candidates"] as? [[String: Any]])?.first else { return [] }
        let parts = ((candidate["content"] as? [String: Any])?["parts"] as? [[String: Any]]) ?? []
        var calls: [ToolCallRequest] = []
        for part in parts {
            guard let fc = part["functionCall"] as? [String: Any],
                  let name = fc["name"] as? String, !name.isEmpty
            else { continue }
            let argsObj = fc["args"] as? [String: Any] ?? [:]
            let argsData = (try? JSONSerialization.data(withJSONObject: argsObj)) ?? Data("{}".utf8)
            let argsString = String(data: argsData, encoding: .utf8) ?? "{}"
            let sig = (part["thoughtSignature"] as? String) ?? (part["thought_signature"] as? String)
            calls.append(ToolCallRequest(id: UUID().uuidString, name: name, argumentsJSON: argsString, thoughtSignature: sig))
        }
        return calls
    }

    private static func extractGroundingSources(from json: [String: Any]) -> [WebSource] {
        guard
            let candidate = (json["candidates"] as? [[String: Any]])?.first,
            let metadata = candidate["groundingMetadata"] as? [String: Any],
            let chunks = metadata["groundingChunks"] as? [[String: Any]]
        else { return [] }

        var results: [WebSource] = []
        var seen = Set<String>()
        for chunk in chunks {
            guard let web = chunk["web"] as? [String: Any],
                  let uri = web["uri"] as? String, !uri.isEmpty,
                  seen.insert(uri).inserted
            else { continue }
            let rawTitle = (web["title"] as? String)?.trimmed ?? ""
            let title = rawTitle.isEmpty ? (URL(string: uri)?.host ?? "Fuente") : rawTitle
            results.append(WebSource(title: title, url: uri))
        }
        return results
    }

    private static func extractStreamDelta(from json: [String: Any], format: StreamFormat) throws -> (text: String?, thinking: String?) {
        switch format {
        case .openAI:
            if let error = json["error"] { throw AIError.provider(message(from: error)) }
            guard
                let choices = json["choices"] as? [[String: Any]],
                let delta = choices.first?["delta"] as? [String: Any]
            else { return (nil, nil) }
            let thinking = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String)
            let content = delta["content"] as? String
            return (content, thinking)

        case .gemini:
            if let error = json["error"] { throw AIError.provider(message(from: error)) }
            if let feedback = json["promptFeedback"] as? [String: Any],
               let reason = feedback["blockReason"] as? String {
                throw AIError.blocked(reason)
            }
            guard let candidate = (json["candidates"] as? [[String: Any]])?.first else { return (nil, nil) }
            let parts = ((candidate["content"] as? [String: Any])?["parts"] as? [[String: Any]]) ?? []
            var text = ""
            var thinking = ""
            for part in parts {
                guard let piece = part["text"] as? String else { continue }
                if part["thought"] as? Bool == true {
                    thinking += piece
                } else {
                    text += piece
                }
            }
            if text.isEmpty && thinking.isEmpty,
               let finish = candidate["finishReason"] as? String,
               finish != "STOP", finish != "MAX_TOKENS" {
                throw AIError.blocked(finish)
            }
            return (text.isEmpty ? nil : text, thinking.isEmpty ? nil : thinking)
        }
    }

    /// Separa bloques `<think>...</think>` que algunos modelos (p. ej. DeepSeek R1 en NVIDIA NIM)
    /// envían mezclados dentro de `delta.content`.
    private struct ThinkTagSplitter {
        private var inThink = false
        private var buffer = ""

        mutating func push(_ chunk: String) -> (text: String, thinking: String) {
            buffer += chunk
            var outText = ""
            var outThink = ""

            while !buffer.isEmpty {
                let tag = inThink ? "</think>" : "<think>"
                if let range = buffer.range(of: tag) {
                    let before = String(buffer[..<range.lowerBound])
                    if inThink { outThink += before } else { outText += before }
                    buffer.removeSubrange(..<range.upperBound)
                    inThink.toggle()
                } else {
                    // Conservar los últimos caracteres por si la etiqueta llega partida entre fragmentos.
                    let keep = tag.count - 1
                    guard buffer.count > keep else { break }
                    let cutIndex = buffer.index(buffer.endIndex, offsetBy: -keep)
                    let safe = String(buffer[..<cutIndex])
                    if inThink { outThink += safe } else { outText += safe }
                    buffer.removeSubrange(..<cutIndex)
                    break
                }
            }
            return (outText, outThink)
        }

        mutating func finish() -> (text: String, thinking: String) {
            let rest = buffer
            buffer = ""
            return inThink ? ("", rest) : (rest, "")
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

        case .nvidia:
            guard let url = URL(string: "https://integrate.api.nvidia.com/v1/models") else { throw AIError.invalidURL }
            var request = URLRequest(url: url)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            let data = try await perform(request, provider: .nvidia, model: "")
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let items = (json?["data"] as? [[String: Any]]) ?? []
            let excluded = ["embed", "rerank", "bge-", "deplot", "paddleocr", "guard", "parse", "retriever"]
            return items
                .compactMap { $0["id"] as? String }
                .filter { id in !excluded.contains { id.lowercased().contains($0) } }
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
