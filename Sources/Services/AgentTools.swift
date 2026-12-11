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
    var thoughtSignature: String? = nil
}

struct ToolExecutionResult: Sendable {
    let output: String
    let stepKind: AgentStep.Kind
    let stepTitle: String
    var createdArtifact: ArtifactItem? = nil
    var createdFile: GeneratedFile? = nil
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
        list.append(contentsOf: artifactSpecs)
        list.append(contentsOf: skillSpecs)
        list.append(contentsOf: workspaceSpecs)
        list.append(contentsOf: browserSpecs)
        list.append(contentsOf: codeSpecs)
        list.append(contentsOf: memorySpecs)
        list.append(contentsOf: appleSpecs)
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

    private static let artifactSpecs: [Spec] = [
        Spec(
            name: "create_file",
            description: "Genera CUALQUIER tipo de archivo real (.pdf, .docx, .csv, .json, .html, .py, .swift, .js, .ts, .md, .txt, .svg, .xml, .yaml, .sql, .sh, .ics, .zip, etc.) y lo entrega al usuario en una tarjeta lista para compartir o guardar. Para .pdf y .docx escribe el contenido en Markdown y la app lo convierte a PDF/Word real.",
            properties: [
                "filename": ["type": "string", "description": "Nombre del archivo con extensión (ej. 'reporte.pdf', 'datos.csv', 'script.py', 'contrato.docx')."],
                "content": ["type": "string", "description": "Contenido completo del archivo (texto, Markdown para PDF/DOCX, código, CSV, JSON, o Base64 si is_base64 es true)."],
                "summary": ["type": "string", "description": "Descripción corta opcional del archivo."],
                "is_base64": ["type": "boolean", "description": "Opcional: true solo si `content` viene codificado en Base64 binario."]
            ],
            required: ["filename", "content"]
        ),
        Spec(
            name: "create_artifact",
            description: "Crea un Artifact visual o interactivo (página HTML/CSS/JS completa, diagrama SVG, documento Markdown o código) que se muestra como tarjeta en el chat y se abre con visor nativo en la app.",
            properties: [
                "title": ["type": "string", "description": "Título corto y claro del Artifact."],
                "kind": ["type": "string", "description": "Tipo: 'html', 'svg', 'markdown' o 'code'."],
                "content": ["type": "string", "description": "Contenido completo del Artifact (HTML autocontenido con CSS/JS si es 'html')."],
                "summary": ["type": "string", "description": "Resumen corto de 3-6 palabras (opcional)."],
                "language": ["type": "string", "description": "Lenguaje si es tipo 'code' (opcional, ej. 'swift', 'python')."]
            ],
            required: ["title", "kind", "content"]
        )
    ]

    private static let skillSpecs: [Spec] = [
        Spec(
            name: "read_skill",
            description: "Carga las instrucciones completas (SKILL.md) de un skill instalado por su nombre.",
            properties: [
                "name": ["type": "string", "description": "Nombre del skill a leer."]
            ],
            required: ["name"]
        ),
        Spec(
            name: "save_skill",
            description: "Guarda o actualiza un skill (habilidad reutilizable en formato SKILL.md) para que Lauv lo recuerde en futuras conversaciones.",
            properties: [
                "name": ["type": "string", "description": "Identificador corto del skill (ej. 'revisar-codigo')."],
                "description": ["type": "string", "description": "Descripción breve de cuándo usar este skill."],
                "instructions": ["type": "string", "description": "Instrucciones detalladas en Markdown."]
            ],
            required: ["name", "description", "instructions"]
        )
    ]

    private static let workspaceSpecs: [Spec] = [
        Spec(
            name: "workspace_download_url",
            description: "Descarga un archivo (como un .zip de kit/skill o documento) desde una URL pública https/http directamente al workspace local.",
            properties: [
                "url": ["type": "string", "description": "URL completa del archivo a descargar."],
                "filename": ["type": "string", "description": "Nombre/ruta relativa con la que guardarlo en el workspace (opcional, ej. 'skill.zip')."]
            ],
            required: ["url"]
        ),
        Spec(
            name: "workspace_list",
            description: "Lista los archivos y carpetas en el workspace local del dispositivo (donde se guardan los .zip adjuntos o descargados).",
            properties: [
                "subpath": ["type": "string", "description": "Subcarpeta relativa dentro del workspace (vacío para la raíz)."]
            ],
            required: []
        ),
        Spec(
            name: "workspace_unzip",
            description: "Descomprime un archivo .zip del workspace local a una carpeta.",
            properties: [
                "zip_path": ["type": "string", "description": "Ruta relativa del .zip en el workspace (ej. 'proyecto.zip')."],
                "destination_folder": ["type": "string", "description": "Carpeta destino dentro del workspace (opcional; por defecto usa el nombre del zip)."]
            ],
            required: ["zip_path"]
        ),
        Spec(
            name: "workspace_read",
            description: "Lee un archivo de texto del workspace local CON numeración de líneas y por rangos (start_line/end_line opcionales) para no saturar el contexto en archivos grandes.",
            properties: [
                "path": ["type": "string", "description": "Ruta relativa del archivo en el workspace."],
                "start_line": ["type": "integer", "description": "Línea inicial (1-indexada, opcional)."],
                "end_line": ["type": "integer", "description": "Línea final (opcional)."]
            ],
            required: ["path"]
        ),
        Spec(
            name: "workspace_write",
            description: "Crea o sobrescribe un archivo de texto completo en el workspace local. Para cambios pequeños prefiere `workspace_patch`.",
            properties: [
                "path": ["type": "string", "description": "Ruta relativa del archivo en el workspace."],
                "content": ["type": "string", "description": "Contenido completo del archivo."]
            ],
            required: ["path", "content"]
        ),
        Spec(
            name: "workspace_patch",
            description: "Reemplaza UN bloque exacto de texto dentro de un archivo existente del workspace (edición precisa sin reescribir todo el archivo). El bloque debe coincidir tal cual con el contenido leído con `workspace_read`.",
            properties: [
                "path": ["type": "string", "description": "Ruta relativa del archivo."],
                "target_content": ["type": "string", "description": "Fragmento exacto actual a reemplazar."],
                "replacement_content": ["type": "string", "description": "Nuevo fragmento de reemplazo."]
            ],
            required: ["path", "target_content", "replacement_content"]
        ),
        Spec(
            name: "workspace_search",
            description: "Busca texto literal (sin distinguir mayúsculas) en los archivos de texto del workspace local, como `rg`/`grep`: devuelve ruta, línea y fragmento. Úsala para encontrar dónde está definido/usado algo antes de leer archivos enteros.",
            properties: [
                "query": ["type": "string", "description": "Texto literal a buscar."],
                "subpath": ["type": "string", "description": "Subcarpeta donde buscar (vacío = todo el workspace)."]
            ],
            required: ["query"]
        ),
        Spec(
            name: "workspace_zip",
            description: "Comprime una carpeta del workspace local en un nuevo archivo .zip.",
            properties: [
                "folder_path": ["type": "string", "description": "Ruta relativa de la carpeta a comprimir (vacío para todo el workspace)."],
                "output_zip_path": ["type": "string", "description": "Nombre/ruta del .zip resultante (ej. 'proyecto_editado.zip')."]
            ],
            required: ["folder_path", "output_zip_path"]
        )
    ]

    private static let browserSpecs: [Spec] = [
        Spec(
            name: "browser_navigate",
            description: "Abre una URL en el navegador integrado de la app y devuelve el título y texto visible.",
            properties: [
                "url": ["type": "string", "description": "URL a abrir (ej. https://example.com)."]
            ],
            required: ["url"]
        ),
        Spec(
            name: "browser_get_page_info",
            description: "Lista los enlaces, campos de formulario y botones disponibles en la página actual del navegador.",
            properties: [:],
            required: []
        ),
        Spec(
            name: "browser_extract",
            description: "Extrae el texto visible de la página actual (o de un selector CSS específico).",
            properties: [
                "selector": ["type": "string", "description": "Selector CSS opcional (vacío para todo el body)."]
            ],
            required: []
        ),
        Spec(
            name: "browser_click",
            description: "Hace clic en un elemento de la página actual usando un selector CSS o texto del botón/enlace.",
            properties: [
                "selector": ["type": "string", "description": "Selector CSS o texto visible del enlace/botón."]
            ],
            required: ["selector"]
        ),
        Spec(
            name: "browser_input",
            description: "Escribe texto dentro de un input o textarea en la página actual del navegador.",
            properties: [
                "selector": ["type": "string", "description": "Selector CSS del campo."],
                "text": ["type": "string", "description": "Texto a escribir."]
            ],
            required: ["selector", "text"]
        ),
        Spec(
            name: "browser_scroll",
            description: "Desplaza la página actual del navegador hacia arriba ('up') o abajo ('down').",
            properties: [
                "direction": ["type": "string", "description": "'down' o 'up'."]
            ],
            required: ["direction"]
        ),
        Spec(
            name: "browser_execute_js",
            description: "Ejecuta JavaScript dentro de la página actualmente abierta en el navegador.",
            properties: [
                "script": ["type": "string", "description": "Código JavaScript a evaluar en la página."]
            ],
            required: ["script"]
        )
    ]

    private static let codeSpecs: [Spec] = [
        Spec(
            name: "execute_javascript",
            description: "Ejecuta código JavaScript directamente en el iPhone (sandbox aislado con async/await y console.log) para cálculos, análisis de datos o pruebas rápidas.",
            properties: [
                "code": ["type": "string", "description": "Código JavaScript a ejecutar (puede usar return y await)."]
            ],
            required: ["code"]
        )
    ]

    private static let memorySpecs: [Spec] = [
        Spec(
            name: "search_sessions",
            description: "Busca en conversaciones pasadas guardadas en el iPhone usando búsqueda semántica local (NaturalLanguage) y palabras clave.",
            properties: [
                "query": ["type": "string", "description": "Tema o pregunta a recordar de chats anteriores."],
                "limit": ["type": "integer", "description": "Máximo de resultados (por defecto 5)."]
            ],
            required: ["query"]
        ),
        Spec(
            name: "recall_session",
            description: "Recupera los mensajes de una conversación pasada encontrada con search_sessions.",
            properties: [
                "session_id": ["type": "string", "description": "UUID de la sesión a recuperar."]
            ],
            required: ["session_id"]
        )
    ]

    private static let appleSpecs: [Spec] = [
        Spec(
            name: "clipboard_read",
            description: "Lee el texto actual guardado en el portapapeles del iPhone.",
            properties: [:],
            required: []
        ),
        Spec(
            name: "clipboard_write",
            description: "Copia texto al portapapeles del iPhone.",
            properties: [
                "text": ["type": "string", "description": "Texto a copiar."]
            ],
            required: ["text"]
        ),
        Spec(
            name: "calendar_list_events",
            description: "Lista los próximos eventos del calendario del iPhone.",
            properties: [
                "days_ahead": ["type": "integer", "description": "Días hacia adelante a consultar (por defecto 7)."]
            ],
            required: []
        ),
        Spec(
            name: "calendar_create_event",
            description: "Crea un evento nuevo en el calendario del iPhone.",
            properties: [
                "title": ["type": "string", "description": "Título del evento."],
                "start_iso": ["type": "string", "description": "Fecha y hora de inicio en formato ISO8601 o 'yyyy-MM-dd HH:mm'."],
                "duration_minutes": ["type": "integer", "description": "Duración en minutos (por defecto 60)."],
                "notes": ["type": "string", "description": "Notas opcionales."]
            ],
            required: ["title", "start_iso"]
        ),
        Spec(
            name: "reminders_list",
            description: "Lista los recordatorios pendientes del iPhone.",
            properties: [
                "include_completed": ["type": "boolean", "description": "Incluir completados (por defecto false)."]
            ],
            required: []
        ),
        Spec(
            name: "reminders_create",
            description: "Crea un recordatorio nuevo en la app Recordatorios del iPhone.",
            properties: [
                "title": ["type": "string", "description": "Título del recordatorio."],
                "due_iso": ["type": "string", "description": "Fecha límite opcional (ISO8601 o 'yyyy-MM-dd HH:mm')."],
                "notes": ["type": "string", "description": "Notas opcionales."]
            ],
            required: ["title"]
        ),
        Spec(
            name: "notification_schedule",
            description: "Programa una notificación local en el iPhone.",
            properties: [
                "title": ["type": "string", "description": "Título de la notificación."],
                "body": ["type": "string", "description": "Texto de la notificación."],
                "delay_seconds": ["type": "integer", "description": "Segundos hasta mostrarla (por defecto 5)."]
            ],
            required: ["title", "body"]
        )
    ]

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
            description: "Crea o modifica un archivo en un repositorio de GitHub haciendo un commit directo. Puede recibir `content` directo o `workspace_path` para subir un archivo del workspace local.",
            properties: [
                "owner": ["type": "string", "description": "Dueño del repositorio."],
                "repo": ["type": "string", "description": "Nombre del repositorio."],
                "path": ["type": "string", "description": "Ruta del archivo a crear o actualizar en el repo."],
                "content": ["type": "string", "description": "Contenido completo nuevo del archivo (si no se usa workspace_path)."],
                "workspace_path": ["type": "string", "description": "Ruta relativa en el workspace local cuyo archivo se subirá al repo."],
                "branch": ["type": "string", "description": "Rama destino (opcional; por defecto la rama principal)."],
                "message": ["type": "string", "description": "Mensaje corto de commit."]
            ],
            required: ["owner", "repo", "path", "message"]
        ),
        Spec(
            name: "github_create_branch",
            description: "Crea una rama nueva en un repositorio de GitHub a partir de una rama base (por defecto 'main').",
            properties: [
                "owner": ["type": "string", "description": "Dueño del repositorio."],
                "repo": ["type": "string", "description": "Nombre del repositorio."],
                "branch": ["type": "string", "description": "Nombre de la nueva rama."],
                "from_branch": ["type": "string", "description": "Rama base (opcional, por defecto 'main')."]
            ],
            required: ["owner", "repo", "branch"]
        ),
        Spec(
            name: "github_create_pull_request",
            description: "Abre un Pull Request en un repositorio de GitHub.",
            properties: [
                "owner": ["type": "string", "description": "Dueño del repositorio."],
                "repo": ["type": "string", "description": "Nombre del repositorio."],
                "title": ["type": "string", "description": "Título del Pull Request."],
                "head": ["type": "string", "description": "Rama con los cambios."],
                "base": ["type": "string", "description": "Rama destino (opcional, por defecto 'main')."],
                "body": ["type": "string", "description": "Descripción del Pull Request (opcional)."]
            ],
            required: ["owner", "repo", "title", "head"]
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
        ),
        Spec(
            name: "drive_download_file",
            description: "Descarga un archivo de Google Drive (por ejemplo un .zip) al workspace local para poder descomprimirlo o editarlo.",
            properties: [
                "file_id": ["type": "string", "description": "ID del archivo en Google Drive."],
                "workspace_path": ["type": "string", "description": "Ruta relativa donde guardarlo en el workspace (opcional; por defecto usa el nombre del archivo en Drive)."]
            ],
            required: ["file_id"]
        ),
        Spec(
            name: "drive_upload_workspace_file",
            description: "Sube un archivo del workspace local (por ejemplo un .zip comprimido o archivo editado) a Google Drive.",
            properties: [
                "workspace_path": ["type": "string", "description": "Ruta relativa del archivo en el workspace local."],
                "file_id": ["type": "string", "description": "ID de un archivo existente en Drive si se quiere sobrescribir (opcional)."],
                "name": ["type": "string", "description": "Nombre con el que se guardará en Drive (opcional)."],
                "parent_id": ["type": "string", "description": "ID de carpeta padre en Drive (opcional)."]
            ],
            required: ["workspace_path"]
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
        case "github_create_branch":
            let branch = args["branch"] as? String ?? "rama"
            return (.github, "Creando rama «\(branch)»…")
        case "github_create_pull_request":
            let title = args["title"] as? String ?? "PR"
            return (.github, "Abriendo PR «\(title)»…")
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
        case "drive_download_file":
            return (.drive, "Descargando archivo de Drive…")
        case "drive_upload_workspace_file":
            let path = args["workspace_path"] as? String ?? "archivo"
            let file = (path as NSString).lastPathComponent
            return (.drive, "Subiendo \(file) a Drive…")
        case "read_skill":
            let name = args["name"] as? String ?? "skill"
            return (.skill, "Leyendo skill «\(name)»…")
        case "save_skill":
            let name = args["name"] as? String ?? "skill"
            return (.skill, "Guardando skill «\(name)»…")
        case "create_file":
            let name = args["filename"] as? String ?? "archivo"
            return (.files, "Generando \(name)…")
        case "create_artifact":
            let title = args["title"] as? String ?? "Artifact"
            return (.artifact, "Creando «\(title)»…")
        case "workspace_download_url":
            return (.workspace, "Descargando archivo…")
        case "workspace_list":
            return (.workspace, "Explorando workspace local…")
        case "workspace_unzip":
            let path = args["zip_path"] as? String ?? "archivo.zip"
            let file = (path as NSString).lastPathComponent
            return (.workspace, "Descomprimiendo \(file)…")
        case "workspace_read":
            let path = args["path"] as? String ?? "archivo"
            let file = (path as NSString).lastPathComponent
            return (.workspace, "Leyendo \(file)…")
        case "workspace_write":
            let path = args["path"] as? String ?? "archivo"
            let file = (path as NSString).lastPathComponent
            return (.workspace, "Editando \(file)…")
        case "workspace_patch":
            let path = args["path"] as? String ?? "archivo"
            let file = (path as NSString).lastPathComponent
            return (.workspace, "Parcheando \(file)…")
        case "workspace_search":
            let q = args["query"] as? String ?? ""
            return (.workspace, "Buscando «\(q)» en el workspace…")
        case "workspace_zip":
            let out = args["output_zip_path"] as? String ?? "archivo.zip"
            let file = (out as NSString).lastPathComponent
            return (.workspace, "Comprimiendo \(file)…")
        case "browser_navigate":
            return (.browser, "Abriendo página en navegador…")
        case "browser_get_page_info", "browser_extract":
            return (.browser, "Leyendo página web…")
        case "browser_click", "browser_input", "browser_scroll", "browser_execute_js":
            return (.browser, "Interactuando con la página…")
        case "execute_javascript":
            return (.code, "Ejecutando JavaScript…")
        case "search_sessions", "recall_session":
            return (.thinking, "Buscando en memoria local…")
        case "clipboard_read", "clipboard_write":
            return (.files, "Accediendo al portapapeles…")
        case "calendar_list_events", "calendar_create_event":
            return (.files, "Consultando Calendario…")
        case "reminders_list", "reminders_create":
            return (.files, "Consultando Recordatorios…")
        case "notification_schedule":
            return (.files, "Programando notificación…")
        default:
            return (.thinking, "Ejecutando \(call.name)…")
        }
    }

    static func execute(_ call: ToolCallRequest, credentials: ToolCredentials) async -> ToolExecutionResult {
        let args = (try? JSONSerialization.jsonObject(with: Data(call.argumentsJSON.utf8))) as? [String: Any] ?? [:]

        do {
            switch call.name {
            case "create_file":
                let rawName = (args["filename"] as? String)?.trimmed ?? "archivo.txt"
                let cleanName = (rawName as NSString).lastPathComponent.trimmed
                let fileName = cleanName.isEmpty ? "archivo.txt" : cleanName
                let content = args["content"] as? String ?? ""
                let summary = args["summary"] as? String ?? ""
                let isBase64 = args["is_base64"] as? Bool ?? false
                let ext = (fileName as NSString).pathExtension.lowercased()
                let wsPath = "Generated/\(fileName)"

                let fileData: Data
                if isBase64, let decoded = Data(base64Encoded: content.replacingOccurrences(of: "\n", with: "")) {
                    fileData = decoded
                } else if ext == "pdf" {
                    let tempURL = try DocumentExporter.export(.pdf, markdown: content)
                    fileData = try Data(contentsOf: tempURL)
                } else if ext == "docx" || ext == "doc" {
                    let tempURL = try DocumentExporter.export(.word, markdown: content)
                    fileData = try Data(contentsOf: tempURL)
                } else {
                    fileData = Data(content.utf8)
                }

                _ = try WorkspaceManager.saveData(fileData, to: wsPath)
                let generated = GeneratedFile(
                    fileName: fileName,
                    workspacePath: wsPath,
                    byteCount: fileData.count,
                    summary: summary
                )
                return ToolExecutionResult(
                    output: jsonString(["ok": true, "filename": fileName, "workspace_path": wsPath, "bytes": fileData.count]),
                    stepKind: .files,
                    stepTitle: "Creó \(fileName)",
                    createdFile: generated
                )

            case "create_artifact":
                let title = (args["title"] as? String)?.trimmed ?? "Artifact"
                let kindRaw = (args["kind"] as? String)?.lowercased().trimmed ?? "html"
                let kind = ArtifactItem.Kind(rawValue: kindRaw) ?? .html
                let content = args["content"] as? String ?? ""
                let summary = args["summary"] as? String ?? ""
                let language = args["language"] as? String
                let item = await MainActor.run {
                    ArtifactStore.shared.upsert(
                        title: title,
                        kind: kind,
                        content: content,
                        summary: summary,
                        language: language
                    )
                }
                return ToolExecutionResult(
                    output: jsonString(["ok": true, "artifact_id": item.id.uuidString, "title": item.title, "kind": item.kind.rawValue]),
                    stepKind: .artifact,
                    stepTitle: "Creó «\(item.title)»",
                    createdArtifact: item
                )

            case "read_skill":
                let name = args["name"] as? String ?? ""
                let out: String = await MainActor.run {
                    if let skill = SkillStore.shared.find(named: name) {
                        return "# Skill: \(skill.name)\nDescripción: \(skill.description)\n\n\(skill.instructions)"
                    }
                    let available = SkillStore.shared.activeSkills.map(\.name).joined(separator: ", ")
                    return "No se encontró el skill «\(name)». Disponibles: \(available.isEmpty ? "ninguno" : available)."
                }
                return ToolExecutionResult(output: out, stepKind: .skill, stepTitle: "Skill: \(name)")

            case "save_skill":
                let name = args["name"] as? String ?? ""
                let desc = args["description"] as? String ?? ""
                let instructions = args["instructions"] as? String ?? ""
                let saved = await MainActor.run {
                    SkillStore.shared.upsert(name: name, description: desc, instructions: instructions)
                }
                return ToolExecutionResult(
                    output: jsonString(["ok": true, "name": saved.name, "description": saved.description]),
                    stepKind: .skill,
                    stepTitle: "Guardó skill «\(saved.name)»"
                )

            case "workspace_download_url":
                let urlString = (args["url"] as? String)?.trimmed ?? ""
                guard let url = URL(string: urlString),
                      let scheme = url.scheme?.lowercased(),
                      scheme == "http" || scheme == "https"
                else {
                    throw ToolError.message("URL inválida.")
                }
                let (data, response) = try await URLSession.shared.data(from: url)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw ToolError.message("No se pudo descargar el archivo desde la URL.")
                }
                let rawName = (args["filename"] as? String)?.trimmed ?? ""
                let suggested = url.lastPathComponent.isEmpty ? "descarga.bin" : url.lastPathComponent
                let fileName = rawName.isEmpty ? suggested : rawName
                _ = try WorkspaceManager.saveData(data, to: fileName)
                return ToolExecutionResult(
                    output: jsonString(["ok": true, "workspace_path": fileName, "bytes": data.count]),
                    stepKind: .workspace,
                    stepTitle: "Descargó \(fileName)"
                )

            case "workspace_list":
                let subpath = args["subpath"] as? String ?? ""
                let items = try WorkspaceManager.listFiles(subpath: subpath)
                return ToolExecutionResult(output: jsonString(items), stepKind: .workspace, stepTitle: "Workspace local")

            case "workspace_unzip":
                let zipPath = args["zip_path"] as? String ?? ""
                let dest = args["destination_folder"] as? String
                let extracted = try WorkspaceManager.unzip(zipPath: zipPath, destinationFolder: dest)
                let file = (zipPath as NSString).lastPathComponent
                return ToolExecutionResult(
                    output: jsonString(["ok": true, "extracted_count": extracted.count, "files": Array(extracted.prefix(100))]),
                    stepKind: .workspace,
                    stepTitle: "Descomprimió \(file)"
                )

            case "workspace_read":
                let path = args["path"] as? String ?? ""
                let start = args["start_line"] as? Int
                let end = args["end_line"] as? Int
                let res = try WorkspaceManager.readTextRange(at: path, startLine: start, endLine: end)
                let file = (path as NSString).lastPathComponent
                return ToolExecutionResult(output: jsonString(res), stepKind: .workspace, stepTitle: "Leyó \(file)")

            case "workspace_write":
                let path = args["path"] as? String ?? ""
                let content = args["content"] as? String ?? ""
                try WorkspaceManager.writeText(content, to: path)
                let file = (path as NSString).lastPathComponent
                return ToolExecutionResult(
                    output: jsonString(["ok": true, "path": path]),
                    stepKind: .workspace,
                    stepTitle: "Editó \(file)"
                )

            case "workspace_patch":
                let path = args["path"] as? String ?? ""
                let target = args["target_content"] as? String ?? ""
                let replacement = args["replacement_content"] as? String ?? ""
                let res = try WorkspaceManager.patchText(at: path, target: target, replacement: replacement)
                let file = (path as NSString).lastPathComponent
                return ToolExecutionResult(
                    output: jsonString(res),
                    stepKind: .workspace,
                    stepTitle: "Parcheó \(file)"
                )

            case "workspace_search":
                let query = args["query"] as? String ?? ""
                let subpath = args["subpath"] as? String ?? ""
                let hits = try WorkspaceManager.search(query: query, subpath: subpath)
                return ToolExecutionResult(
                    output: jsonString(hits),
                    stepKind: .workspace,
                    stepTitle: "Buscó «\(query)» (\(hits.count) coincidencias)"
                )

            case "workspace_zip":
                let folder = args["folder_path"] as? String ?? ""
                let outZip = args["output_zip_path"] as? String ?? "archivo.zip"
                let url = try WorkspaceManager.zip(folderPath: folder, outputZipPath: outZip)
                return ToolExecutionResult(
                    output: jsonString(["ok": true, "zip_path": outZip, "file_name": url.lastPathComponent]),
                    stepKind: .workspace,
                    stepTitle: "Creó \(url.lastPathComponent)"
                )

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
                let branch = args["branch"] as? String
                let message = args["message"] as? String ?? "Update \(path)"
                let wsPath = (args["workspace_path"] as? String)?.trimmed ?? ""
                let out: String
                if !wsPath.isEmpty {
                    let data = try WorkspaceManager.readData(at: wsPath)
                    out = try await GitHubClient.writeData(
                        token: credentials.githubToken,
                        owner: owner,
                        repo: repo,
                        path: path,
                        data: data,
                        branch: branch,
                        message: message
                    )
                } else {
                    let content = args["content"] as? String ?? ""
                    out = try await GitHubClient.writeFile(
                        token: credentials.githubToken,
                        owner: owner,
                        repo: repo,
                        path: path,
                        content: content,
                        branch: branch,
                        message: message
                    )
                }
                let file = (path as NSString).lastPathComponent
                return ToolExecutionResult(output: out, stepKind: .github, stepTitle: "Subió \(file) a GitHub")

            case "github_create_branch":
                let owner = args["owner"] as? String ?? ""
                let repo = args["repo"] as? String ?? ""
                let branch = args["branch"] as? String ?? ""
                let fromBranch = args["from_branch"] as? String ?? "main"
                let out = try await GitHubClient.createBranch(
                    token: credentials.githubToken,
                    owner: owner,
                    repo: repo,
                    branch: branch,
                    fromBranch: fromBranch
                )
                return ToolExecutionResult(output: out, stepKind: .github, stepTitle: "Creó rama «\(branch)»")

            case "github_create_pull_request":
                let owner = args["owner"] as? String ?? ""
                let repo = args["repo"] as? String ?? ""
                let title = args["title"] as? String ?? ""
                let head = args["head"] as? String ?? ""
                let base = args["base"] as? String ?? "main"
                let body = args["body"] as? String ?? ""
                let out = try await GitHubClient.createPullRequest(
                    token: credentials.githubToken,
                    owner: owner,
                    repo: repo,
                    title: title,
                    head: head,
                    base: base,
                    body: body
                )
                return ToolExecutionResult(output: out, stepKind: .github, stepTitle: "Abrió PR «\(title)»")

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

            case "drive_download_file":
                let fileID = args["file_id"] as? String ?? ""
                let wsPath = args["workspace_path"] as? String
                let out = try await GoogleDriveClient.downloadFile(token: credentials.driveToken, fileID: fileID, workspacePath: wsPath)
                return ToolExecutionResult(output: out, stepKind: .drive, stepTitle: "Descargó de Drive")

            case "drive_upload_workspace_file":
                let wsPath = args["workspace_path"] as? String ?? ""
                let fileID = args["file_id"] as? String
                let name = args["name"] as? String
                let parentID = args["parent_id"] as? String
                let out = try await GoogleDriveClient.uploadWorkspaceFile(
                    token: credentials.driveToken,
                    workspacePath: wsPath,
                    fileID: fileID,
                    name: name,
                    parentID: parentID
                )
                let file = (wsPath as NSString).lastPathComponent
                return ToolExecutionResult(output: out, stepKind: .drive, stepTitle: "Subió \(file) a Drive")

            case "browser_navigate":
                let url = args["url"] as? String ?? ""
                let res = try await InAppBrowserService.shared.navigate(to: url)
                return ToolExecutionResult(output: jsonString(res), stepKind: .browser, stepTitle: "Abrió \(url)")

            case "browser_get_page_info":
                let res = try await InAppBrowserService.shared.getPageInfo()
                return ToolExecutionResult(output: jsonString(res), stepKind: .browser, stepTitle: "Inspeccionó página")

            case "browser_extract":
                let selector = args["selector"] as? String
                let text = try await InAppBrowserService.shared.extractText(selector: selector)
                return ToolExecutionResult(output: text, stepKind: .browser, stepTitle: "Extrajo texto web")

            case "browser_click":
                let selector = args["selector"] as? String ?? ""
                let res = try await InAppBrowserService.shared.click(selector: selector)
                return ToolExecutionResult(output: jsonString(res), stepKind: .browser, stepTitle: "Clic en página")

            case "browser_input":
                let selector = args["selector"] as? String ?? ""
                let text = args["text"] as? String ?? ""
                let res = try await InAppBrowserService.shared.input(selector: selector, text: text)
                return ToolExecutionResult(output: jsonString(res), stepKind: .browser, stepTitle: "Escribió en página")

            case "browser_scroll":
                let dir = args["direction"] as? String ?? "down"
                let res = try await InAppBrowserService.shared.scroll(direction: dir)
                return ToolExecutionResult(output: jsonString(res), stepKind: .browser, stepTitle: "Desplazó página")

            case "browser_execute_js":
                let script = args["script"] as? String ?? ""
                let out = try await InAppBrowserService.shared.executeJS(script)
                return ToolExecutionResult(output: out, stepKind: .browser, stepTitle: "JS en navegador")

            case "execute_javascript":
                let code = args["code"] as? String ?? ""
                let res = await JSRuntimeService.shared.execute(code)
                return ToolExecutionResult(output: jsonString(res), stepKind: .code, stepTitle: "Ejecutó JavaScript")

            case "search_sessions":
                let query = args["query"] as? String ?? ""
                let limit = args["limit"] as? Int ?? 5
                let hits = await MainActor.run {
                    LocalMemoryRAG.shared.searchSessions(query: query, limit: limit)
                }
                return ToolExecutionResult(output: jsonString(hits), stepKind: .thinking, stepTitle: "Buscó en memoria (\(hits.count))")

            case "recall_session":
                let sid = args["session_id"] as? String ?? ""
                let data = await MainActor.run {
                    LocalMemoryRAG.shared.recallSession(sessionID: sid)
                }
                return ToolExecutionResult(output: jsonString(data), stepKind: .thinking, stepTitle: "Recordó chat anterior")

            case "clipboard_read":
                let res = await MainActor.run { AppleNativeTools.readClipboard() }
                return ToolExecutionResult(output: jsonString(res), stepKind: .files, stepTitle: "Leyó portapapeles")

            case "clipboard_write":
                let text = args["text"] as? String ?? ""
                let res = await MainActor.run { AppleNativeTools.writeClipboard(text) }
                return ToolExecutionResult(output: jsonString(res), stepKind: .files, stepTitle: "Copió al portapapeles")

            case "calendar_list_events":
                let days = args["days_ahead"] as? Int ?? 7
                let events = try await AppleNativeTools.listCalendarEvents(daysAhead: days)
                return ToolExecutionResult(output: jsonString(events), stepKind: .files, stepTitle: "Calendario (\(events.count))")

            case "calendar_create_event":
                let title = args["title"] as? String ?? "Evento"
                let startISO = args["start_iso"] as? String ?? ""
                let duration = args["duration_minutes"] as? Int ?? 60
                let notes = args["notes"] as? String ?? ""
                let res = try await AppleNativeTools.createCalendarEvent(title: title, startISO: startISO, durationMinutes: duration, notes: notes)
                return ToolExecutionResult(output: jsonString(res), stepKind: .files, stepTitle: "Creó evento «\(title)»")

            case "reminders_list":
                let includeDone = args["include_completed"] as? Bool ?? false
                let items = try await AppleNativeTools.listReminders(includeCompleted: includeDone)
                return ToolExecutionResult(output: jsonString(items), stepKind: .files, stepTitle: "Recordatorios (\(items.count))")

            case "reminders_create":
                let title = args["title"] as? String ?? "Recordatorio"
                let due = args["due_iso"] as? String
                let notes = args["notes"] as? String ?? ""
                let res = try await AppleNativeTools.createReminder(title: title, dueISO: due, notes: notes)
                return ToolExecutionResult(output: jsonString(res), stepKind: .files, stepTitle: "Creó recordatorio")

            case "notification_schedule":
                let title = args["title"] as? String ?? "Lauv AI"
                let body = args["body"] as? String ?? ""
                let delay = args["delay_seconds"] as? Int ?? 5
                let res = try await AppleNativeTools.scheduleNotification(title: title, body: body, delaySeconds: delay)
                return ToolExecutionResult(output: jsonString(res), stepKind: .files, stepTitle: "Notificación programada")

            default:
                return ToolExecutionResult(
                    output: "Error: herramienta desconocida (\(call.name)).",
                    stepKind: .thinking,
                    stepTitle: call.name
                )
            }
        } catch {
            let kind: AgentStep.Kind
            if call.name.hasPrefix("github_") { kind = .github }
            else if call.name.hasPrefix("drive_") { kind = .drive }
            else if call.name.hasPrefix("workspace_") { kind = .workspace }
            else if call.name.hasPrefix("browser_") { kind = .browser }
            else if call.name == "execute_javascript" { kind = .code }
            else if call.name.hasSuffix("_skill") { kind = .skill }
            else { kind = .thinking }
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

    static func writeFile(token: String, owner: String, repo: String, path: String, content: String, branch: String? = nil, message: String) async throws -> String {
        try await writeData(token: token, owner: owner, repo: repo, path: path, data: Data(content.utf8), branch: branch, message: message)
    }

    static func writeData(token: String, owner: String, repo: String, path: String, data: Data, branch: String? = nil, message: String) async throws -> String {
        let cleanPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let encodedPath = cleanPath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? cleanPath
        let cleanBranch = branch?.trimmed ?? ""
        let refQuery = cleanBranch.isEmpty ? "" : "?ref=\(cleanBranch.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? cleanBranch)"
        let urlString = "https://api.github.com/repos/\(owner)/\(repo)/contents/\(encodedPath)"

        // Obtener SHA actual si el archivo ya existe (GitHub lo exige para actualizar).
        var existingSHA: String?
        if let existingData = try? await request(url: urlString + refQuery, token: token),
           let existingJSON = (try? JSONSerialization.jsonObject(with: existingData)) as? [String: Any] {
            existingSHA = existingJSON["sha"] as? String
        }

        var body: [String: Any] = [
            "message": message,
            "content": data.base64EncodedString()
        ]
        if let existingSHA { body["sha"] = existingSHA }
        if !cleanBranch.isEmpty { body["branch"] = cleanBranch }

        _ = try await request(url: urlString, method: "PUT", body: body, token: token)
        return jsonString(["ok": true, "path": cleanPath, "branch": cleanBranch.isEmpty ? "default" : cleanBranch, "commit_message": message])
    }

    static func createBranch(token: String, owner: String, repo: String, branch: String, fromBranch: String) async throws -> String {
        let cleanFrom = fromBranch.trimmed.isEmpty ? "main" : fromBranch.trimmed
        let refData = try await request(
            url: "https://api.github.com/repos/\(owner)/\(repo)/git/ref/heads/\(cleanFrom)",
            token: token
        )
        guard let refJSON = (try? JSONSerialization.jsonObject(with: refData)) as? [String: Any],
              let obj = refJSON["object"] as? [String: Any],
              let sha = obj["sha"] as? String
        else {
            throw ToolError.message("No se pudo obtener el SHA de la rama \(cleanFrom).")
        }

        let body: [String: Any] = [
            "ref": "refs/heads/\(branch.trimmed)",
            "sha": sha
        ]
        _ = try await request(
            url: "https://api.github.com/repos/\(owner)/\(repo)/git/refs",
            method: "POST",
            body: body,
            token: token
        )
        return jsonString(["ok": true, "branch": branch.trimmed, "from": cleanFrom, "sha": sha])
    }

    static func createPullRequest(token: String, owner: String, repo: String, title: String, head: String, base: String, body: String) async throws -> String {
        let cleanBase = base.trimmed.isEmpty ? "main" : base.trimmed
        let payload: [String: Any] = [
            "title": title,
            "head": head,
            "base": cleanBase,
            "body": body
        ]
        let data = try await request(
            url: "https://api.github.com/repos/\(owner)/\(repo)/pulls",
            method: "POST",
            body: payload,
            token: token
        )
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return jsonString([
            "ok": true,
            "number": json?["number"] as? Int ?? 0,
            "url": json?["html_url"] as? String ?? "",
            "title": title
        ])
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

    static func downloadFile(token: String, fileID: String, workspacePath: String?) async throws -> String {
        let metaURL = URL(string: "https://www.googleapis.com/drive/v3/files/\(fileID.trimmed)?fields=id,name,mimeType")!
        let metaData = try await request(url: metaURL, token: token)
        let meta = (try? JSONSerialization.jsonObject(with: metaData)) as? [String: Any]
        let remoteName = (meta?["name"] as? String)?.trimmed ?? "archivo_drive"
        let mime = meta?["mimeType"] as? String ?? "application/octet-stream"

        let contentURL = URL(string: "https://www.googleapis.com/drive/v3/files/\(fileID.trimmed)?alt=media")!
        let data = try await request(url: contentURL, token: token)

        let targetPath = (workspacePath?.trimmed.isEmpty == false) ? workspacePath!.trimmed : remoteName
        _ = try WorkspaceManager.saveData(data, to: targetPath)
        return jsonString([
            "ok": true,
            "workspace_path": targetPath,
            "name": remoteName,
            "mimeType": mime,
            "bytes": data.count
        ])
    }

    static func uploadWorkspaceFile(token: String, workspacePath: String, fileID: String?, name: String?, parentID: String?) async throws -> String {
        let fileData = try WorkspaceManager.readData(at: workspacePath)
        let resolvedName = (name?.trimmed.isEmpty == false) ? name!.trimmed : (workspacePath as NSString).lastPathComponent
        let ext = (resolvedName as NSString).pathExtension.lowercased()
        let mimeType: String
        switch ext {
        case "zip": mimeType = "application/zip"
        case "json": mimeType = "application/json"
        case "md", "txt", "swift", "py", "js", "ts", "html", "css": mimeType = "text/plain"
        case "pdf": mimeType = "application/pdf"
        default: mimeType = "application/octet-stream"
        }

        if let fileID, !fileID.trimmed.isEmpty {
            let url = URL(string: "https://www.googleapis.com/upload/drive/v3/files/\(fileID.trimmed)?uploadType=media&fields=id,name")!
            var req = URLRequest(url: url)
            req.httpMethod = "PATCH"
            req.setValue("Bearer \(token.trimmed)", forHTTPHeaderField: "Authorization")
            req.setValue(mimeType, forHTTPHeaderField: "Content-Type")
            req.httpBody = fileData
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw ToolError.message("No se pudo actualizar el archivo en Google Drive.")
            }
            return String(data: data, encoding: .utf8) ?? "{}"
        }

        var metadata: [String: Any] = ["name": resolvedName, "mimeType": mimeType]
        if let parentID, !parentID.trimmed.isEmpty {
            metadata["parents"] = [parentID.trimmed]
        }
        let boundary = "LauvDriveBoundary-\(UUID().uuidString)"
        let metaJSON = try JSONSerialization.data(withJSONObject: metadata)

        var body = Data()
        body.append(Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
        body.append(metaJSON)
        body.append(Data("\r\n--\(boundary)\r\nContent-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(fileData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        let url = URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id,name")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token.trimmed)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ToolError.message("No se pudo subir el archivo a Google Drive.")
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
