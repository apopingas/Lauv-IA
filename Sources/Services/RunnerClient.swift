import Foundation

/// Cliente HTTP + SSE para comunicarse con el servidor remoto `agent-runner`.
final class RunnerClient {
    static let shared = RunnerClient()

    private init() {}

    enum Event {
        case stepStart(id: String, kind: AgentStep.Kind, title: String, command: String?)
        case stepDone(id: String, kind: AgentStep.Kind, title: String, command: String?, exitCode: Int?, detail: String?)
        case thinking(String)
        case text(String)
        case queuedApplied(String)
        case done
        case error(String)
    }

    struct SessionStartResponse: Decodable {
        let sessionId: String
        let workspace: String
    }

    func startSession(
        runnerURL: String,
        runnerToken: String,
        prompt: String,
        systemPrompt: String,
        provider: AIProvider,
        apiKey: String,
        model: String,
        credentials: ToolCredentials
    ) async throws -> SessionStartResponse {
        guard let url = endpoint(base: runnerURL, path: "/sessions") else {
            throw RunnerError.message("URL del Runner inválida.")
        }

        let mappedProvider: String
        switch provider {
        case .gemini: mappedProvider = "gemini"
        case .nvidia: mappedProvider = "nvidia"
        case .groq: mappedProvider = "groq"
        }

        let payload: [String: Any] = [
            "prompt": prompt,
            "systemPrompt": systemPrompt,
            "provider": mappedProvider,
            "apiKey": apiKey,
            "model": model,
            "githubToken": credentials.githubToken,
            "driveToken": credentials.driveToken
        ]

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
            return .stepStart(id: id, kind: kind, title: title, command: cmd)

        case "step_done":
            let id = obj["id"] as? String ?? UUID().uuidString
            let kind = mapKind(obj["kind"] as? String ?? "workspace")
            let title = obj["title"] as? String ?? "Completado"
            let cmd = obj["command"] as? String
            let exitCode = obj["exitCode"] as? Int
            let detail = obj["detail"] as? String
            return .stepDone(id: id, kind: kind, title: title, command: cmd, exitCode: exitCode, detail: detail)

        case "thinking":
            return .thinking(obj["text"] as? String ?? "")

        case "text":
            return .text(obj["text"] as? String ?? "")

        case "queued_applied":
            return .queuedApplied(obj["text"] as? String ?? "")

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
