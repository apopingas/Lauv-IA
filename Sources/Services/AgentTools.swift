import Foundation

// MARK: - Credenciales de herramientas del agente

struct ToolCredentials: Sendable {
    let githubToken: String
    let driveToken: String

    var hasGitHub: Bool { !githubToken.trimmed.isEmpty }
    var hasDrive: Bool { !driveToken.trimmed.isEmpty }
    var hasAny: Bool { hasGitHub || hasDrive }

    static let empty = ToolCredentials(githubToken: "", driveToken: "")
}

struct ToolCallRequest: Sendable {
    let id: String
    let name: String
    let argumentsJSON: String
}

struct ToolExecutionResult: Sendable {
    let output: String
    let stepKind: AgentStep.Kind
    let stepTitle: String
}

// MARK: - Esquemas de herramientas (OpenAI / NVIDIA / Groq y Gemini)

enum AgentToolRegistry {
    struct Spec {
        let name: String
        let description: String
        let properties: [String: [String: Any]]
        let required: [String]
    }

    static func specs(for credentials: ToolCredentials) -> [Spec] {
        var list: [Spec] = []
        if credentials.hasGitHub { list.append(contentsOf: githubSpecs) }
        if credentials.hasDrive { list.append(contentsOf: driveSpecs) }
        return list
    }

    static func openAITools(for credentials: ToolCredentials) -> [[String: Any]] {
        specs(for: credentials).map { spec in
            [
                "type": "function",
                "function": [
                    "name": spec.name,
                    "description": spec.description,
                    "parameters": [
                        "type": "object",
                        "properties": spec.properties,
                        "required": spec.required
                    ] as [String: Any]
                ] as [String: Any]
            ]
        }
    }

    static func geminiTools(for credentials: ToolCredentials) -> [[String: Any]] {
        let declarations = specs(for: credentials).map { spec in
            var schema: [String: Any] = [
                "type": "OBJECT",
                "properties": spec.properties.mapValues { prop -> [String: Any] in
                    var copy = prop
                    if let t = copy["type"] as? String {
                        copy["type"] = t.uppercased()
                    }
                    return copy
                }
            ]
            if !spec.required.isEmpty {
                schema["required"] = spec.required
            }
            return [
                "name": spec.name,
                "description": spec.description,
                "parameters": schema
            ] as [String: Any]
        }
        return declarations.isEmpty ? [] : [["functionDeclarations": declarations]]
    }

    private static let githubSpecs: [Spec] = [
        Spec(
            name: "github_list_repos",
            description: "Lista los repositorios de GitHub del usuario autenticado.",
            properties: [
                "limit": ["type": "integer", "description": "Máximo de repositorios a devolver (por defecto 20)."]
            ],
            required: []
        ),
        Spec(
            name: "github_list_files",
            description: "Lista archivos y carpetas en una ruta de un repositorio de GitHub.",
            properties: [
                "owner": ["type": "string", "description": "Dueño del repositorio (usuario u organización)."],
                "repo": ["type": "string", "description": "Nombre del repositorio."],
                "path": ["type": "string", "description": "Ruta dentro del repo (vacío para la raíz)."]
            ],
            required: ["owner", "repo"]
        ),
        Spec(
            name: "github_read_file",
            description: "Lee el contenido de un archivo de texto o código en un repositorio de GitHub.",
            properties: [
                "owner": ["type": "string", "description": "Dueño del repositorio."],
                "repo": ["type": "string", "description": "Nombre del repositorio."],
                "path": ["type": "string", "description": "Ruta exacta del archivo."]
            ],
            required: ["owner", "repo", "path"]
        ),
        Spec(
            name: "github_write_file",
            description: "Crea o modifica un archivo en un repositorio de GitHub haciendo un commit directo.",
            properties: [
                "owner": ["type": "string", "description": "Dueño del repositorio."],
                "repo": ["type": "string", "description": "Nombre del repositorio."],
                "path": ["type": "string", "description": "Ruta del archivo a crear o actualizar."],
                "content": ["type": "string", "description": "Contenido completo nuevo del archivo."],
                "message": ["type": "string", "description": "Mensaje corto de commit."]
            ],
            required: ["owner", "repo", "path", "content", "message"]
        )
    ]

    private static let driveSpecs: [Spec] = [
        Spec(
            name: "drive_list_files",
            description: "Lista o busca archivos y carpetas en Google Drive. Devuelve id, nombre, tipo (carpeta o archivo), padres y si es propio (ownedByMe) o compartido.",
            properties: [
                "query": ["type": "string", "description": "Texto para filtrar por nombre (opcional)."],
                "folder_id": ["type": "string", "description": "ID de carpeta para listar solo su contenido (usa 'root' para la raíz, o vacío para buscar en todo Drive)."]
            ],
            required: []
        ),
        Spec(
            name: "drive_create_folder",
            description: "Crea una carpeta nueva en Google Drive.",
            properties: [
                "name": ["type": "string", "description": "Nombre de la carpeta."],
                "parent_id": ["type": "string", "description": "ID de la carpeta padre (opcional)."]
            ],
            required: ["name"]
        ),
        Spec(
            name: "drive_move_file",
            description: "Mueve un archivo o carpeta de Google Drive a otra carpeta destino.",
            properties: [
                "file_id": ["type": "string", "description": "ID del archivo o carpeta a mover."],
                "destination_folder_id": ["type": "string", "description": "ID de la carpeta destino."]
            ],
            required: ["file_id", "destination_folder_id"]
        ),
        Spec(
            name: "drive_rename_file",
            description: "Cambia el nombre de un archivo o carpeta en Google Drive.",
            properties: [
                "file_id": ["type": "string", "description": "ID del archivo o carpeta."],
                "new_name": ["type": "string", "description": "Nuevo nombre."]
            ],
            required: ["file_id", "new_name"]
        ),
        Spec(
            name: "drive_read_file",
            description: "Lee el contenido de texto de un documento de Google Docs o archivo de texto en Google Drive.",
            properties: [
                "file_id": ["type": "string", "description": "ID del archivo en Google Drive."]
            ],
            required: ["file_id"]
        ),
        Spec(
            name: "drive_write_file",
            description: "Crea un archivo de texto/Markdown nuevo o actualiza el contenido de uno existente en Google Drive.",
            properties: [
                "file_id": ["type": "string", "description": "ID del archivo a sobrescribir (omitir para crear uno nuevo)."],
                "name": ["type": "string", "description": "Nombre del archivo (necesario si se crea uno nuevo)."],
                "content": ["type": "string", "description": "Contenido de texto del archivo."],
                "parent_id": ["type": "string", "description": "ID de carpeta padre al crear un archivo nuevo (opcional)."]
            ],
            required: ["content"]
        )
    ]
}

// MARK: - Ejecutor de herramientas

enum AgentToolExecutor {
    static func preview(for call: ToolCallRequest) -> (kind: AgentStep.Kind, title: String) {
        let args = (try? JSONSerialization.jsonObject(with: Data(call.argumentsJSON.utf8))) as? [String: Any] ?? [:]
        switch call.name {
        case "github_list_repos":
            return (.github, "Buscando repositorios en GitHub…")
        case "github_list_files":
            let repo = args["repo"] as? String ?? "repositorio"
            return (.github, "Explorando \(repo) en GitHub…")
        case "github_read_file":
            let path = args["path"] as? String ?? "archivo"
            let file = (path as NSString).lastPathComponent
            return (.github, "Leyendo \(file)…")
        case "github_write_file":
            let path = args["path"] as? String ?? "archivo"
            let file = (path as NSString).lastPathComponent
            return (.github, "Actualizando \(file)…")
        case "drive_list_files":
            return (.drive, "Revisando Google Drive…")
        case "drive_create_folder":
            let name = args["name"] as? String ?? "carpeta"
            return (.drive, "Creando carpeta «\(name)»…")
        case "drive_move_file":
            return (.drive, "Moviendo archivo en Drive…")
        case "drive_rename_file":
            let name = args["new_name"] as? String ?? "archivo"
            return (.drive, "Renombrando a «\(name)»…")
        case "drive_read_file":
            return (.drive, "Leyendo archivo de Drive…")
        case "drive_write_file":
            let name = args["name"] as? String ?? "archivo"
            let isUpdate = (args["file_id"] as? String)?.trimmed.isEmpty == false
            return (.drive, isUpdate ? "Actualizando archivo en Drive…" : "Creando «\(name)» en Drive…")
        default:
            return (.thinking, "Ejecutando \(call.name)…")
        }
    }

    static func execute(_ call: ToolCallRequest, credentials: ToolCredentials) async -> ToolExecutionResult {
        let args = (try? JSONSerialization.jsonObject(with: Data(call.argumentsJSON.utf8))) as? [String: Any] ?? [:]

        do {
            switch call.name {
            case "github_list_repos":
                let limit = args["limit"] as? Int ?? 20
                let out = try await GitHubClient.listRepos(token: credentials.githubToken, limit: limit)
                return ToolExecutionResult(output: out, stepKind: .github, stepTitle: "GitHub: repositorios")

            case "github_list_files":
                let owner = args["owner"] as? String ?? ""
                let repo = args["repo"] as? String ?? ""
                let path = args["path"] as? String ?? ""
                let out = try await GitHubClient.listFiles(token: credentials.githubToken, owner: owner, repo: repo, path: path)
                return ToolExecutionResult(output: out, stepKind: .github, stepTitle: "GitHub: \(repo)")

            case "github_read_file":
                let owner = args["owner"] as? String ?? ""
                let repo = args["repo"] as? String ?? ""
                let path = args["path"] as? String ?? ""
                let out = try await GitHubClient.readFile(token: credentials.githubToken, owner: owner, repo: repo, path: path)
                let file = (path as NSString).lastPathComponent
                return ToolExecutionResult(output: out, stepKind: .github, stepTitle: "Leyó \(file)")

            case "github_write_file":
                let owner = args["owner"] as? String ?? ""
                let repo = args["repo"] as? String ?? ""
                let path = args["path"] as? String ?? ""
                let content = args["content"] as? String ?? ""
                let message = args["message"] as? String ?? "Update \(path)"
                let out = try await GitHubClient.writeFile(
                    token: credentials.githubToken,
                    owner: owner,
                    repo: repo,
                    path: path,
                    content: content,
                    message: message
                )
                let file = (path as NSString).lastPathComponent
                return ToolExecutionResult(output: out, stepKind: .github, stepTitle: "Editó \(file)")

            case "drive_list_files":
                let query = args["query"] as? String
                let folderID = args["folder_id"] as? String
                let out = try await GoogleDriveClient.listFiles(token: credentials.driveToken, query: query, folderID: folderID)
                return ToolExecutionResult(output: out, stepKind: .drive, stepTitle: "Revisó Google Drive")

            case "drive_create_folder":
                let name = args["name"] as? String ?? "Nueva carpeta"
                let parentID = args["parent_id"] as? String
                let out = try await GoogleDriveClient.createFolder(token: credentials.driveToken, name: name, parentID: parentID)
                return ToolExecutionResult(output: out, stepKind: .drive, stepTitle: "Creó carpeta «\(name)»")

            case "drive_move_file":
                let fileID = args["file_id"] as? String ?? ""
                let destID = args["destination_folder_id"] as? String ?? ""
                let out = try await GoogleDriveClient.moveFile(token: credentials.driveToken, fileID: fileID, destinationFolderID: destID)
                return ToolExecutionResult(output: out, stepKind: .drive, stepTitle: "Movió archivo en Drive")

            case "drive_rename_file":
                let fileID = args["file_id"] as? String ?? ""
                let newName = args["new_name"] as? String ?? ""
                let out = try await GoogleDriveClient.renameFile(token: credentials.driveToken, fileID: fileID, newName: newName)
                return ToolExecutionResult(output: out, stepKind: .drive, stepTitle: "Renombró a «\(newName)»")

            case "drive_read_file":
                let fileID = args["file_id"] as? String ?? ""
                let out = try await GoogleDriveClient.readFile(token: credentials.driveToken, fileID: fileID)
                return ToolExecutionResult(output: out, stepKind: .drive, stepTitle: "Leyó archivo de Drive")

            case "drive_write_file":
                let fileID = args["file_id"] as? String
                let name = args["name"] as? String ?? "Nota.txt"
                let content = args["content"] as? String ?? ""
                let parentID = args["parent_id"] as? String
                let out = try await GoogleDriveClient.writeFile(
                    token: credentials.driveToken,
                    fileID: fileID,
                    name: name,
                    content: content,
                    parentID: parentID
                )
                return ToolExecutionResult(output: out, stepKind: .drive, stepTitle: fileID == nil ? "Creó «\(name)» en Drive" : "Actualizó archivo en Drive")

            default:
                return ToolExecutionResult(
                    output: "Error: herramienta desconocida (\(call.name)).",
                    stepKind: .thinking,
                    stepTitle: call.name
                )
            }
        } catch {
            let kind: AgentStep.Kind = call.name.hasPrefix("github_") ? .github : .drive
            return ToolExecutionResult(
                output: "Error ejecutando \(call.name): \(error.localizedDescription)",
                stepKind: kind,
                stepTitle: "Error en \(call.name)"
            )
        }
    }
}

// MARK: - Cliente GitHub REST API

private enum GitHubClient {
    static func listRepos(token: String, limit: Int) async throws -> String {
        let clamped = min(max(limit, 1), 50)
        let data = try await request(
            url: "https://api.github.com/user/repos?sort=updated&per_page=\(clamped)",
            token: token
        )
        let items = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
        let summary: [[String: Any]] = items.map { repo in
            [
                "full_name": repo["full_name"] as? String ?? "",
                "private": repo["private"] as? Bool ?? false,
                "default_branch": repo["default_branch"] as? String ?? "main",
                "description": repo["description"] as? String ?? ""
            ]
        }
        return jsonString(summary)
    }

    static func listFiles(token: String, owner: String, repo: String, path: String) async throws -> String {
        let cleanPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let encodedPath = cleanPath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? cleanPath
        let suffix = encodedPath.isEmpty ? "" : "/\(encodedPath)"
        let data = try await request(
            url: "https://api.github.com/repos/\(owner)/\(repo)/contents\(suffix)",
            token: token
        )
        let items = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
        let summary: [[String: Any]] = items.map { item in
            [
                "name": item["name"] as? String ?? "",
                "path": item["path"] as? String ?? "",
                "type": item["type"] as? String ?? "",
                "size": item["size"] as? Int ?? 0
            ]
        }
        return jsonString(summary)
    }

    static func readFile(token: String, owner: String, repo: String, path: String) async throws -> String {
        let cleanPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let encodedPath = cleanPath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? cleanPath
        let data = try await request(
            url: "https://api.github.com/repos/\(owner)/\(repo)/contents/\(encodedPath)",
            token: token
        )
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let encoded = json["content"] as? String
        else {
            throw ToolError.message("No se pudo leer el archivo \(path).")
        }
        let cleaned = encoded.replacingOccurrences(of: "\n", with: "")
        guard let raw = Data(base64Encoded: cleaned),
              let text = String(data: raw, encoding: .utf8)
        else {
            throw ToolError.message("El archivo \(path) es binario o no es UTF-8.")
        }
        return String(text.prefix(40_000))
    }

    static func writeFile(token: String, owner: String, repo: String, path: String, content: String, message: String) async throws -> String {
        let cleanPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let encodedPath = cleanPath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? cleanPath
        let urlString = "https://api.github.com/repos/\(owner)/\(repo)/contents/\(encodedPath)"

        // Obtener SHA actual si el archivo ya existe (GitHub lo exige para actualizar).
        var existingSHA: String?
        if let existingData = try? await request(url: urlString, token: token),
           let existingJSON = (try? JSONSerialization.jsonObject(with: existingData)) as? [String: Any] {
            existingSHA = existingJSON["sha"] as? String
        }

        var body: [String: Any] = [
            "message": message,
            "content": Data(content.utf8).base64EncodedString()
        ]
        if let existingSHA { body["sha"] = existingSHA }

        _ = try await request(url: urlString, method: "PUT", body: body, token: token)
        return jsonString(["ok": true, "path": cleanPath, "commit_message": message])
    }

    private static func request(url: String, method: String = "GET", body: [String: Any]? = nil, token: String) async throws -> Data {
        guard let urlObj = URL(string: url) else { throw ToolError.message("URL inválida.") }
        var req = URLRequest(url: urlObj)
        req.httpMethod = method
        req.setValue("Bearer \(token.trimmed)", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let msg = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["message"] as? String
            throw ToolError.message(msg ?? "Error de GitHub API.")
        }
        return data
    }
}

// MARK: - Cliente Google Drive REST API

private enum GoogleDriveClient {
    static func listFiles(token: String, query: String?, folderID: String?) async throws -> String {
        var clauses = ["trashed = false"]
        if let folderID, !folderID.trimmed.isEmpty {
            let clean = folderID.trimmed.replacingOccurrences(of: "'", with: "\\'")
            clauses.append("'\(clean)' in parents")
        }
        if let query, !query.trimmed.isEmpty {
            let clean = query.trimmed.replacingOccurrences(of: "'", with: "\\'")
            clauses.append("name contains '\(clean)'")
        }

        var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        components.queryItems = [
            URLQueryItem(name: "q", value: clauses.joined(separator: " and ")),
            URLQueryItem(name: "pageSize", value: "40"),
            URLQueryItem(name: "fields", value: "files(id,name,mimeType,parents,ownedByMe,shared)")
        ]
        let data = try await request(url: components.url!, token: token)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let files = json?["files"] as? [[String: Any]] ?? []
        return jsonString(files)
    }

    static func createFolder(token: String, name: String, parentID: String?) async throws -> String {
        var body: [String: Any] = [
            "name": name,
            "mimeType": "application/vnd.google-apps.folder"
        ]
        if let parentID, !parentID.trimmed.isEmpty {
            body["parents"] = [parentID.trimmed]
        }
        let url = URL(string: "https://www.googleapis.com/drive/v3/files?fields=id,name")!
        let data = try await request(url: url, method: "POST", body: body, token: token)
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    static func moveFile(token: String, fileID: String, destinationFolderID: String) async throws -> String {
        let metaURL = URL(string: "https://www.googleapis.com/drive/v3/files/\(fileID)?fields=id,name,parents")!
        let metaData = try await request(url: metaURL, token: token)
        let meta = (try? JSONSerialization.jsonObject(with: metaData)) as? [String: Any]
        let previousParents = (meta?["parents"] as? [String] ?? []).joined(separator: ",")

        var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files/\(fileID)")!
        var items = [
            URLQueryItem(name: "addParents", value: destinationFolderID.trimmed),
            URLQueryItem(name: "fields", value: "id,name,parents")
        ]
        if !previousParents.isEmpty {
            items.append(URLQueryItem(name: "removeParents", value: previousParents))
        }
        components.queryItems = items

        let data = try await request(url: components.url!, method: "PATCH", body: [:], token: token)
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    static func renameFile(token: String, fileID: String, newName: String) async throws -> String {
        let url = URL(string: "https://www.googleapis.com/drive/v3/files/\(fileID)?fields=id,name")!
        let data = try await request(url: url, method: "PATCH", body: ["name": newName], token: token)
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    static func readFile(token: String, fileID: String) async throws -> String {
        let metaURL = URL(string: "https://www.googleapis.com/drive/v3/files/\(fileID)?fields=id,name,mimeType")!
        let metaData = try await request(url: metaURL, token: token)
        let meta = (try? JSONSerialization.jsonObject(with: metaData)) as? [String: Any]
        let mime = meta?["mimeType"] as? String ?? ""

        let contentURL: URL
        if mime == "application/vnd.google-apps.document" {
            contentURL = URL(string: "https://www.googleapis.com/drive/v3/files/\(fileID)/export?mimeType=text/plain")!
        } else if mime == "application/vnd.google-apps.spreadsheet" {
            contentURL = URL(string: "https://www.googleapis.com/drive/v3/files/\(fileID)/export?mimeType=text/csv")!
        } else {
            contentURL = URL(string: "https://www.googleapis.com/drive/v3/files/\(fileID)?alt=media")!
        }

        let data = try await request(url: contentURL, token: token)
        guard let text = String(data: data, encoding: .utf8) else {
            throw ToolError.message("El archivo no es texto legible.")
        }
        return String(text.prefix(40_000))
    }

    static func writeFile(token: String, fileID: String?, name: String, content: String, parentID: String?) async throws -> String {
        if let fileID, !fileID.trimmed.isEmpty {
            let url = URL(string: "https://www.googleapis.com/upload/drive/v3/files/\(fileID.trimmed)?uploadType=media")!
            let data = try await uploadRaw(url: url, method: "PATCH", content: content, token: token)
            return String(data: data, encoding: .utf8) ?? "{}"
        }

        var metadata: [String: Any] = ["name": name, "mimeType": "text/plain"]
        if let parentID, !parentID.trimmed.isEmpty {
            metadata["parents"] = [parentID.trimmed]
        }
        let boundary = "LauvDriveBoundary-\(UUID().uuidString)"
        let metaJSON = try JSONSerialization.data(withJSONObject: metadata)

        var body = Data()
        body.append(Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
        body.append(metaJSON)
        body.append(Data("\r\n--\(boundary)\r\nContent-Type: text/plain; charset=UTF-8\r\n\r\n".utf8))
        body.append(Data(content.utf8))
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        let url = URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id,name")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token.trimmed)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ToolError.message("No se pudo crear el archivo en Google Drive.")
        }
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    private static func request(url: URL, method: String = "GET", body: [String: Any]? = nil, token: String) async throws -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(token.trimmed)", forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let errObj = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? [String: Any]
            let msg = errObj?["message"] as? String
            throw ToolError.message(msg ?? "Error de Google Drive (revisa o renueva tu token).")
        }
        return data
    }

    private static func uploadRaw(url: URL, method: String, content: String, token: String) async throws -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(token.trimmed)", forHTTPHeaderField: "Authorization")
        req.setValue("text/plain; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(content.utf8)
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ToolError.message("No se pudo actualizar el archivo en Google Drive.")
        }
        return data
    }
}

private enum ToolError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

private func jsonString(_ object: Any) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
          let text = String(data: data, encoding: .utf8)
    else { return "{}" }
    return text
}
