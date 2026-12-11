import Foundation

/// Cliente HTTP + SSE para comunicarse con el servidor remoto `agent-runner`.
final class RunnerClient {
    static let shared = RunnerClient()

    private init() {}

    enum Event {
        case stepStart(id: String, kind: AgentStep.Kind, title: String, command: String?, narrative: String?)
        case stepDone(id: String, kind: AgentStep.Kind, title: String, command: String?, exitCode: Int?, detail: String?, durationMs: Int?)
        case thinking(String)
        case text(String)
        case queuedApplied(String)
        /// Un subagente del runner empezó/terminó (visibilidad en la UI).
        case subagent(String)
        case done
        case error(String)
    }

    struct SessionStartResponse: Decodable {
        let sessionId: String
        let workspace: String
    }

    private func mappedProvider(_ provider: AIProvider) -> String {
        switch provider {
        case .gemini: return "gemini"
        case .nvidia: return "nvidia"
        case .groq: return "groq"
        }
    }

    /// Archivos de texto del workspace local del iPhone, para sembrar el sandbox del runner.
    static func workspaceSeedFiles(maxFiles: Int = 200, maxBytes: Int = 2_000_000) -> [[String: Any]] {
        guard let items = try? WorkspaceManager.listFiles() else { return [] }
        var out: [[String: Any]] = []
        var total = 0
        for item in items where (item["type"] as? String) == "file" {
            guard out.count < maxFiles, let rel = item["path"] as? String,
                  let text = try? WorkspaceManager.readText(at: rel), !text.contains("\0")
            else { continue }
            let bytes = text.utf8.count
            guard total + bytes <= maxBytes else { break }
            out.append(["path": rel, "content": text])
            total += bytes
        }
        return out
    }

    /// Binarios (.zip) del workspace local, en base64, para que el runner los descomprima.
    /// `workspaceSeedFiles` solo cubre texto: sin esto, un .zip adjunto NUNCA llegaba al servidor.
    static func workspaceBinaries(maxFiles: Int = 10, maxBytes: Int = 8_000_000) -> [[String: Any]] {
        guard let items = try? WorkspaceManager.listFiles() else { return [] }
        var out: [[String: Any]] = []
        var total = 0
        for item in items where (item["type"] as? String) == "file" {
            guard out.count < maxFiles, let rel = item["path"] as? String,
                  rel.lowercased().hasSuffix(".zip"),
                  let data = try? WorkspaceManager.readData(at: rel)
            else { continue }
            guard total + data.count <= maxBytes else { break }
            out.append(["path": rel, "base64": data.base64EncodedString()])
            total += data.count
        }
        return out
    }

    func startSession(
        runnerURL: String,
        runnerToken: String,
        prompt: String,
        systemPrompt: String,
        provider: AIProvider,
        apiKey: String,
        model: String,
        credentials: ToolCredentials,
        history: [[String: Any]] = [],
        includeWorkspaceFiles: Bool = true,
        binaries: [[String: Any]] = []
    ) async throws -> SessionStartResponse {
        guard let url = endpoint(base: runnerURL, path: "/sessions") else {
            throw RunnerError.message("URL del Runner inválida.")
        }

        var payload: [String: Any] = [
            "prompt": prompt,
            "systemPrompt": systemPrompt,
            "provider": mappedProvider(provider),
            "apiKey": apiKey,
            "model": model,
            "githubToken": credentials.githubToken,
            "driveToken": credentials.driveToken
        ]
        if !history.isEmpty { payload["history"] = history }
        if includeWorkspaceFiles {
            let seed = Self.workspaceSeedFiles()
            if !seed.isEmpty { payload["files"] = seed }
        }
        // Binarios (.zip) del workspace: el runner los escribe y los descomprime automáticamente.
        if !binaries.isEmpty {
            payload["binaries"] = binaries
        } else if includeWorkspaceFiles {
            let bins = Self.workspaceBinaries()
            if !bins.isEmpty { payload["binaries"] = bins }
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !runnerToken.trimmed.isEmpty {
            req.setValue("Bearer \(runnerToken.trimmed)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let msg = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? String
            throw RunnerError.message(msg ?? "No se pudo iniciar la sesión en el Runner.")
        }
        return try JSONDecoder().decode(SessionStartResponse.self, from: data)
    }

    /// Continúa una sesión existente con un nuevo mensaje (mismo workspace e historial en el runner).
    func sendMessage(
        runnerURL: String,
        runnerToken: String,
        sessionId: String,
        prompt: String,
        systemPrompt: String,
        provider: AIProvider,
        apiKey: String,
        model: String,
        credentials: ToolCredentials,
        binaries: [[String: Any]] = []
    ) async throws {
        guard let url = endpoint(base: runnerURL, path: "/sessions/\(sessionId)/message") else {
            throw RunnerError.message("URL del Runner inválida.")
        }
        var payload: [String: Any] = [
            "prompt": prompt,
            "systemPrompt": systemPrompt,
            "provider": mappedProvider(provider),
            "apiKey": apiKey,
            "model": model,
            "githubToken": credentials.githubToken,
            "driveToken": credentials.driveToken
        ]
        if !binaries.isEmpty { payload["binaries"] = binaries }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !runnerToken.trimmed.isEmpty {
            req.setValue("Bearer \(runnerToken.trimmed)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let msg = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? String
            throw RunnerError.message(msg ?? "No se pudo continuar la sesión del Runner.")
        }
    }

    func streamEvents(
        runnerURL: String,
        runnerToken: String,
        sessionId: String
    ) -> AsyncThrowingStream<Event, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let url = endpoint(base: runnerURL, path: "/sessions/\(sessionId)/stream") else {
                        throw RunnerError.message("URL de streaming del Runner inválida.")
                    }
                    var req = URLRequest(url: url)
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    if !runnerToken.trimmed.isEmpty {
                        req.setValue("Bearer \(runnerToken.trimmed)", forHTTPHeaderField: "Authorization")
                    }

                    let (bytes, response) = try await URLSession.shared.bytes(for: req)
                    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                        throw RunnerError.message("Error conectando al stream SSE del Runner.")
                    }

                    var currentEvent = ""
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        if line.hasPrefix("event:") {
                            currentEvent = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                        } else if line.hasPrefix("data:") {
                            let jsonStr = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                            if let event = parseSSE(event: currentEvent, dataString: jsonStr) {
                                continuation.yield(event)
                                if case .done = event { break }
                                if case .error = event { break }
                            }
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func queueMessage(runnerURL: String, runnerToken: String, sessionId: String, text: String) async throws {
        guard let url = endpoint(base: runnerURL, path: "/sessions/\(sessionId)/queue") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !runnerToken.trimmed.isEmpty {
            req.setValue("Bearer \(runnerToken.trimmed)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: ["text": text])
        _ = try await URLSession.shared.data(for: req)
    }

    func stopSession(runnerURL: String, runnerToken: String, sessionId: String) async {
        guard let url = endpoint(base: runnerURL, path: "/sessions/\(sessionId)/stop") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        if !runnerToken.trimmed.isEmpty {
            req.setValue("Bearer \(runnerToken.trimmed)", forHTTPHeaderField: "Authorization")
        }
        _ = try? await URLSession.shared.data(for: req)
    }

    private func endpoint(base: String, path: String) -> URL? {
        let clean = base.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !clean.isEmpty else { return nil }
        return URL(string: clean + path)
    }

    private func parseSSE(event: String, dataString: String) -> Event? {
        guard let data = dataString.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        switch event {
        case "step_start":
            let id = obj["id"] as? String ?? UUID().uuidString
            let kind = mapKind(obj["kind"] as? String ?? "workspace")
            let title = obj["title"] as? String ?? "Ejecutando…"
            let cmd = obj["command"] as? String
            let narrative = obj["narrative"] as? String
            return .stepStart(id: id, kind: kind, title: title, command: cmd, narrative: narrative)

        case "step_done":
            let id = obj["id"] as? String ?? UUID().uuidString
            let kind = mapKind(obj["kind"] as? String ?? "workspace")
            let title = obj["title"] as? String ?? "Completado"
            let cmd = obj["command"] as? String
            let exitCode = obj["exitCode"] as? Int
            let detail = obj["detail"] as? String
            let durationMs = obj["duration_ms"] as? Int
            return .stepDone(id: id, kind: kind, title: title, command: cmd, exitCode: exitCode, detail: detail, durationMs: durationMs)

        case "thinking":
            return .thinking(obj["text"] as? String ?? "")

        case "text":
            return .text(obj["text"] as? String ?? "")

        case "queued_applied":
            return .queuedApplied(obj["text"] as? String ?? "")

        case "subagent_start":
            return .subagent("Subagente: \(obj["task"] as? String ?? "")")

        case "subagent_done":
            return .subagent("Subagente terminó: \(obj["task"] as? String ?? "")")

        case "done":
            return .done

        case "error":
            return .error(obj["message"] as? String ?? "Error en el Runner.")

        default:
            return nil
        }
    }

    private func mapKind(_ raw: String) -> AgentStep.Kind {
        switch raw {
        case "command": return .command
        case "read_file": return .files
        case "edit_file": return .writing
        case "github": return .github
        case "drive": return .drive
        default: return .workspace
        }
    }

    private enum RunnerError: LocalizedError {
        case message(String)
        var errorDescription: String? {
            switch self {
            case .message(let text): return text
            }
        }
    }
}
