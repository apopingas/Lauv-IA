import SwiftUI
import SwiftData
import UIKit

@MainActor
final class ChatViewModel: ObservableObject {
    @Published var messages: [ChatMessage] = []
    @Published var input = ""
    @Published var pendingImages: [Data] = []
    @Published var pendingFiles: [FileAttachment] = []
    /// Aviso al fallar la carga de un archivo adjunto.
    @Published var attachmentNotice: String?
    /// Se activa cuando hay archivos o enlaces pero falta la clave de Orion (para ofrecer configurarla).
    @Published var geminiKeyRequired = false
    /// Modo «Crear imagen»: el siguiente mensaje se envía al modelo de imágenes de Orion.
    @Published var imageMode = false
    @Published private(set) var isGeneratingImage = false
    @Published private(set) var isLoading = false
    /// Sube con cada fragmento recibido para que la vista haga scroll al final.
    @Published private(set) var scrollTick = 0
    @Published private(set) var currentID: UUID?
    @Published private(set) var activeRunnerSessionId: String?
    /// Tokens reales usados en la conversación actual (reportados por la API).
    @Published private(set) var usedContextTokens: Int = 0
    /// Último modelo efectivo usado (útil en modo Automático para el anillo de contexto).
    @Published private(set) var lastUsedModel: String? = nil

    static let maxAttachments = 4
    static let maxFiles = 4

    private var context: ModelContext?
    private var conversation: Conversation?
    private var task: Task<Void, Never>?
    private var runID = UUID()
    private var deletedIDs = Set<UUID>()
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var activeRunnerURL = ""
    private var activeRunnerToken = ""
    /// Sesión persistente del runner por conversación (mismo workspace/historial en el servidor).
    private var runnerSessionByChat: [UUID: String] = [:]
    /// Sesión de runner del chat activo (restaurada al abrir la conversación).
    private(set) var runnerSessionId: String? { runnerSessionByChat[currentID ?? UUID()] }

    // MARK: Conexión con SwiftData

    func attach(_ context: ModelContext) {
        guard self.context == nil else { return }
        self.context = context
        LocalMemoryRAG.shared.attach(context)

        var descriptor = FetchDescriptor<Conversation>(sortBy: [SortDescriptor(\.updatedAt, order: .reverse)])
        descriptor.fetchLimit = 1
        if let last = try? context.fetch(descriptor).first {
            open(last)
        }
    }

    // MARK: Gestión de chats

    func open(_ target: Conversation) {
        cancel()
        conversation = target
        currentID = target.id
        messages = target.messages
        input = ""
        pendingImages = []
        pendingFiles = []
        imageMode = false
        let chars = target.messages.reduce(0) { $0 + $1.text.count }
        usedContextTokens = chars / 4
        lastUsedModel = target.messages.last(where: { $0.role == .assistant })?.respondedModel
    }

    func newConversation() {
        cancel()
        conversation = nil
        currentID = nil
        messages = []
        input = ""
        pendingImages = []
        pendingFiles = []
        imageMode = false
        usedContextTokens = 0
        lastUsedModel = nil
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    func rename(_ target: Conversation, to title: String) {
        let clean = title.trimmed
        guard !clean.isEmpty else { return }
        target.title = clean
        try? context?.save()
    }

    func togglePin(_ target: Conversation) {
        target.isPinned.toggle()
        try? context?.save()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    func delete(_ target: Conversation) {
        deletedIDs.insert(target.id)
        if target.id == currentID { newConversation() }
        context?.delete(target)
        try? context?.save()
    }

    // MARK: Adjuntos

    func addImages(_ rawImages: [Data]) {
        for raw in rawImages {
            guard pendingImages.count < Self.maxAttachments else { break }
            if let prepared = ImageUtils.prepare(raw) {
                pendingImages.append(prepared)
            }
        }
    }

    func removePendingImage(at index: Int) {
        guard pendingImages.indices.contains(index) else { return }
        pendingImages.remove(at: index)
    }

    /// Lee los archivos elegidos en el selector: PDF y texto/código quedan como chips; las imágenes, como miniaturas.
    func addFiles(from urls: [URL]) async {
        for url in urls {
            do {
                switch try await AttachmentLoader.load(url) {
                case .image(let data):
                    guard pendingImages.count < Self.maxAttachments else {
                        throw AttachmentError.limit("Máximo \(Self.maxAttachments) imágenes por mensaje.")
                    }
                    pendingImages.append(data)
                case .file(let file):
                    guard pendingFiles.count < Self.maxFiles else {
                        throw AttachmentError.limit("Máximo \(Self.maxFiles) archivos por mensaje.")
                    }
                    let total = pendingFiles.reduce(0) { $0 + $1.byteCount } + file.byteCount
                    guard total <= AttachmentLoader.maxTotalFileBytes else {
                        throw AttachmentError.limit("Los archivos adjuntos no pueden superar 12 MB en total.")
                    }
                    pendingFiles.append(file)
                }
            } catch {
                attachmentNotice = error.localizedDescription
            }
        }
    }

    func removePendingFile(id: UUID) {
        pendingFiles.removeAll { $0.id == id }
    }

    // MARK: Envío

    func send(using settings: SettingsStore) {
        let text = input.trimmed
        guard (!text.isEmpty || !pendingImages.isEmpty || !pendingFiles.isEmpty), !isLoading else { return }

        // Regla obligatoria: en cualquier modo o proveedor, si pide generar una imagen, va directo a NVIDIA flux.1-schnell.
        if imageMode || (pendingFiles.isEmpty && Self.isImageGenerationRequest(text)) {
            sendImageRequest(text: text, using: settings)
            return
        }

        let draft = ChatMessage(role: .user, text: text, images: pendingImages, files: pendingFiles)

        // Archivos PDF, imágenes y enlaces requieren clave de Orion si no se usa modo Automático con otro proveedor.
        if RequestRouting.needsGemini(draft) && settings.geminiKey.trimmed.isEmpty {
            geminiKeyRequired = true
            return
        }

        input = ""
        pendingImages = []
        pendingFiles = []
        Haptics.sendMessage()
        messages.append(draft)
        requestReply(settings: settings)
    }

    static func isImageGenerationRequest(_ text: String) -> Bool {
        let lower = text.lowercased()
        let triggers = [
            "créame una imagen", "creame una imagen", "crea una imagen", "crear una imagen",
            "genera una imagen", "genérame una imagen", "generame una imagen",
            "genera una foto", "créame una foto", "creame una foto", "hazme una foto",
            "dibújame", "dibujame", "dibuja ", "hazme una imagen", "haz una imagen",
            "create an image", "generate an image", "draw me", "generate a photo"
        ]
        return triggers.contains(where: { lower.contains($0) })
    }

    func queueMessageWhileRunning(using settings: SettingsStore) {
        let text = input.trimmed
        guard !text.isEmpty, isLoading, let sessionId = activeRunnerSessionId else { return }
        input = ""
        Haptics.sendMessage()
        messages.append(ChatMessage(role: .user, text: "⏳ En cola: \(text)"))
        let url = settings.runnerURL
        let token = settings.runnerToken
        Task {
            try? await RunnerClient.shared.queueMessage(runnerURL: url, runnerToken: token, sessionId: sessionId, text: text)
        }
    }

    func retry(using settings: SettingsStore) {
        guard !isLoading else { return }
        if messages.last?.isError == true { messages.removeLast() }
        // Si quedó una respuesta parcial, se regenera desde el último mensaje del usuario.
        while messages.last?.role == .assistant { messages.removeLast() }
        guard let last = messages.last, last.role == .user else { return }
        Haptics.sendMessage()
        if last.imageRequest {
            requestImage(settings: settings)
        } else {
            requestReply(settings: settings)
        }
    }

    /// Edita un mensaje del usuario, descarta los turnos posteriores y vuelve a pedir respuesta.
    func editMessage(_ message: ChatMessage, newText: String, using settings: SettingsStore) {
        let clean = newText.trimmed
        guard !clean.isEmpty, !isLoading,
              let index = messages.firstIndex(where: { $0.id == message.id && $0.role == .user })
        else { return }

        SpeechPlayer.shared.stop()
        messages[index].text = clean
        if index + 1 < messages.count {
            messages.removeSubrange((index + 1)...)
        }
        Haptics.sendMessage()
        if messages[index].imageRequest {
            requestImage(settings: settings)
        } else {
            requestReply(settings: settings)
        }
    }

    /// Regenera la respuesta a partir de cualquier mensaje del asistente.
    func regenerate(from message: ChatMessage, using settings: SettingsStore) {
        guard !isLoading,
              let index = messages.firstIndex(where: { $0.id == message.id && $0.role == .assistant })
        else { return }

        SpeechPlayer.shared.stop()
        messages.removeSubrange(index...)
        while messages.last?.role == .assistant { messages.removeLast() }
        guard let last = messages.last, last.role == .user else { return }
        Haptics.sendMessage()
        if last.imageRequest {
            requestImage(settings: settings)
        } else {
            requestReply(settings: settings)
        }
    }

    /// Guarda una conversación de voz de Orión Live como un chat en el historial de SwiftData.
    func saveLiveConversation(_ liveMessages: [ChatMessage], using settings: SettingsStore) {
        guard let context else { return }
        let stored = liveMessages.filter { !$0.text.trimmed.isEmpty }
        guard !stored.isEmpty else { return }

        let target = Conversation(title: "Voz · " + Self.makeTitle(from: stored))
        target.messages = stored
        target.preview = Self.makePreview(from: stored)
        target.updatedAt = Date()
        context.insert(target)
        try? context.save()

        if let user = stored.first(where: { $0.role == .user }) {
            let reply = stored.first(where: { $0.role == .assistant })
            let config = settings.makeConfig(for: .gemini)
            if !config.apiKey.trimmed.isEmpty {
                requestTitle(for: target, user: user, reply: reply, config: config)
            }
        }
    }

    // MARK: Crear imagen

    private func sendImageRequest(text: String, using settings: SettingsStore) {
        guard !text.isEmpty else {
            attachmentNotice = "Describe la imagen que quieres crear."
            return
        }
        guard pendingFiles.isEmpty else {
            attachmentNotice = "En el modo «Crear imagen» solo se pueden usar imágenes de referencia, no documentos."
            return
        }
        if settings.useGeminiForImages && settings.geminiKey.trimmed.isEmpty {
            geminiKeyRequired = true
            return
        }

        let draft = ChatMessage(role: .user, text: text, images: pendingImages, imageRequest: true)
        input = ""
        pendingImages = []
        Haptics.sendMessage()
        messages.append(draft)
        requestImage(settings: settings)
    }

    private func beginBackgroundTask() {
        endBackgroundTask()
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "LauvAIGeneration") { [weak self] in
            Task { @MainActor in
                self?.endBackgroundTask()
            }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }

    private func requestImage(settings: SettingsStore) {
        guard let userMessage = messages.last, userMessage.role == .user else { return }
        save()
        NotificationManager.shared.requestAuthorizationIfNeeded()
        beginBackgroundTask()

        let geminiConfig = settings.makeConfig(for: .gemini)
        let nvidiaKey = settings.nvidiaKey
        let hasNvidia = !nvidiaKey.trimmed.isEmpty
        let model = hasNvidia ? AIProvider.nvidiaImageModel : settings.resolvedImageModel
        let preferGemini = settings.useGeminiForImages
        let routed: String? = hasNvidia ? (settings.provider == .nvidia ? nil : AIProvider.nvidia.rawValue) : nil
        let prompt = userMessage.text
        let references = userMessage.images

        let engineName = hasNvidia ? "NVIDIA Flux" : (preferGemini ? AIProvider.gemini.displayName : "Pollinations AI")
        let initialSteps = [
            AgentStep(kind: .image, title: "Creando imagen con \(engineName)…", isDone: false)
        ]
        let placeholder = ChatMessage(
            role: .assistant,
            text: "",
            routedProvider: routed,
            steps: initialSteps,
            respondedModel: hasNvidia ? AIProvider.nvidiaImageModel : "pollinations"
        )
        let replyID = placeholder.id
        messages.append(placeholder)

        let myRun = UUID()
        runID = myRun
        isLoading = true
        isGeneratingImage = true

        task = Task { [weak self] in
            do {
                let result = try await AIService.shared.generateImage(
                    prompt: prompt,
                    references: references,
                    nvidiaKey: nvidiaKey,
                    geminiKey: geminiConfig.apiKey,
                    model: model,
                    preferGemini: preferGemini
                )
                guard let self, self.runID == myRun else { return }
                self.finishImage(replyID: replyID, result: result, error: nil, routed: routed, config: geminiConfig)
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.runID == myRun else { return }
                self.finishImage(replyID: replyID, result: nil, error: error, routed: routed, config: geminiConfig)
            }
        }
    }

    private func finishImage(replyID: UUID, result: GeneratedImageResult?, error: Error?, routed: String?, config: AIConfig) {
        isLoading = false
        isGeneratingImage = false
        task = nil
        endBackgroundTask()

        if let result, !result.images.isEmpty,
           let index = messages.lastIndex(where: { $0.id == replyID }) {
            messages[index].generatedImages = result.images.map { GeneratedImage(data: $0) }
            messages[index].text = result.text
            if let used = result.modelUsed, !used.isEmpty {
                messages[index].respondedModel = used
            }
            messages[index].steps = [AgentStep(kind: .image, title: "Imagen generada", isDone: true)]
            scrollTick &+= 1
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            NotificationManager.shared.notifyFinished(title: "Lauv AI", body: "Tu imagen ya está lista.")
            save()
            generateTitleIfNeeded(config: config)
            return
        }

        removeEmptyPlaceholder(id: replyID)
        if let result, !result.text.isEmpty {
            // El modelo contestó solo con texto (p. ej. explicando por qué no puede crear esa imagen).
            messages.append(ChatMessage(role: .assistant, text: result.text, routedProvider: routed))
            NotificationManager.shared.notifyFinished(title: "Lauv AI", body: result.text)
        } else {
            let failure: Error = error ?? AIError.noImage
            let info = Self.makeFriendlyError(failure)
            messages.append(ChatMessage(role: .assistant, text: info.friendly, isError: true, errorDetail: info.detail))
        }
        save()
    }

    func cancel() {
        if let sid = activeRunnerSessionId {
            let url = activeRunnerURL
            let token = activeRunnerToken
            activeRunnerSessionId = nil
            Task { await RunnerClient.shared.stopSession(runnerURL: url, runnerToken: token, sessionId: sid) }
        }
        task?.cancel()
        task = nil
        runID = UUID()
        endBackgroundTask()
        let wasLoading = isLoading
        isLoading = false
        isGeneratingImage = false
        if wasLoading {
            finalizeStepsForLastMessage()
            removeEmptyPlaceholder()
            save()
        }
    }

    // MARK: Streaming

    private func requestReply(settings: SettingsStore) {
        save()   // guarda ya el mensaje del usuario por si la app se cierra durante la respuesta
        NotificationManager.shared.requestAuthorizationIfNeeded()
        beginBackgroundTask()

        let selected = settings.makeConfig()
        let lastUser = messages.last
        let needsGemini = lastUser.map { RequestRouting.needsGemini($0) } ?? false

        let config: AIConfig
        let routedProvider: String?
        if settings.autoModeEnabled, let userMsg = lastUser {
            config = Self.resolveAutomaticConfig(for: userMsg, settings: settings)
            routedProvider = config.provider != selected.provider ? config.provider.rawValue : nil
        } else if needsGemini {
            config = settings.makeConfig(for: .gemini)
            routedProvider = selected.provider != .gemini ? AIProvider.gemini.rawValue : nil
        } else {
            config = selected
            routedProvider = nil
        }

        lastUsedModel = config.model
        let links = (config.provider == .gemini) ? LinkParser.links(in: lastUser?.text ?? "") : []

        // Adjuntos .zip de ESTE mensaje: viajan en binario al runner (el texto no los cubre).
        // El runner los escribe en su workspace y los descomprime automáticamente.
        let zipBinaries: [[String: Any]] = (lastUser?.files ?? [])
            .filter { $0.kind == .zip }
            .compactMap { file -> [String: Any]? in
                if let data = file.data, !data.isEmpty {
                    return ["path": file.name, "base64": data.base64EncodedString()]
                }
                if let data = try? WorkspaceManager.readData(at: file.name) {
                    return ["path": file.name, "base64": data.base64EncodedString()]
                }
                return nil
            }

        var initialSteps: [AgentStep] = []
        let attachmentCount = (lastUser?.files.count ?? 0) + (lastUser?.images.count ?? 0)
        if attachmentCount > 0 {
            initialSteps.append(AgentStep(
                kind: .files,
                title: attachmentCount == 1 ? "1 adjunto leído" : "\(attachmentCount) adjuntos leídos",
                isDone: true
            ))
        }
        if !links.isEmpty {
            initialSteps.append(AgentStep(
                kind: .webRead,
                title: links.count == 1 ? "Leyendo enlace web…" : "Leyendo \(links.count) enlaces…",
                isDone: false
            ))
        } else {
            initialSteps.append(AgentStep(
                kind: .thinking,
                title: "Conectando con \(config.provider.displayName)…",
                isDone: false
            ))
        }

        let history = messages
        let placeholder = ChatMessage(
            role: .assistant,
            text: "",
            routedProvider: routedProvider,
            steps: initialSteps,
            respondedModel: config.model
        )
        let replyID = placeholder.id
        messages.append(placeholder)

        let myRun = UUID()
        runID = myRun
        isLoading = true
        let startedAt = Date()

        let timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self, self.runID == myRun, self.isLoading else { break }
                let secs = max(1, Int(Date().timeIntervalSince(startedAt)))
                if let idx = self.messages.lastIndex(where: { $0.id == replyID }) {
                    self.messages[idx].thinkingSeconds = secs
                    if let tIdx = self.messages[idx].steps.lastIndex(where: { !$0.isDone && $0.kind == .thinking }) {
                        self.messages[idx].steps[tIdx].title = "Pensando (\(secs)s)…"
                    }
                }
            }
        }

        task = Task { [weak self] in
            defer { timerTask.cancel() }
            do {
                // Descarga previa de páginas web (los enlaces de YouTube se envían tal cual a Orion).
                var context = MessageContext.empty
                // Memoria automática: recupera chats anteriores relevantes a ESTE mensaje y los
                // antepone como contexto (antes la RAG solo se usaba si el modelo pedía la tool).
                if let query = lastUser?.text, query.trimmed.count >= 4 {
                    let hits = LocalMemoryRAG.shared.searchSessions(query: query, currentSessionID: currentID, limit: 3)
                    if !hits.isEmpty {
                        var lines = ["Memoria de conversaciones anteriores que pueden ser relevantes (úsala solo si ayuda; no la menciones si no aporta):"]
                        for hit in hits {
                            let title = (hit["title"] as? String) ?? "Chat anterior"
                            let snippet = (hit["snippet"] as? String) ?? ""
                            lines.append("- \(title): \(snippet)")
                        }
                        context.memoryBlock = lines.joined(separator: "\n")
                    }
                }
                if !links.isEmpty {
                    context = await WebContentLoader.load(links: links)
                    guard let self, self.runID == myRun else { return }
                    self.completeStep(.webRead, title: links.count == 1 ? "Enlace leído" : "\(links.count) enlaces leídos", on: replyID)
                    self.upsertStep(.thinking, title: "Pensando con \(config.provider.displayName)…", isDone: false, on: replyID)
                }

                let credentials = settings.toolCredentials
                var receivedFirstChunk = false

                if settings.agentModeEnabled && settings.canUseRemoteRunner && links.isEmpty {
                    guard let self else { return }
                    let runnerURL = settings.runnerURL
                    let runnerToken = settings.runnerToken
                    self.activeRunnerURL = runnerURL
                    self.activeRunnerToken = runnerToken

                    // Si este chat ya tiene sesión de runner, continúa en ella (mismo workspace
                    // e historial en el servidor); si no, crea una nueva sembrada con el
                    // historial reciente y los archivos del workspace local del iPhone.
                    let sessionId: String
                    if let existing = self.runnerSessionByChat[currentID ?? UUID()] {
                        try await RunnerClient.shared.sendMessage(
                            runnerURL: runnerURL,
                            runnerToken: runnerToken,
                            sessionId: existing,
                            prompt: lastUser?.text ?? "",
                            systemPrompt: config.systemPrompt,
                            provider: config.provider,
                            apiKey: config.apiKey,
                            model: config.model,
                            credentials: credentials,
                            binaries: zipBinaries
                        )
                        sessionId = existing
                    } else {
                        let seedHistory: [[String: Any]] = Array(history.dropLast()).suffix(20).map { msg in
                            ["role": msg.role.rawValue, "content": String(msg.text.prefix(8_000))]
                        }
                        let session = try await RunnerClient.shared.startSession(
                            runnerURL: runnerURL,
                            runnerToken: runnerToken,
                            prompt: lastUser?.text ?? "",
                            systemPrompt: config.systemPrompt,
                            provider: config.provider,
                            apiKey: config.apiKey,
                            model: config.model,
                            credentials: credentials,
                            history: seedHistory,
                            binaries: zipBinaries
                        )
                        sessionId = session.sessionId
                        if let cid = self.currentID { self.runnerSessionByChat[cid] = sessionId }
                    }
                    guard self.runID == myRun else { return }
                    self.activeRunnerSessionId = sessionId
                    self.completeStep(.thinking, title: "Conectado al Runner (\(sessionId))", on: replyID)

                    for try await event in RunnerClient.shared.streamEvents(
                        runnerURL: runnerURL,
                        runnerToken: runnerToken,
                        sessionId: sessionId
                    ) {
                        guard self.runID == myRun else { break }
                        switch event {
                        case .stepStart(_, let kind, let title, let command, let narrative):
                            if let idx = self.messages.lastIndex(where: { $0.id == replyID }) {
                                self.messages[idx].steps.append(AgentStep(kind: kind, title: title, command: command, isDone: false, narrative: narrative))
                            }
                        case .stepDone(_, let kind, let title, let command, let exitCode, let detail, let durationMs):
                            if let idx = self.messages.lastIndex(where: { $0.id == replyID }) {
                                if let activeIdx = self.messages[idx].steps.lastIndex(where: { !$0.isDone && $0.kind == kind }) {
                                    self.messages[idx].steps[activeIdx].title = title
                                    self.messages[idx].steps[activeIdx].command = command
                                    self.messages[idx].steps[activeIdx].exitCode = exitCode
                                    self.messages[idx].steps[activeIdx].detail = detail
                                    self.messages[idx].steps[activeIdx].durationMs = durationMs
                                    self.messages[idx].steps[activeIdx].isDone = true
                                } else {
                                    self.messages[idx].steps.append(AgentStep(kind: kind, title: title, detail: detail, command: command, exitCode: exitCode, isDone: true, durationMs: durationMs))
                                }
                            }
                        case .thinking(let thought):
                            self.appendThinking(thought, startedAt: startedAt, to: replyID)
                        case .text(let chunk):
                            if !receivedFirstChunk {
                                receivedFirstChunk = true
                                Haptics.firstChunk()
                                self.markThinkingDone(startedAt: startedAt, on: replyID)
                            }
                            self.append(chunk + "\n\n", to: replyID)
                        case .queuedApplied(let q):
                            self.upsertStep(.thinking, title: "Aplicando cola: \(q)", isDone: true, on: replyID)
                        case .subagent(let label):
                            self.upsertStep(.command, title: label, isDone: label.hasPrefix("Subagente terminó"), on: replyID)
                        case .done:
                            break
                        case .error(let msg):
                            throw NSError(domain: "Runner", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
                        }
                    }
                    self.activeRunnerSessionId = nil
                } else {
                    let candidates = Self.buildFallbackConfigs(primary: config, settings: settings)
                    var usedConfig = config
                    var lastFailure: Error?

                    for (attempt, candidate) in candidates.enumerated() {
                        try Task.checkCancellation()
                        guard let self, self.runID == myRun else { return }

                        if attempt > 0 {
                            usedConfig = candidate
                            self.lastUsedModel = candidate.model
                            if let idx = self.messages.lastIndex(where: { $0.id == replyID }) {
                                self.messages[idx].respondedModel = candidate.model
                                self.messages[idx].routedProvider = candidate.provider.rawValue
                            }
                            self.upsertStep(
                                .thinking,
                                title: "Cambiando a \(AIProvider.displayModelName(candidate.model))…",
                                isDone: false,
                                on: replyID
                            )
                        }

                        do {
                            let stream = AIService.shared.stream(
                                history: history,
                                config: candidate,
                                context: context,
                                credentials: credentials,
                                onThinking: { [weak self] thought in
                                    Task { @MainActor in
                                        guard let self, self.runID == myRun else { return }
                                        self.appendThinking(thought, startedAt: startedAt, to: replyID)
                                    }
                                },
                                onSources: { [weak self] incoming in
                                    Task { @MainActor in
                                        guard let self, self.runID == myRun else { return }
                                        self.appendSources(incoming, to: replyID)
                                    }
                                },
                                onStep: { [weak self] kind, title, isDone, durationMs, narrative in
                                    Task { @MainActor in
                                        guard let self, self.runID == myRun else { return }
                                        self.updateToolStep(kind, title: title, isDone: isDone, durationMs: durationMs, narrative: narrative, on: replyID)
                                    }
                                },
                                onArtifact: { [weak self] artifact in
                                    Task { @MainActor in
                                        guard let self, self.runID == myRun else { return }
                                        if let idx = self.messages.lastIndex(where: { $0.id == replyID }) {
                                            self.messages[idx].artifacts.append(artifact)
                                        }
                                    }
                                },
                                onFile: { [weak self] file in
                                    Task { @MainActor in
                                        guard let self, self.runID == myRun else { return }
                                        if let idx = self.messages.lastIndex(where: { $0.id == replyID }) {
                                            self.messages[idx].generatedFiles.append(file)
                                        }
                                    }
                                },
                                onUsage: { [weak self] totalTokens in
                                    Task { @MainActor in
                                        guard let self, self.runID == myRun else { return }
                                        self.usedContextTokens = totalTokens
                                    }
                                }
                            )
                            for try await delta in stream {
                                guard self.runID == myRun else { return }
                                if !receivedFirstChunk {
                                    receivedFirstChunk = true
                                    Haptics.firstChunk()
                                    self.markThinkingDone(startedAt: startedAt, on: replyID)
                                    self.upsertStep(.writing, title: "Escribiendo respuesta…", isDone: false, on: replyID)
                                }
                                self.append(delta, to: replyID)
                            }
                            lastFailure = nil
                            break
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            lastFailure = error
                            if receivedFirstChunk || !Self.shouldFailover(error) {
                                throw error
                            }
                            // Si no se emitió texto y el error es recuperable, prueba el siguiente modelo/proveedor automáticamente.
                            continue
                        }
                    }

                    if let lastFailure, !receivedFirstChunk {
                        throw lastFailure
                    }
                    guard let self, self.runID == myRun else { return }
                    self.finish(replyID: replyID, error: nil, config: usedConfig)
                    return
                }
                guard let self, self.runID == myRun else { return }
                self.finish(replyID: replyID, error: nil, config: config)
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.runID == myRun else { return }
                self.finish(replyID: replyID, error: error, config: config)
            }
        }
    }

    private static func shouldFailover(_ error: Error) -> Bool {
        if let ai = error as? AIError {
            switch ai {
            case .rateLimited, .noCredits, .modelNotFound, .unavailable, .server,
                 .provider, .badRequest, .emptyResponse, .tooLarge, .invalidKey, .missingKey:
                return true
            case .blocked, .noImage, .invalidURL, .network:
                return false
            }
        }
        return true
    }

    /// Construye la lista ordenada de modelos/proveedores de respaldo con clave configurada.
    /// 1) Modelo elegido, 2) otros modelos del mismo proveedor, 3) otros proveedores configurados.
    private static func buildFallbackConfigs(primary: AIConfig, settings: SettingsStore) -> [AIConfig] {
        var result: [AIConfig] = [primary]
        var seen = Set<String>(["\(primary.provider.rawValue)::\(primary.model)"])

        func appendIfAvailable(_ provider: AIProvider, model: String) {
            let key = settings.key(for: provider).trimmed
            guard !key.isEmpty else { return }
            let token = "\(provider.rawValue)::\(model)"
            guard seen.insert(token).inserted else { return }
            var cfg = settings.makeConfig(for: provider)
            cfg.model = model
            result.append(cfg)
        }

        // Otros modelos activos del mismo proveedor
        for model in primary.provider.suggestedModels {
            appendIfAvailable(primary.provider, model: model)
        }

        // Otros proveedores configurados (priorizando Orion -> NVIDIA -> Groq)
        let otherProviders: [AIProvider] = [.gemini, .nvidia, .groq].filter { $0 != primary.provider }
        for provider in otherProviders {
            appendIfAvailable(provider, model: settings.model(for: provider))
            for model in provider.suggestedModels.prefix(2) {
                appendIfAvailable(provider, model: model)
            }
        }

        return Array(result.prefix(6))
    }

    /// Enrutador del modo «Automático»: elige el modelo ideal según el tipo de mensaje y las claves configuradas.
    private static func resolveAutomaticConfig(for message: ChatMessage, settings: SettingsStore) -> AIConfig {
        let text = message.text.trimmed
        let lower = text.lowercased()
        let hasFiles = !message.files.isEmpty
        let hasImages = !message.images.isEmpty
        let hasLinks = !LinkParser.links(in: text).isEmpty

        let hasGemini = !settings.geminiKey.trimmed.isEmpty
        let hasNvidia = !settings.nvidiaKey.trimmed.isEmpty
        let hasGroq = !settings.groqKey.trimmed.isEmpty

        func make(_ provider: AIProvider, model: String) -> AIConfig {
            var cfg = settings.makeConfig(for: provider)
            cfg.model = model
            return cfg
        }

        // 1. Archivos adjuntos, imágenes o enlaces -> Orion (Gemini)
        if hasFiles || hasImages || hasLinks {
            if hasGemini {
                return make(.gemini, model: hasFiles ? "gemini-3.8-flash" : "gemini-4-hydrogen")
            }
            if hasNvidia {
                return make(.nvidia, model: "mistralai/mistral-large-4")
            }
        }

        // 2. Código pesado, planificación o tareas complejas -> NVIDIA
        let codeKeywords = ["código", "codigo", "swift", "python", "typescript", "javascript", "error", "bug", "refactor", "función", "funcion", "api", "sql", "html", "css", "github", "repo", "zip"]
        let planKeywords = ["plan", "arquitectura", "diseña", "analiza", "estrategia", "paso a paso", "compara", "razona", "explica en detalle"]
        let isCode = codeKeywords.contains(where: { lower.contains($0) }) || text.contains("```")
        let isPlan = planKeywords.contains(where: { lower.contains($0) }) || text.count > 160

        if isCode || isPlan {
            if hasNvidia {
                return make(.nvidia, model: isCode ? "moonshotai/kimi-k3.1-pro" : "nvidia/nemotron-3-ultra-550b")
            }
            if hasGemini {
                return make(.gemini, model: "gemini-3.8-flash")
            }
        }

        // 3. Mensajes cortos o preguntas rápidas -> Groq
        if hasGroq {
            return make(.groq, model: text.count <= 60 ? "openai/gpt-oss-20b" : "openai/gpt-oss-120b")
        }
        if hasGemini {
            return make(.gemini, model: "gemini-4-hydrogen")
        }
        if hasNvidia {
            return make(.nvidia, model: "moonshotai/kimi-k3.1-pro")
        }
        return settings.makeConfig()
    }

    private func append(_ text: String, to id: UUID) {
        guard let index = messages.lastIndex(where: { $0.id == id }) else { return }
        messages[index].text += text
        scrollTick &+= 1
    }

    private func appendThinking(_ chunk: String, startedAt: Date, to id: UUID) {
        guard let index = messages.lastIndex(where: { $0.id == id }) else { return }
        messages[index].thinking += chunk
        let secs = max(1, Int(Date().timeIntervalSince(startedAt)))
        messages[index].thinkingSeconds = secs
        upsertStep(.thinking, title: "Razonando (\(secs)s)…", isDone: false, on: id)
    }

    private func markThinkingDone(startedAt: Date, on id: UUID) {
        guard let index = messages.lastIndex(where: { $0.id == id }) else { return }
        if !messages[index].thinking.trimmed.isEmpty {
            let secs = max(1, Int(Date().timeIntervalSince(startedAt)))
            messages[index].thinkingSeconds = secs
            completeStep(.thinking, title: "Pensamiento (\(secs)s)", on: id)
        } else {
            // Si el modelo no envió razonamiento interno, quitar el paso transitorio de conexión.
            messages[index].steps.removeAll { $0.kind == .thinking }
        }
    }

    private func upsertStep(_ kind: AgentStep.Kind, title: String, isDone: Bool, on id: UUID) {
        guard let index = messages.lastIndex(where: { $0.id == id }) else { return }
        if let stepIndex = messages[index].steps.lastIndex(where: { $0.kind == kind }) {
            messages[index].steps[stepIndex].title = title
            messages[index].steps[stepIndex].isDone = isDone
        } else {
            messages[index].steps.append(AgentStep(kind: kind, title: title, isDone: isDone))
        }
    }

    private func completeStep(_ kind: AgentStep.Kind, title: String, on id: UUID) {
        upsertStep(kind, title: title, isDone: true, on: id)
    }

    private func updateToolStep(_ kind: AgentStep.Kind, title: String, isDone: Bool, durationMs: Int? = nil, narrative: String? = nil, on id: UUID) {
        guard let index = messages.lastIndex(where: { $0.id == id }) else { return }
        // Quita cualquier estado transitorio de escritura/conexión mientras ejecuta una herramienta.
        messages[index].steps.removeAll { !$0.isDone && ($0.kind == .writing || $0.kind == .thinking) }
        if isDone, let activeIndex = messages[index].steps.lastIndex(where: { !$0.isDone && $0.kind == kind }) {
            messages[index].steps[activeIndex].title = title
            messages[index].steps[activeIndex].isDone = true
            if let durationMs { messages[index].steps[activeIndex].durationMs = durationMs }
            if let narrative, !narrative.trimmed.isEmpty, messages[index].steps[activeIndex].narrative == nil {
                messages[index].steps[activeIndex].narrative = narrative
            }
        } else if !isDone {
            // Paso "Trabajando…" en vivo (narrativa parcial antes de conocer la tool):
            // se actualiza en sitio y la primera tool real lo adopta en vez de duplicarlo.
            if let wi = messages[index].steps.lastIndex(where: { !$0.isDone && $0.title == "Trabajando…" }) {
                if title == "Trabajando…" {
                    if let narrative, !narrative.trimmed.isEmpty {
                        messages[index].steps[wi].narrative = narrative
                    }
                    return
                }
                let carried = narrative ?? messages[index].steps[wi].narrative
                messages[index].steps.remove(at: wi)
                messages[index].steps.append(AgentStep(kind: kind, title: title, command: nil, isDone: false, narrative: carried))
                return
            }
            // Misma tool en curso: actualizar narrativa en vez de apilar duplicados.
            if let ai = messages[index].steps.lastIndex(where: { !$0.isDone && $0.kind == kind && $0.title == title }) {
                if let narrative, !narrative.trimmed.isEmpty {
                    messages[index].steps[ai].narrative = narrative
                }
                return
            }
            messages[index].steps.append(AgentStep(kind: kind, title: title, isDone: isDone, durationMs: durationMs, narrative: narrative))
        } else {
            messages[index].steps.append(AgentStep(kind: kind, title: title, isDone: isDone, durationMs: durationMs, narrative: narrative))
        }
    }

    private func finalizeSteps(on id: UUID) {
        guard let index = messages.lastIndex(where: { $0.id == id }) else { return }
        messages[index].steps.removeAll { $0.kind == .writing }
        if messages[index].thinking.trimmed.isEmpty {
            messages[index].steps.removeAll { $0.kind == .thinking }
        }
        for i in messages[index].steps.indices {
            messages[index].steps[i].isDone = true
        }
    }

    private func finalizeStepsForLastMessage() {
        guard let last = messages.last, last.role == .assistant else { return }
        finalizeSteps(on: last.id)
    }

    private func appendSources(_ incoming: [WebSource], to id: UUID) {
        guard let index = messages.lastIndex(where: { $0.id == id }) else { return }
        var existing = Set(messages[index].sources.map { $0.url })
        for source in incoming where existing.insert(source.url).inserted {
            messages[index].sources.append(source)
        }
        let count = messages[index].sources.count
        if count > 0 {
            completeStep(.webSearch, title: "Búsqueda web (\(count))", on: id)
        }
    }

    private func finish(replyID: UUID, error: Error?, config: AIConfig) {
        isLoading = false
        task = nil
        endBackgroundTask()
        finalizeSteps(on: replyID)

        let replyText = messages.last(where: { $0.id == replyID })?.text ?? ""
        let hasText = !replyText.isEmpty

        if let error {
            if !hasText { removeEmptyPlaceholder(id: replyID) }
            let info = Self.makeFriendlyError(error)
            messages.append(ChatMessage(role: .assistant, text: info.friendly, isError: true, errorDetail: info.detail))
        } else if !hasText {
            removeEmptyPlaceholder(id: replyID)
            let info = Self.makeFriendlyError(AIError.emptyResponse)
            messages.append(ChatMessage(role: .assistant, text: info.friendly, isError: true, errorDetail: info.detail))
        } else {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            NotificationManager.shared.notifyFinished(title: "Lauv AI", body: replyText)
        }
        save()
        if error == nil && hasText { generateTitleIfNeeded(config: config) }
    }

    private static func makeFriendlyError(_ error: Error) -> (friendly: String, detail: String) {
        let raw = error.localizedDescription.trimmed
        let lower = raw.lowercased()

        let friendly: String
        if lower.contains("cuota") || lower.contains("quota") || lower.contains("rate") || lower.contains("limit") || lower.contains("429") || lower.contains("too many") || lower.contains("exhausted") || lower.contains("límite") {
            friendly = "No puedo hacer eso ahora, se alcanzó el límite o la cuota disponible. Intenta de nuevo en un momento o cambia de proveedor."
        } else if lower.contains("clave") || lower.contains("api key") || lower.contains("unauthorized") || lower.contains("401") || lower.contains("403") || lower.contains("invalid_api_key") || lower.contains("credentials") {
            friendly = "No puedo conectarme con esa clave ahora mismo. Revisa tu API Key en Ajustes."
        } else if lower.contains("red") || lower.contains("network") || lower.contains("internet") || lower.contains("timed out") || lower.contains("timeout") || lower.contains("conexión") || lower.contains("offline") {
            friendly = "No pude conectarme en este momento, algo falló con la red."
        } else if lower.contains("vacía") || lower.contains("empty") {
            friendly = "No recibí respuesta esta vez. ¿Lo intentamos de nuevo?"
        } else {
            friendly = "No puedo hacer eso ahora, algo no me lo permite."
        }

        return (friendly, raw)
    }

    private func removeEmptyPlaceholder(id: UUID? = nil) {
        if let id, let index = messages.lastIndex(where: { $0.id == id }),
           messages[index].text.isEmpty && messages[index].generatedImages.isEmpty {
            messages.remove(at: index)
            return
        }
        if let last = messages.last, last.isBlankAssistant {
            messages.removeLast()
        }
    }

    // MARK: Títulos automáticos

    /// Tras el primer intercambio, pide a la IA un título corto basado en el primer mensaje.
    private func generateTitleIfNeeded(config: AIConfig) {
        guard let target = conversation else { return }
        let stored = messages.filter { !$0.isError && !$0.isBlankAssistant }
        guard stored.count == 2, stored[0].role == .user, stored[1].role == .assistant else { return }
        // Solo si el título sigue siendo el provisional (no pisa uno renombrado a mano).
        guard target.title == Self.makeTitle(from: stored) else { return }
        requestTitle(for: target, user: stored[0], reply: stored[1], config: config)
    }

    /// Vuelve a generar el título de un chat existente (menú contextual del historial).
    func regenerateTitle(_ target: Conversation, using settings: SettingsStore) {
        let stored = target.messages.filter { !$0.isError }
        guard let user = stored.first(where: { $0.role == .user }) else { return }
        let reply = stored.first(where: { $0.role == .assistant && !$0.text.isEmpty })
        requestTitle(for: target, user: user, reply: reply, config: settings.makeConfig())
    }

    private func requestTitle(for target: Conversation, user: ChatMessage, reply: ChatMessage?, config: AIConfig) {
        let targetID = target.id
        let userText = user.text
        let hasImages = !user.images.isEmpty || !user.files.isEmpty
        let replyText = reply?.text ?? ""

        Task { [weak self] in
            guard let raw = try? await AIService.shared.title(
                userText: userText,
                hasImages: hasImages,
                assistantText: replyText,
                config: config
            ) else { return }
            self?.applyTitle(raw, to: target, id: targetID)
        }
    }

    private func applyTitle(_ title: String, to target: Conversation, id: UUID) {
        let clean = title.trimmed
        guard !clean.isEmpty, !deletedIDs.contains(id) else { return }
        target.title = clean
        try? context?.save()
    }

    // MARK: Persistencia

    private func save() {
        guard let context else { return }
        let stored = messages.filter { !$0.isError && !$0.isBlankAssistant }
        guard !stored.isEmpty else { return }

        let target: Conversation
        if let existing = conversation {
            target = existing
        } else {
            target = Conversation(title: Self.makeTitle(from: stored))
            context.insert(target)
            conversation = target
            currentID = target.id
        }
        target.messages = stored
        target.preview = Self.makePreview(from: stored)
        target.updatedAt = Date()
        try? context.save()
    }

    private static func makeTitle(from messages: [ChatMessage]) -> String {
        guard let first = messages.first(where: { $0.role == .user }) else { return "Nueva conversación" }
        let text = first.text.trimmed.replacingOccurrences(of: "\n", with: " ")
        if text.isEmpty {
            guard let fileName = first.files.first?.name else { return "Imagen" }
            return fileName.count > 40 ? String(fileName.prefix(40)) + "…" : fileName
        }
        return text.count > 40 ? String(text.prefix(40)) + "…" : text
    }

    private static func makePreview(from messages: [ChatMessage]) -> String {
        let text = (messages.last?.text ?? "").trimmed.replacingOccurrences(of: "\n", with: " ")
        if text.isEmpty { return "Imagen" }
        return text.count > 90 ? String(text.prefix(90)) + "…" : text
    }
}
