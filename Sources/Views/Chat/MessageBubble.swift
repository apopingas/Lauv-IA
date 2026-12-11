import SwiftUI
import UIKit

// MARK: - Burbujas

struct MessageBubble: View, Equatable {
    let message: ChatMessage
    var accent: Color = AIProvider.gemini.accentColor
    var onRetry: (() -> Void)? = nil
    var onEdit: (() -> Void)? = nil
    var onRegenerate: (() -> Void)? = nil
    var isSpeaking = false
    var onToggleSpeak: ((String) -> Void)? = nil
    var isStreaming = false
    @Environment(\.colorScheme) private var colorScheme
    @State private var copied = false
    @State private var shareFile: ShareFile?
    @State private var viewingImage: ViewableImage?
    @State private var viewingArtifact: ArtifactItem?
    @State private var showErrorDetail = false
    @State private var exportFailed = false

    /// Solo se vuelve a dibujar si cambia el mensaje (evita redibujar todas las burbujas en cada fragmento del streaming).
    static func == (lhs: MessageBubble, rhs: MessageBubble) -> Bool {
        lhs.message == rhs.message
            && lhs.accent == rhs.accent
            && (lhs.onRetry == nil) == (rhs.onRetry == nil)
            && (lhs.onEdit == nil) == (rhs.onEdit == nil)
            && (lhs.onRegenerate == nil) == (rhs.onRegenerate == nil)
            && lhs.isSpeaking == rhs.isSpeaking
            && lhs.isStreaming == rhs.isStreaming
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
    }

    private var userBubbleFill: Color {
        colorScheme == .dark ? Color(white: 0.16) : Color(white: 0.90)
    }

    var body: some View {
        HStack(spacing: 0) {
            if message.role == .user { Spacer(minLength: 48) }
            bubble
            if message.role == .assistant { Spacer(minLength: 8) }
        }
        .frame(maxWidth: .infinity)
        .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
        .sheet(item: $shareFile) { file in
            ShareSheet(url: file.url)
                .presentationDetents([.medium, .large])
        }
        .sheet(item: $viewingArtifact) { artifact in
            ArtifactViewerSheet(artifact: artifact)
        }
        .fullScreenCover(item: $viewingImage) { item in
            FullscreenImageViewer(imageData: item.data)
        }
        .alert("No se pudo crear el archivo", isPresented: $exportFailed) {
            Button("OK", role: .cancel) {}
        }
    }

    @ViewBuilder
    private var bubble: some View {
        if message.isError {
            errorBubble
        } else if message.role == .user {
            VStack(alignment: .trailing, spacing: 8) {
                if !message.files.isEmpty {
                    VStack(alignment: .trailing, spacing: 6) {
                        ForEach(message.files) { file in
                            FileChip(file: file)
                        }
                    }
                }
                if !message.images.isEmpty { imageRow }
                if !message.text.isEmpty {
                    Text(message.text)
                        .foregroundStyle(colorScheme == .dark ? .white : .primary)
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(userBubbleFill, in: shape)
            .overlay {
                shape.strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06),
                    lineWidth: 0.5
                )
            }
            .contextMenu {
                if !message.text.isEmpty {
                    Button {
                        UIPasteboard.general.string = message.text
                    } label: {
                        Label("Copiar", systemImage: "doc.on.doc")
                    }
                    if let onEdit {
                        Button(action: onEdit) {
                            Label("Editar mensaje", systemImage: "pencil")
                        }
                    }
                }
            }
        } else {
            // Respuesta de la IA sin fondo: se integra directamente sobre el negro puro con texto blanco.
            VStack(alignment: .leading, spacing: 10) {
                if !message.steps.isEmpty || !message.thinking.isEmpty {
                    AgentActivityView(
                        steps: message.steps,
                        thinking: message.thinking,
                        thinkingSeconds: message.thinkingSeconds,
                        isStreaming: isStreaming,
                        accent: accent
                    )
                }
                if !message.generatedImages.isEmpty {
                    GeneratedImagesView(images: message.generatedImages)
                }
                assistantBody
                    .foregroundStyle(colorScheme == .dark ? .white : .primary)
                if !message.artifacts.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(message.artifacts) { artifact in
                            ArtifactInlineCard(artifact: artifact) {
                                viewingArtifact = artifact
                            }
                        }
                    }
                }
                if !message.generatedFiles.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(message.generatedFiles) { file in
                            GeneratedFileCard(file: file) {
                                if let url = try? WorkspaceManager.resolve(file.workspacePath) {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    shareFile = ShareFile(url: url)
                                } else {
                                    exportFailed = true
                                }
                            }
                        }
                    }
                }
                if !message.sources.isEmpty {
                    sourcesStrip
                }
                if let modelID = message.respondedModel, !modelID.trimmed.isEmpty, !isStreaming {
                    Text("Respondido por: \(AIProvider.displayModelName(modelID))")
                        .font(.caption2)
                        .foregroundStyle(.secondary.opacity(0.8))
                } else if let routed = message.routedProvider.flatMap({ AIProvider(rawValue: $0) }) {
                    Label("Procesado con \(routed.displayName)", systemImage: "arrow.triangle.branch")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                if !isStreaming && !message.text.isEmpty {
                    HStack(spacing: 16) {
                        copyButton
                        if onToggleSpeak != nil {
                            speakButton
                        }
                        if let onRegenerate {
                            regenerateButton(action: onRegenerate)
                        }
                        exportMenu
                    }
                    .padding(.top, 2)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
        }
    }

    private var sourcesStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(message.sources) { source in
                    if let url = URL(string: source.url) {
                        Link(destination: url) {
                            HStack(spacing: 5) {
                                Image(systemName: "globe")
                                    .font(.caption2)
                                Text(source.title)
                                    .font(.caption2.weight(.medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                        }
                    }
                }
            }
        }
        .padding(.top, 2)
    }

    private var parsed: ParsedMessage {
        DocumentTag.parse(message.text, isStreaming: isStreaming)
    }

    /// Texto de la respuesta; si la IA creó un documento, aparece como tarjeta de archivo.
    @ViewBuilder
    private var assistantBody: some View {
        let content = parsed
        if !content.before.isEmpty {
            MarkdownView(text: content.before)
                .textSelection(.enabled)
        }
        if let document = content.document {
            DocumentCard(part: document)
        }
        if !content.after.isEmpty {
            MarkdownView(text: content.after)
                .textSelection(.enabled)
        }
    }

    private var imageRow: some View {
        HStack(spacing: 6) {
            ForEach(Array(message.images.enumerated()), id: \.offset) { _, data in
                if let image = UIImage(data: data) {
                    Button {
                        viewingImage = ViewableImage(data: data)
                    } label: {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 72, height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Ver imagen en pantalla completa")
                }
            }
        }
    }

    private var copyButton: some View {
        Button {
            UIPasteboard.general.string = parsed.plainText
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

    private var speakButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onToggleSpeak?(parsed.plainText)
        } label: {
            Label(
                isSpeaking ? "Detener" : "Escuchar",
                systemImage: isSpeaking ? "stop.circle.fill" : "speaker.wave.2"
            )
            .font(.caption2.weight(.medium))
            .foregroundStyle(isSpeaking ? accent : Color.secondary)
            .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isSpeaking ? "Detener lectura en voz alta" : "Escuchar respuesta")
    }

    private func regenerateButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label("Regenerar", systemImage: "arrow.clockwise")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Regenerar respuesta")
    }

    private var exportMenu: some View {
        Menu {
            Button {
                export(.pdf)
            } label: {
                Label("PDF", systemImage: "doc.richtext")
            }
            Button {
                export(.word)
            } label: {
                Label("Word (.docx)", systemImage: "doc.text")
            }
        } label: {
            Label("Exportar", systemImage: "square.and.arrow.up")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .accessibilityLabel("Exportar respuesta como documento")
    }

    private func export(_ kind: ExportKind) {
        do {
            let url = try DocumentExporter.export(kind, markdown: parsed.plainText)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            shareFile = ShareFile(url: url)
        } catch {
            exportFailed = true
        }
    }

    private var errorBubble: some View {
        let rawDetail = (message.errorDetail ?? "").trimmed
        let hasDetail = !rawDetail.isEmpty && rawDetail != message.text.trimmed

        return VStack(alignment: .leading, spacing: 8) {
            Text(message.text)
                .font(.body)
                .foregroundStyle(colorScheme == .dark ? .white.opacity(0.92) : .primary)
                .textSelection(.enabled)

            HStack(spacing: 14) {
                if let onRetry {
                    Button(action: onRetry) {
                        Label("Reintentar", systemImage: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain)
                }

                if hasDetail {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            showErrorDetail.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: showErrorDetail ? "chevron.down" : "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                            Text("Detalle")
                                .font(.caption.weight(.medium))
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            if showErrorDetail, hasDetail {
                Text(rawDetail)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
    }
}

struct ThinkingBubble: View {
    var label = "Pensando…"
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
                Text(label)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .glass(in: Capsule(), material: .ultraThinMaterial)
            Spacer()
        }
        .onAppear { animating = true }
        .accessibilityLabel(label)
    }
}

// MARK: - Actividad del agente (estilo Antigravity / Codex / OpenCode)

struct AgentActivityView: View {
    let steps: [AgentStep]
    let thinking: String
    let thinkingSeconds: Int
    let isStreaming: Bool
    var accent: Color = AIProvider.gemini.accentColor

    @State private var expanded = false
    @State private var pulse = false

    private var completedSteps: [AgentStep] {
        steps.filter { $0.isDone }
    }

    private var activeStep: AgentStep? {
        steps.last(where: { !$0.isDone })
    }

    private var hasThinking: Bool {
        !thinking.trimmed.isEmpty
    }

    private var summaryTitle: String {
        if !completedSteps.isEmpty {
            return completedSteps.map { $0.title }.joined(separator: ", ")
        }
        if hasThinking {
            return thinkingSeconds > 0 ? "Pensamiento (\(thinkingSeconds)s)" : "1 Pensamiento"
        }
        return ""
    }

    /// El timeline se muestra expandido MIENTRAS trabaja (estilo agente real) y
    /// colapsado en una línea «Usó …» cuando la respuesta ya terminó.
    private var showsTimeline: Bool { isStreaming || expanded }

    private var timelineSteps: [AgentStep] {
        steps.filter { $0.kind != .thinking }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Línea compacta estilo «Usó Pensamiento (4s), Búsqueda web ›» (solo al terminar)
            if !isStreaming && !summaryTitle.isEmpty {
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        expanded.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text("Usó")
                            .foregroundStyle(.secondary)
                        Text(summaryTitle)
                            .fontWeight(.medium)
                            .foregroundStyle(.primary.opacity(0.88))
                            .lineLimit(1)
                        if hasThinking || completedSteps.count > 1 || completedSteps.contains(where: { $0.detail != nil || $0.command != nil }) {
                            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.footnote)
                }
                .buttonStyle(.plain)
            }

            // Estado activo en vivo (estilo «Razonando (3s)…» / «Trabajando…»)
            if isStreaming, let active = activeStep {
                HStack(spacing: 8) {
                    Circle()
                        .fill(accent)
                        .frame(width: 7, height: 7)
                        .scaleEffect(pulse ? 1.25 : 0.75)
                        .opacity(pulse ? 1 : 0.45)
                        .animation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true), value: pulse)
                    Text(active.command.map { "\(active.title): \($0)" } ?? active.title)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary.opacity(0.85))
                        .lineLimit(1)
                }
                .onAppear { pulse = true }
            }

            // Timeline en vivo: narrativa intercalada + pasos con ✓ y duración.
            // Se ve expandido mientras trabaja; al terminar se colapsa en «Usó …».
            if showsTimeline {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(timelineSteps) { step in
                        VStack(alignment: .leading, spacing: 4) {
                            if let narrative = step.narrative, !narrative.trimmed.isEmpty {
                                Text(narrative.trimmed)
                                    .font(.system(size: 15))
                                    .foregroundStyle(.primary.opacity(0.92))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            HStack(spacing: 6) {
                                if step.isDone {
                                    Image(systemName: "checkmark")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 14)
                                } else {
                                    ProgressView()
                                        .controlSize(.mini)
                                        .tint(accent)
                                        .frame(width: 14)
                                }
                                Text(step.title)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                if let label = step.durationLabel {
                                    Text(label)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary.opacity(0.75))
                                }
                                if let exitCode = step.exitCode {
                                    Text("exit \(exitCode)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(exitCode == 0 ? .green : .red)
                                }
                            }
                            if let cmd = step.command, !cmd.trimmed.isEmpty {
                                Text("$ \(cmd)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.primary.opacity(0.8))
                                    .padding(.leading, 20)
                            }
                            if let detail = step.detail, !detail.trimmed.isEmpty {
                                Text(detail)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(6)
                                    .padding(.leading, 20)
                            }
                        }
                    }

                    if (isStreaming && activeStep?.kind == .thinking && hasThinking) || (expanded && hasThinking) {
                        Text(thinking.trimmed)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(expanded ? nil : 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.leading, 10)
                .padding(.vertical, 4)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(accent.opacity(0.6))
                        .frame(width: 2)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.bottom, 2)
    }

    private func icon(for kind: AgentStep.Kind) -> String {
        switch kind {
        case .thinking: return "brain"
        case .webRead: return "link"
        case .webSearch: return "globe"
        case .files: return "paperclip"
        case .github: return "chevron.left.forwardslash.chevron.right"
        case .drive: return "folder"
        case .writing: return "text.cursor"
        case .image: return "wand.and.stars"
        case .skill: return "sparkles"
        case .workspace: return "archivebox"
        case .artifact: return "sparkles.rectangle.stack"
        case .command: return "terminal"
        case .browser: return "safari"
        case .code: return "terminal.fill"
        }
    }
}

/// Tarjeta inline para cualquier archivo real generado por la IA, lista para compartir o guardar.
struct GeneratedFileCard: View {
    let file: GeneratedFile
    let onShare: () -> Void

    private var iconAndColor: (String, Color) {
        switch file.fileExtension {
        case "pdf": return ("doc.richtext.fill", .red)
        case "docx", "doc": return ("doc.text.fill", .blue)
        case "csv", "xlsx", "xls": return ("tablecells.fill", .green)
        case "zip", "tar", "gz": return ("doc.zipper", .orange)
        case "html", "htm": return ("globe", .cyan)
        case "svg", "png", "jpg", "jpeg": return ("photo.fill", .purple)
        case "json", "xml", "yaml", "yml": return ("curlybraces", .teal)
        case "swift", "py", "js", "ts", "tsx", "jsx", "sh", "sql", "c", "cpp", "go", "rs":
            return ("chevron.left.forwardslash.chevron.right", .indigo)
        default:
            return ("doc.fill", .blue)
        }
    }

    var body: some View {
        let (icon, color) = iconAndColor
        Button(action: onShare) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(color.opacity(0.18))
                        .frame(width: 42, height: 42)
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(color)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(file.fileName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if !file.fileExtension.isEmpty {
                            Text(file.fileExtension.uppercased())
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(color)
                        }
                        Text(ByteCountFormatter.string(fromByteCount: Int64(file.byteCount), countStyle: .file))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if !file.summary.trimmed.isEmpty {
                            Text("· \(file.summary)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 8)

                Label("Compartir", systemImage: "square.and.arrow.up")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(color)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(color.opacity(0.16), in: Capsule())
            }
            .padding(12)
            .glass(in: RoundedRectangle(cornerRadius: 18, style: .continuous), material: .regularMaterial)
        }
        .buttonStyle(.plain)
    }
}
