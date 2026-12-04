import SwiftUI
import UIKit

// MARK: - Liquid Glass helpers

private let glassStroke = LinearGradient(
    colors: [Color.white.opacity(0.75), Color.white.opacity(0.06), Color.white.opacity(0.30)],
    startPoint: .topLeading,
    endPoint: .bottomTrailing
)

#if compiler(>=6.2)
@available(iOS 26.0, *)
private func nativeGlass(tint: Color?) -> Glass {
    if let tint { return Glass.regular.tint(tint.opacity(0.55)) }
    return Glass.regular
}
#endif

extension View {
    /// Liquid Glass nativo en iOS 26+; en iOS 17–25 usa materiales translúcidos con borde especular.
    @ViewBuilder
    func glass<S: InsettableShape>(in shape: S, material: Material = .ultraThinMaterial, tint: Color? = nil) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(nativeGlass(tint: tint), in: shape)
        } else {
            legacyGlass(in: shape, material: material, tint: tint)
        }
        #else
        legacyGlass(in: shape, material: material, tint: tint)
        #endif
    }

    /// Capa de cristal (iOS 17–25): material translúcido + borde especular de 0.5pt + sombra suave.
    fileprivate func legacyGlass<S: InsettableShape>(in shape: S, material: Material, tint: Color?) -> some View {
        background {
            ZStack {
                shape.fill(material)
                if let tint {
                    shape.fill(tint.opacity(0.30))
                }
            }
            .shadow(color: .black.opacity(0.14), radius: 12, x: 0, y: 6)
        }
        .overlay {
            shape.strokeBorder(glassStroke, lineWidth: 0.5)
        }
    }

    /// Fondo sutil para campos de texto dentro de tarjetas de cristal.
    func glassField() -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return self
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.primary.opacity(0.07), in: shape)
            .overlay { shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5) }
    }
}

struct GlassIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .semibold))
            .frame(width: 40, height: 40)
            .glass(in: Circle())
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

// MARK: - Fondo

/// `calm == false`: manchas de color animadas (pantalla de bienvenida).
/// `calm == true`: fondo casi negro y estático (sin animación, sin consumo extra).
struct LiquidBackground: View {
    var calm = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            calmBase
            if !calm {
                colorful.transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 1.2), value: calm)
    }

    private var calmBase: some View {
        ZStack {
            scheme == .dark
                ? Color(red: 0.015, green: 0.015, blue: 0.025)
                : Color(red: 0.95, green: 0.95, blue: 0.97)
            // Un resplandor muy tenue y fijo para que el cristal tenga algo que refractar.
            RadialGradient(
                colors: [Color.indigo.opacity(scheme == .dark ? 0.16 : 0.10), Color.clear],
                center: .top,
                startRadius: 0,
                endRadius: 420
            )
        }
    }

    private var colorful: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { context in
            let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            GeometryReader { geo in
                ZStack {
                    blob(.indigo, phase: 0.0, speed: 0.13, t: t, size: geo.size)
                    blob(.cyan, phase: 2.1, speed: 0.10, t: t, size: geo.size)
                    blob(.purple, phase: 4.2, speed: 0.12, t: t, size: geo.size)
                    blob(.pink, phase: 5.4, speed: 0.09, t: t, size: geo.size)
                }
            }
        }
    }

    private func blob(_ color: Color, phase: Double, speed: Double, t: Double, size: CGSize) -> some View {
        let x = 0.5 + 0.38 * sin(t * speed + phase)
        let y = 0.5 + 0.38 * cos(t * speed * 0.9 + phase * 1.3)
        return Circle()
            .fill(color.opacity(scheme == .dark ? 0.50 : 0.40))
            .frame(width: size.width * 0.85, height: size.width * 0.85)
            .blur(radius: 70)
            .position(x: size.width * x, y: size.height * y)
    }
}

/// Cierra el teclado desde cualquier vista.
func hideKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

// MARK: - ViewModel

@MainActor
final class ChatViewModel: ObservableObject {
    @Published var messages: [ChatMessage] = [] {
        didSet { persistHistory() }
    }
    @Published var input = ""
    @Published private(set) var isLoading = false

    private var task: Task<Void, Never>?

    init() {
        messages = Self.loadHistory()
    }

    // MARK: Historial en disco

    private static var historyURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("chat-history.json")
    }

    private static func loadHistory() -> [ChatMessage] {
        guard
            let data = try? Data(contentsOf: historyURL),
            let items = try? JSONDecoder().decode([ChatMessage].self, from: data)
        else { return [] }
        return items
    }

    private func persistHistory() {
        let items = Array(messages.filter { !$0.isError }.suffix(300))
        let url = Self.historyURL
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(items).write(to: url, options: .atomic)
        } catch {
            // Si no se puede guardar, la conversación sigue funcionando en memoria.
        }
    }

    func send(using settings: SettingsStore) {
        let text = input.trimmed
        guard !text.isEmpty, !isLoading else { return }
        input = ""
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        messages.append(ChatMessage(role: .user, text: text))
        requestReply(settings: settings)
    }

    func retry(using settings: SettingsStore) {
        guard !isLoading else { return }
        if messages.last?.isError == true {
            messages.removeLast()
        }
        guard messages.last?.role == .user else { return }
        requestReply(settings: settings)
    }

    func cancel() {
        task?.cancel()
        task = nil
        isLoading = false
    }

    func newConversation() {
        cancel()
        input = ""
        messages.removeAll()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func requestReply(settings: SettingsStore) {
        let config = settings.makeConfig()
        let history = messages
        isLoading = true

        task = Task {
            do {
                let reply = try await AIService.shared.reply(history: history, config: config)
                try Task.checkCancellation()
                messages.append(ChatMessage(role: .assistant, text: reply))
            } catch is CancellationError {
                return   // cancel() ya restableció el estado
            } catch {
                if Task.isCancelled { return }
                messages.append(ChatMessage(role: .assistant, text: error.localizedDescription, isError: true))
            }
            isLoading = false
        }
    }
}

// MARK: - Pantalla principal

struct ContentView: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var chat: ChatViewModel
    @State private var showSettings = false

    var body: some View {
        ZStack {
            LiquidBackground(calm: !chat.messages.isEmpty).ignoresSafeArea()
            messagesList
        }
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .safeAreaInset(edge: .bottom, spacing: 0) { inputBar }
        .sheet(isPresented: $showSettings) {
            SettingsView()
                .environmentObject(settings)
        }
    }

    // MARK: Cabecera

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Lauv AI")
                    .font(.title3.weight(.bold))
                Text("\(settings.provider.displayName) · \(settings.makeConfig().model)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button {
                chat.newConversation()
            } label: {
                Image(systemName: "square.and.pencil")
            }
            .buttonStyle(GlassIconButtonStyle())
            .accessibilityLabel("Nueva conversación")

            Button {
                showSettings = true
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(GlassIconButtonStyle())
            .accessibilityLabel("Ajustes")
        }
        .padding(.leading, 18)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .glass(in: RoundedRectangle(cornerRadius: 28, style: .continuous), material: .regularMaterial)
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 6)
    }

    // MARK: Mensajes

    private var messagesList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    if chat.messages.isEmpty {
                        EmptyStateView(
                            providerName: settings.provider.displayName,
                            needsKey: settings.makeConfig().apiKey.trimmed.isEmpty,
                            openSettings: { showSettings = true }
                        )
                        .padding(.top, 60)
                    }
                    ForEach(chat.messages) { message in
                        MessageBubble(message: message, onRetry: retryAction(for: message))
                    }
                    if chat.isLoading {
                        ThinkingBubble()
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: chat.messages.count)
            }
            .scrollDismissesKeyboard(.immediately)
            .simultaneousGesture(TapGesture().onEnded { _ in hideKeyboard() })
            .onChange(of: chat.messages.count) { _, _ in scrollToBottom(proxy) }
            .onChange(of: chat.isLoading) { _, _ in scrollToBottom(proxy) }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.25)) {
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }

    private func retryAction(for message: ChatMessage) -> (() -> Void)? {
        guard message.isError, message.id == chat.messages.last?.id else { return nil }
        return { chat.retry(using: settings) }
    }

    // MARK: Barra de escritura flotante

    private var inputBar: some View {
        let canSend = !chat.input.trimmed.isEmpty
        return HStack(alignment: .bottom, spacing: 8) {
            TextField("Escribe un mensaje…", text: $chat.input, axis: .vertical)
                .lineLimit(1...5)
                .padding(.leading, 10)
                .padding(.vertical, 9)

            Button {
                if chat.isLoading {
                    chat.cancel()
                } else {
                    chat.send(using: settings)
                }
            } label: {
                Image(systemName: chat.isLoading ? "stop.fill" : "arrow.up")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(
                        Circle().fill(LinearGradient(colors: [.blue, .indigo], startPoint: .top, endPoint: .bottom))
                    )
                    .contentTransition(.symbolEffect(.replace))
            }
            .disabled(!chat.isLoading && !canSend)
            .opacity(chat.isLoading || canSend ? 1 : 0.45)
            .accessibilityLabel(chat.isLoading ? "Detener" : "Enviar")
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .glass(in: RoundedRectangle(cornerRadius: 28, style: .continuous), material: .regularMaterial)
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 6)
    }
}

// MARK: - Estado vacío

struct EmptyStateView: View {
    let providerName: String
    let needsKey: Bool
    let openSettings: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "sparkles")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 84, height: 84)
                .glass(in: Circle(), material: .thinMaterial)

            Text("Hola, soy Lauv AI")
                .font(.title2.weight(.bold))

            Text(needsKey
                 ? "Añade tu API Key de \(providerName) en Ajustes para empezar."
                 : "Conectado a \(providerName). Escribe tu primer mensaje.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)

            if needsKey {
                Button(action: openSettings) {
                    Label("Abrir Ajustes", systemImage: "slider.horizontal.3")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .glass(in: Capsule(), material: .regularMaterial, tint: .blue)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Burbujas

struct MessageBubble: View {
    let message: ChatMessage
    var onRetry: (() -> Void)? = nil
    @State private var copied = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
    }

    var body: some View {
        HStack(spacing: 0) {
            if message.role == .user { Spacer(minLength: 48) }
            bubble
            if message.role == .assistant { Spacer(minLength: 28) }
        }
        .frame(maxWidth: .infinity)
        .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
    }

    @ViewBuilder
    private var bubble: some View {
        if message.isError {
            errorBubble
        } else if message.role == .user {
            Text(message.text)
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .glass(in: shape, material: .regularMaterial, tint: .blue)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                MarkdownView(text: message.text)
                    .textSelection(.enabled)
                copyButton
            }
            .padding(14)
            .glass(in: shape, material: .ultraThinMaterial)
        }
    }

    private var copyButton: some View {
        Button {
            UIPasteboard.general.string = message.text
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation { copied = true }
            Task {
                try? await Task.sleep(nanoseconds: 1_400_000_000)
                withAnimation { copied = false }
            }
        } label: {
            Label(copied ? "Copiado" : "Copiar", systemImage: copied ? "checkmark" : "doc.on.doc")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Copiar respuesta")
    }

    private var errorBubble: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(message.text)
                    .font(.subheadline)
                    .textSelection(.enabled)
            }
            if let onRetry {
                Button(action: onRetry) {
                    Label("Reintentar", systemImage: "arrow.clockwise")
                        .font(.footnote.weight(.semibold))
                }
            }
        }
        .padding(14)
        .glass(in: shape, material: .ultraThinMaterial, tint: .red)
    }
}

struct ThinkingBubble: View {
    @State private var animating = false

    var body: some View {
        HStack {
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    ForEach(0..<3, id: \.self) { index in
                        Circle()
                            .fill(.secondary)
                            .frame(width: 7, height: 7)
                            .scaleEffect(animating ? 1 : 0.5)
                            .opacity(animating ? 1 : 0.35)
                            .animation(
                                .easeInOut(duration: 0.55).repeatForever(autoreverses: true).delay(Double(index) * 0.18),
                                value: animating
                            )
                    }
                }
                Text("Pensando…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .glass(in: Capsule(), material: .ultraThinMaterial)
            Spacer()
        }
        .onAppear { animating = true }
        .accessibilityLabel("La IA está pensando")
    }
}

// MARK: - Markdown básico

enum MDBlock {
    case paragraph(String)
    case heading(String)
    case bullet(String, indent: Int)
    case numbered(String, String)
    case quote(String)
    case code(String)
}

enum MarkdownParser {
    static func parse(_ text: String) -> [MDBlock] {
        var blocks: [MDBlock] = []
        var paragraph: [String] = []
        var code: [String] = []
        var inCode = false

        func flushParagraph() {
            if !paragraph.isEmpty {
                blocks.append(.paragraph(paragraph.joined(separator: "\n")))
                paragraph.removeAll()
            }
        }

        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.replacingOccurrences(of: "\r", with: "")
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                if inCode {
                    blocks.append(.code(code.joined(separator: "\n")))
                    code.removeAll()
                    inCode = false
                } else {
                    flushParagraph()
                    inCode = true
                }
                continue
            }
            if inCode {
                code.append(line)
                continue
            }
            if trimmed.isEmpty {
                flushParagraph()
                continue
            }
            if let heading = headingText(trimmed) {
                flushParagraph()
                blocks.append(.heading(heading))
                continue
            }
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") {
                flushParagraph()
                let leadingSpaces = line.prefix(while: { $0 == " " }).count
                blocks.append(.bullet(String(trimmed.dropFirst(2)), indent: min(leadingSpaces / 2, 3)))
                continue
            }
            if let item = numberedItem(trimmed) {
                flushParagraph()
                blocks.append(.numbered(item.number, item.text))
                continue
            }
            if trimmed.hasPrefix("> ") {
                flushParagraph()
                blocks.append(.quote(String(trimmed.dropFirst(2))))
                continue
            }
            paragraph.append(trimmed)
        }

        if inCode {
            blocks.append(.code(code.joined(separator: "\n")))
        }
        flushParagraph()
        return blocks
    }

    private static func headingText(_ line: String) -> String? {
        let hashes = line.prefix(while: { $0 == "#" })
        guard (1...6).contains(hashes.count) else { return nil }
        let rest = line.dropFirst(hashes.count)
        guard rest.hasPrefix(" ") else { return nil }
        return rest.trimmingCharacters(in: .whitespaces)
    }

    private static func numberedItem(_ line: String) -> (number: String, text: String)? {
        let digits = line.prefix(while: { $0.isNumber })
        guard !digits.isEmpty, digits.count <= 3 else { return nil }
        let rest = line.dropFirst(digits.count)
        guard rest.hasPrefix(". ") || rest.hasPrefix(") ") else { return nil }
        return (String(digits), String(rest.dropFirst(2)))
    }
}

struct MarkdownView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(MarkdownParser.parse(text).enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inline(_ string: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        if let attributed = try? AttributedString(markdown: string, options: options) {
            return Text(attributed)
        }
        return Text(string)
    }

    @ViewBuilder
    private func blockView(_ block: MDBlock) -> some View {
        switch block {
        case .paragraph(let value):
            inline(value)
        case .heading(let value):
            inline(value)
                .font(.headline)
                .padding(.top, 2)
        case .bullet(let value, let indent):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•")
                inline(value)
            }
            .padding(.leading, CGFloat(indent) * 16)
        case .numbered(let number, let value):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(number).").monospacedDigit()
                inline(value)
            }
        case .quote(let value):
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Color.secondary.opacity(0.6))
                    .frame(width: 3)
                inline(value)
                    .foregroundStyle(.secondary)
            }
        case .code(let value):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(value)
                    .font(.system(.footnote, design: .monospaced))
                    .padding(12)
            }
            .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}

// MARK: - Ajustes

struct GlassCard<Content: View>: View {
    let title: String
    let icon: String
    private let content: Content

    init(title: String, icon: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glass(in: RoundedRectangle(cornerRadius: 24, style: .continuous), material: .regularMaterial)
    }
}

struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var availableModels: [AIProvider: [String]] = [:]
    @State private var modelsStatus: [AIProvider: String] = [:]
    @State private var loadingProvider: AIProvider?

    var body: some View {
        NavigationStack {
            ZStack {
                LiquidBackground(calm: true).ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        GlassCard(title: "Proveedor activo", icon: "bolt.horizontal.fill") {
                            Picker("Proveedor", selection: $settings.provider) {
                                ForEach(AIProvider.allCases) { provider in
                                    Text(provider.displayName).tag(provider)
                                }
                            }
                            .pickerStyle(.segmented)
                        }

                        providerCard(.groq)
                        providerCard(.gemini)

                        GlassCard(title: "Personalidad (System Prompt)", icon: "person.text.rectangle") {
                            TextEditor(text: $settings.systemPrompt)
                                .scrollContentBackground(.hidden)
                                .frame(minHeight: 120)
                                .glassField()
                            Button("Restaurar valor por defecto") {
                                settings.systemPrompt = SettingsStore.defaultSystemPrompt
                            }
                            .font(.footnote.weight(.semibold))
                        }

                        GlassCard(title: "Memoria de la conversación", icon: "brain") {
                            Stepper(
                                "Mensajes de contexto: \(settings.historyLimit)",
                                value: $settings.historyLimit,
                                in: 2...60,
                                step: 2
                            )
                            Text("Cuántos mensajes recientes se envían en cada petición para que la IA recuerde lo hablado.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Text("Las API Keys se guardan en el Llavero de tu iPhone y solo se envían al proveedor elegido.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                            .padding(.bottom, 20)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                }
                .scrollDismissesKeyboard(.immediately)
                .simultaneousGesture(TapGesture().onEnded { _ in hideKeyboard() })
            }
            .navigationTitle("Ajustes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Listo") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }

    private func keyBinding(_ provider: AIProvider) -> Binding<String> {
        provider == .groq ? $settings.groqKey : $settings.geminiKey
    }

    private func modelBinding(_ provider: AIProvider) -> Binding<String> {
        provider == .groq ? $settings.groqModel : $settings.geminiModel
    }

    private func providerCard(_ provider: AIProvider) -> some View {
        let title = provider.displayName + (settings.provider == provider ? " · activo" : "")
        return GlassCard(title: title, icon: "key.fill") {
            SecureField("API Key de \(provider.displayName)", text: keyBinding(provider))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .glassField()

            HStack(spacing: 8) {
                TextField("Modelo", text: modelBinding(provider))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .glassField()
                Menu {
                    ForEach(availableModels[provider] ?? provider.suggestedModels, id: \.self) { model in
                        Button(model) { modelBinding(provider).wrappedValue = model }
                    }
                } label: {
                    Image(systemName: "list.bullet")
                        .frame(width: 40, height: 40)
                        .glass(in: Circle())
                }
                .accessibilityLabel("Modelos sugeridos")
            }

            Button {
                Task { await loadModels(provider) }
            } label: {
                Label(loadingProvider == provider ? "Cargando…" : "Cargar modelos disponibles",
                      systemImage: "arrow.triangle.2.circlepath")
                    .font(.footnote.weight(.semibold))
            }
            .disabled(loadingProvider != nil)

            if let status = modelsStatus[provider] {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text(provider.keyHint)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @MainActor
    private func loadModels(_ provider: AIProvider) async {
        loadingProvider = provider
        defer { loadingProvider = nil }
        do {
            let models = try await AIService.shared.availableModels(
                provider: provider,
                key: keyBinding(provider).wrappedValue
            )
            availableModels[provider] = models
            modelsStatus[provider] = models.isEmpty
                ? "No se encontraron modelos para esta clave."
                : "\(models.count) modelos disponibles. Elígelo en el botón de lista (☰)."
        } catch {
            modelsStatus[provider] = error.localizedDescription
        }
    }
}
