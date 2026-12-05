import SwiftUI
import SwiftData
import UIKit

@MainActor
final class ChatViewModel: ObservableObject {
    @Published var messages: [ChatMessage] = []
    @Published var input = ""
    @Published var pendingImages: [Data] = []
    @Published private(set) var isLoading = false
    /// Sube con cada fragmento recibido para que la vista haga scroll al final.
    @Published private(set) var scrollTick = 0
    @Published private(set) var currentID: UUID?

    static let maxAttachments = 4

    private var context: ModelContext?
    private var conversation: Conversation?
    private var task: Task<Void, Never>?
    private var runID = UUID()
    private var deletedIDs = Set<UUID>()

    // MARK: Conexión con SwiftData

    func attach(_ context: ModelContext) {
        guard self.context == nil else { return }
        self.context = context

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
    }

    func newConversation() {
        cancel()
        conversation = nil
        currentID = nil
        messages = []
        input = ""
        pendingImages = []
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    func rename(_ target: Conversation, to title: String) {
        let clean = title.trimmed
        guard !clean.isEmpty else { return }
        target.title = clean
        try? context?.save()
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

    // MARK: Envío

    func send(using settings: SettingsStore) {
        let text = input.trimmed
        guard (!text.isEmpty || !pendingImages.isEmpty), !isLoading else { return }
        let images = pendingImages
        input = ""
        pendingImages = []
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        messages.append(ChatMessage(role: .user, text: text, images: images))
        requestReply(settings: settings)
    }

    func retry(using settings: SettingsStore) {
        guard !isLoading else { return }
        if messages.last?.isError == true { messages.removeLast() }
        // Si quedó una respuesta parcial, se regenera desde el último mensaje del usuario.
        while messages.last?.role == .assistant { messages.removeLast() }
        guard messages.last?.role == .user else { return }
        requestReply(settings: settings)
    }

    func cancel() {
        task?.cancel()
        task = nil
        runID = UUID()
        let wasLoading = isLoading
        isLoading = false
        if wasLoading {
            removeEmptyPlaceholder()
            save()
        }
    }

    // MARK: Streaming

    private func requestReply(settings: SettingsStore) {
        save()   // guarda ya el mensaje del usuario por si la app se cierra durante la respuesta

        let config = settings.makeConfig()
        let history = messages
        let placeholder = ChatMessage(role: .assistant, text: "")
        let replyID = placeholder.id
        messages.append(placeholder)

        let myRun = UUID()
        runID = myRun
        isLoading = true

        task = Task { [weak self] in
            do {
                for try await delta in AIService.shared.stream(history: history, config: config) {
                    guard let self, self.runID == myRun else { return }
                    self.append(delta, to: replyID)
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

    private func append(_ text: String, to id: UUID) {
        guard let index = messages.lastIndex(where: { $0.id == id }) else { return }
        messages[index].text += text
        scrollTick &+= 1
    }

    private func finish(replyID: UUID, error: Error?, config: AIConfig) {
        isLoading = false
        task = nil

        let hasText = messages.last(where: { $0.id == replyID })?.text.isEmpty == false

        if let error {
            if !hasText { removeEmptyPlaceholder() }
            messages.append(ChatMessage(role: .assistant, text: error.localizedDescription, isError: true))
        } else if !hasText {
            removeEmptyPlaceholder()
            messages.append(ChatMessage(role: .assistant, text: AIError.emptyResponse.localizedDescription, isError: true))
        } else {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        save()
        if error == nil && hasText { generateTitleIfNeeded(config: config) }
    }

    private func removeEmptyPlaceholder() {
        if let last = messages.last, last.role == .assistant, last.text.isEmpty, !last.isError {
            messages.removeLast()
        }
    }

    // MARK: Títulos automáticos

    /// Tras el primer intercambio, pide a la IA un título corto basado en el primer mensaje.
    private func generateTitleIfNeeded(config: AIConfig) {
        guard let target = conversation else { return }
        let stored = messages.filter { !$0.isError && !($0.role == .assistant && $0.text.isEmpty) }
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
        let hasImages = !user.images.isEmpty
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
        let stored = messages.filter { !$0.isError && !($0.role == .assistant && $0.text.isEmpty) }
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
        if text.isEmpty { return "Imagen" }
        return text.count > 40 ? String(text.prefix(40)) + "…" : text
    }

    private static func makePreview(from messages: [ChatMessage]) -> String {
        let text = (messages.last?.text ?? "").trimmed.replacingOccurrences(of: "\n", with: " ")
        if text.isEmpty { return "Imagen" }
        return text.count > 90 ? String(text.prefix(90)) + "…" : text
    }
}
